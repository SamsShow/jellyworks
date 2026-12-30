import Foundation

// Who does what next.

extension Factory {
    /// Hands work to whoever is free. Called after every change, so it must be safe to repeat.
    func dispatch() {
        guard !isClosed else { return }
        explainWaits()
        carryMerged()
        if settings.running { for ticket in board[.review] where hasNewConflict(ticket) { beginUpdate(ticket) } }
        // The app finishes what it began also while paused, and without anybody being free
        for ticket in board[.review] where flow(ticket).step != nil && need(of: ticket) == nil && held[ticket.id] == nil { takeStep(ticket) }
        schedulePoll()

        guard settings.running, !isLimited, trouble == nil else { return }
        for ticket in board[.working] where ticket.stage == .queued && held[ticket.id] == nil && !isOccupied(ticket) {
            guard hasRoom(for: ticket) else { continue }
            if let worker = freeAgent(.worker, chosen: ticket.agentID) { claim(ticket, worker) }
        }
        for ticket in board[.review] where waitsForReviewer(ticket) && held[ticket.id] == nil && !isOccupied(ticket) {
            if let reviewer = freeAgent(.reviewer) { fetchForReview(ticket, reviewer) }
        }

        guard settings.autopilot, cancelAssign == nil, nextAssignment() != nil else { return }
        cancelAssign = scheduler.after(Rules.assignPause) { [unowned self] in
            cancelAssign = nil
            act { assignNext() }
        }
    }

    private func waitsForReviewer(_ ticket: Ticket) -> Bool {
        ticket.stage == .checks && flow(ticket).step == nil && !flow(ticket).isMerged
    }

    /// The number of workers at once is about what autopilot starts. Without it everything here was started by the user.
    private func hasRoom(for ticket: Ticket) -> Bool {
        !settings.autopilot || queuedByUser.contains(ticket.id) || busyWorkers < settings.maxParallel
    }

    /// Whatever stands still says why. What holds everybody up comes first.
    private func explainWaits() {
        let isReviewed = agents.contains { $0.role == .reviewer }
        let everybody = settings.running ? nil : Rules.pausedLine, claude = trouble == nil ? limitLine : Rules.troubleLine
        for ticket in board[.working] where ticket.stage == .queued {
            say(everybody ?? held[ticket.id]?.line ?? claude ?? queueLine(ticket), on: ticket)
        }
        for ticket in board[.review] where waitsForReviewer(ticket) {
            say(isReviewed ? everybody ?? held[ticket.id]?.line ?? claude ?? Rules.reviewLine : Rules.noReviewerLine, on: ticket)
        }
    }

    func say(_ line: String, on ticket: Ticket) {
        if ticket.statusLine != line { change(ticket) { $0.statusLine = line } }
    }

    private func queueLine(_ ticket: Ticket) -> String {
        if !hasRoom(for: ticket), freeAgent(.worker, chosen: ticket.agentID) != nil {
            return settings.maxParallel == 1 ? "Waits until nobody else is at work" : "Waits until fewer than \(settings.maxParallel) are at work"
        }
        return ticket.agentID.flatMap(agent).map { "Waiting for \($0.name)" } ?? "Waiting for a free agent"
    }

    /// The most urgent To do ticket that someone can take right now.
    private func nextAssignment() -> (ticket: Ticket, worker: Agent)? {
        guard !isClosed, settings.running, settings.autopilot, !isLimited, trouble == nil, busyWorkers < settings.maxParallel else { return nil }
        // More work would only pile up in front of the reviewers.
        guard board[.review].count(where: { waitsForReviewer($0) && !isOccupied($0) }) < Rules.reviewQueue else { return nil }
        // A worker with a ticket waiting for it in Working should not start another one.
        let promised = Set(board[.working].compactMap { $0.stage == .queued ? $0.agentID : nil })
        for priority in Priority.allCases.reversed() {
            for ticket in board[.todo] where ticket.priority == priority && ticket.stage == nil && !parked.contains(ticket.id) {
                if let worker = freeAgent(.worker, chosen: ticket.agentID, except: promised) { return (ticket, worker) }
            }
        }
        return nil
    }

    private func assignNext() {
        guard let (ticket, worker) = nextAssignment() else { return }
        log(ticket.id, leadActor, .started, "Gave this to \(worker.name)")
        claim(ticket, worker)
    }

    private var leadActor: Actor { agents.first { $0.role == .lead }.map { .agent($0.id) } ?? .system }

    func startOrQueue(_ ticket: Ticket) {
        if let worker = freeAgent(.worker, chosen: ticket.agentID) {
            claim(ticket, worker)
        } else {
            queue(ticket, by: .user)
            // Only now, because a change of lane clears it
            queuedByUser.insert(ticket.id)
        }
    }

    func queue(_ ticket: Ticket, by actor: Actor) {
        if ticket.status != .working { enterWorking(ticket, by: actor, at: board[.working].count) }
        change(ticket) { $0.settle(.queued, queueLine($0)) }
    }

    // MARK: - Setting off

    /// A worker sets off for the card, and meanwhile the ticket gets its worktree. The work begins when both are there.
    func claim(_ ticket: Ticket, _ worker: Agent) {
        guard !isClosed else { return }
        dropHold(ticket.id)
        unpark(ticket.id)
        queuedByUser.remove(ticket.id)
        // The user can be quicker than whoever is just leaving, and two agents never stand at one card
        for other in agents where other.ticketID == ticket.id { sendHome(other) }
        let run = begin(.build, worker, ticket)
        change(ticket) {
            $0.settle(.fetching, "Picking it up")
            $0.agentID = worker.id
        }
        prepare(run)
        onArrival(run) { [unowned self] in
            if ticket.status == .todo { enterWorking(ticket, by: .agent(worker.id), at: 0) }
            log(ticket.id, .agent(worker.id), .started, "Started work")
            setOut(run)
        }
    }

    private func fetchForReview(_ ticket: Ticket, _ reviewer: Agent) {
        let run = begin(.review, reviewer, ticket)
        change(ticket) {
            $0.settle(.reviewing, "\(reviewer.name) is reviewing")
            $0.reviewerID = reviewer.id
            $0.context = nil
        }
        prepare(run)
        onArrival(run) { [unowned self] in
            reviewer.activity = "Reviewing"
            setOut(run)
        }
    }

    /// What is merged is merged, whatever lane its card is in. The lead brings it over, also while paused.
    private func carryMerged() {
        for ticket in [.review, .working, .todo].flatMap({ board[$0] }) where flow(ticket).isMerged && !isOccupied(ticket) {
            guard let lead = freeAgent(.lead) else { return }
            let run = begin(.carry, lead, ticket)
            lead.activity = "Bringing it over"
            onArrival(run) { [unowned self] in
                runs[ticket.id] = nil
                arriveInMerged(ticket, by: .agent(lead.id))
                linger(lead, "Bringing it over")
                tidy(ticket)
            }
        }
    }

    func begin(_ kind: Run.Kind, _ agent: Agent, _ ticket: Ticket) -> Run {
        let run = Run(kind, agent, ticket)
        runs[ticket.id] = run
        agent.status = .working
        agent.ticketID = ticket.id
        agent.activity = "Picking it up"
        jelliesMayMove = true
        return run
    }

    private func onArrival(_ run: Run, _ arrive: @escaping () -> Void) {
        run.cancelArrival = scheduler.after(Rules.fetch) { [unowned self] in
            act {
                run.hasArrived = true
                arrive()
            }
        }
    }

    /// Gets the worktree for a build, or the change to read for a review.
    func prepare(_ run: Run) {
        let ticket = run.ticket
        if run.kind == .review {
            guard let place = ticket.place else { return waitForUser(ticket, .failed("Its folder is gone."), "Its folder is gone") }
            ask(ticket, .stoppable) { [workshop] in
                try await workshop.diff(of: place, limit: Rules.diffLimit)
            } then: { [unowned self] in
                switch $0 {
                case .success(let diff):
                    run.diff = diff
                    run.isPrepared = true
                    setOut(run)
                case .failure(let error): stumble(ticket, "Could not read the change: \(error.words)", needsUser: error.needsUser)
                }
            }
        } else {
            let generation = flow(ticket).generation
            let branch = ticket.place?.branch ?? flow(ticket).branch ?? ticket.branchName(generation)
            note(ticket) { $0.branch = branch }
            ask(ticket, .stoppable) { [workshop, project] in
                try await workshop.prepare(project, branch: branch, folderName: ticket.folderName(generation))
            } learn: { [unowned self] place in
                change(ticket) { $0.place = place }
            } then: { [unowned self] in
                switch $0 {
                case .success:
                    run.isPrepared = true
                    setOut(run)
                case .failure(let error): stumble(ticket, "Could not get a copy of the project: \(error.words)", needsUser: error.needsUser)
                }
            }
        }
    }

    /// Called when the agent arrives and when the ticket is prepared. The second one of the two starts the work.
    func setOut(_ run: Run) {
        guard run.hasArrived, runs[run.ticket.id] === run else { return }
        guard run.isPrepared else {
            guard run.kind == .build else { return }
            change(run.ticket) {
                $0.stage = .planning
                $0.statusLine = Rules.copyLine
            }
            run.agent.activity = Rules.copyLine
            return
        }
        // After a restart or a break the work may be done already, and only has to be saved or checked
        if run.kind == .build, flow(run.ticket).step != nil { takeStep(run.ticket) } else { launch(run) }
    }

    // MARK: - The plan's limit

    var isLimited: Bool { limitedUntil.map { $0 > clock.now } ?? false }

    /// For example "Plan limit reached, goes on at 14:30".
    private var limitLine: String? {
        guard isLimited, let until = limitedUntil else { return nil }
        let isSoon = until.timeIntervalSince(clock.now) < 20 * 3600
        return "Plan limit reached, goes on " + (isSoon ? "at \(until.formatted(date: .omitted, time: .shortened))"
            : "\(until.formatted(.dateTime.weekday(.wide))) at \(until.formatted(date: .omitted, time: .shortened))")
    }

    func beginLimit(until: Date?) {
        let end = until.flatMap { $0 > clock.now ? $0 : nil } ?? clock.now + Rules.unknownLimit
        // Several runs hit the same limit, and the latest word on it is the best one
        setLimit(end)
        waitForLimit()
    }

    /// In short steps, because timers stand still while the Mac sleeps and the plan does not.
    func waitForLimit() {
        cancelLimit?()
        cancelLimit = nil
        guard let end = limitedUntil else { return }
        guard end > clock.now else { return setLimit(nil) }
        cancelLimit = scheduler.after(min(60, end.timeIntervalSince(clock.now))) { [unowned self] in
            cancelLimit = nil
            act { waitForLimit() }
        }
    }

    func endLimit() {
        guard limitedUntil != nil else { return }
        setLimit(nil)
        waitForLimit()
    }
}
