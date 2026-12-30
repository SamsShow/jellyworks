import Foundation

// Changing lanes, and agents coming and going.

extension Factory {
    /// The only way a ticket changes lane. The user and the system take it away from whoever is on it.
    private func transfer(_ ticket: Ticket, to status: TicketStatus, by actor: Actor, at index: Int, _ change: (Ticket) -> Void) {
        willMove?(ticket, status, actor)
        if case .agent = actor {} else { clear(ticket) }
        dropHold(ticket.id)
        unpark(ticket.id)
        queuedByUser.remove(ticket.id)
        countMerged((status == .merged ? 1 : 0) - (ticket.status == .merged ? 1 : 0))
        if ticket.status == .merged { startOver(ticket) }
        board.transfer(ticket, to: status, at: index)
        saver.touchBoard()
        self.change(ticket, change)
        note(ticket) { ($0.need, $0.isApproved) = (nil, false) }
        jelliesMayMove = true
    }

    /// What is merged is done. Opened again it is a new piece of work, with a branch of its own.
    private func startOver(_ ticket: Ticket) {
        ticket.startOver()
        note(ticket) { $0 = FlowState(generation: $0.generation + 1) }
    }

    func enterWorking(_ ticket: Ticket, by actor: Actor, at index: Int) {
        transfer(ticket, to: .working, by: actor, at: index) {
            $0.settle(nil, nil)
            $0.agentID = worker($0.agentID)?.id
            // Those were the reviewer's numbers
            if $0.reviewerID != nil { $0.context = nil }
            $0.reviewerID = nil
        }
        if case .agent = actor {} else { note(ticket) { $0.step = nil } }
    }

    func enterReview(_ ticket: Ticket, by actor: Actor, at index: Int) {
        transfer(ticket, to: .review, by: actor, at: index) {
            $0.settle(.checks, Rules.reviewLine)
            $0.agentID = worker($0.agentID)?.id
            $0.reviewerID = nil
        }
        note(ticket) { $0.step = nil }
    }

    /// Back to To do. The work so far stays, so the next run can go on from there.
    func returnToList(_ ticket: Ticket, by actor: Actor, at index: Int) {
        let (origin, chosen) = (ticket.status, chosenAgent(for: ticket))
        transfer(ticket, to: .todo, by: actor, at: index) {
            $0.shelve(for: origin == .merged ? nil : chosen)
            if origin == .review { $0.context = nil }
        }
        note(ticket) { $0.step = nil }
    }

    /// The same for a ticket that never left To do.
    func shelve(_ ticket: Ticket) {
        let chosen = chosenAgent(for: ticket)
        clear(ticket)
        change(ticket) { $0.shelve(for: chosen) }
    }

    /// Who the ticket is meant for, as opposed to who happened to pick it up. Ask before the run ends.
    private func chosenAgent(for ticket: Ticket) -> String? {
        let id = if let run = runs[ticket.id] { run.chosenID } else { ticket.agentID }
        return worker(id)?.id
    }

    /// Only for a ticket that is merged for real. Merged is newest first, so it goes on top.
    func arriveInMerged(_ ticket: Ticket, by actor: Actor) {
        guard flow(ticket).isMerged else { return }
        transfer(ticket, to: .merged, by: actor, at: 0) {
            $0.settle(nil, nil)
            $0.progress = 1
            $0.context = nil
            $0.mergedAt = clock.now
        }
        log(ticket.id, actor, .merged, "Merged into \(project.baseBranch)")
        for old in board.trimMerged(to: Rules.mergedLimit) { forget(old, forGood: false) }
    }

    func awaitReview(_ ticket: Ticket) {
        change(ticket) {
            $0.settle(.checks, Rules.reviewLine)
            $0.context = nil
            $0.reviewerID = nil
        }
    }

    /// Nobody goes on with this until the user has had a look. The ticket stays in its lane.
    func waitForUser(_ ticket: Ticket, _ need: Need, _ line: String) {
        clear(ticket)
        dropHold(ticket.id)
        note(ticket) { $0.need = need }
        change(ticket) { $0.settle(nil, line) }
    }

    // MARK: - Agents

    /// Ends the run on a ticket, sends home everyone who is still at it, and drops what the workshop was asked for it.
    func clear(_ ticket: Ticket) {
        lines[ticket.id]?.takeAway()
        measuring.removeValue(forKey: ticket.id)?()
        if let run = runs.removeValue(forKey: ticket.id) {
            run.cancelArrival()
            // Reviewers only read
            if run.kind == .build, let handle = run.handle { waitForEnd(of: handle, on: ticket) }
            run.endTalk()
        }
        for agent in agents where agent.ticketID == ticket.id { sendHome(agent) }
    }

    func linger(_ agent: Agent, _ line: String) {
        agent.status = .working
        agent.activity = line
        leaving[agent.id] = scheduler.after(Rules.carry) { [unowned self] in act { sendHome(agent) } }
    }

    func sendHome(_ agent: Agent) {
        leaving.removeValue(forKey: agent.id)?()
        homeCounter += 1
        wentHome[agent.id] = homeCounter
        agent.status = .idle
        agent.ticketID = nil
        agent.activity = agent.role.idleLine
        jelliesMayMove = true
    }

    /// Before an agent leaves or changes role: free it, and let go of the tickets that expect it.
    func takeOffFloor(_ agent: Agent) {
        if let run = agent.ticketID.flatMap({ runs[$0] }), run.agent === agent {
            if run.kind != .carry { log(run.ticket.id, .user, .stopped, "Took \(agent.name) off this") }
            if run.kind == .build, run.ticket.status != .todo {
                returnToList(run.ticket, by: .user, at: 0)
            } else if run.kind == .build {
                shelve(run.ticket)
            } else {
                clear(run.ticket)
                if run.kind == .review { awaitReview(run.ticket) }
            }
        } else if agent.ticketID != nil {
            sendHome(agent)
        }

        for ticket in [.todo, .working, .review].flatMap({ board[$0] }) {
            if ticket.agentID == agent.id { change(ticket) { $0.agentID = nil } }
            if ticket.reviewerID == agent.id { change(ticket) { $0.reviewerID = nil } }
        }
    }

    /// The chosen agent if it is free, or whoever has been home longest when nobody was chosen.
    func freeAgent(_ role: AgentRole, chosen: String? = nil, except: Set<String> = []) -> Agent? {
        let free = agents.filter { $0.role == role && $0.ticketID == nil }
        if let chosen { return free.first { $0.id == chosen } }
        return free.filter { !except.contains($0.id) }.min { wentHome[$0.id, default: 0] < wentHome[$1.id, default: 0] }
    }

    /// From To do the chosen agent counts. Otherwise the author is only the first pick.
    func letAnyoneTake(_ ticket: Ticket, from origin: TicketStatus) {
        if origin != .todo, freeAgent(.worker, chosen: ticket.agentID) == nil { change(ticket) { $0.agentID = nil } }
    }

    /// The id may belong to someone who left or changed role since.
    func worker(_ id: String?) -> Agent? {
        id.flatMap(agent).flatMap { $0.role == .worker ? $0 : nil }
    }

    func isOccupied(_ ticket: Ticket) -> Bool { agents.contains { $0.ticketID == ticket.id } }

    var busyWorkers: Int { agents.count { $0.role == .worker && $0.ticketID != nil } }

    // MARK: - Breaks

    func hold(_ ticket: Ticket, for seconds: Double, _ line: String) {
        dropHold(ticket.id)
        held[ticket.id] = Hold(line: line, cancel: scheduler.after(seconds) { [unowned self] in
            held[ticket.id] = nil
            act {}
        })
    }

    func dropHold(_ id: String) { held.removeValue(forKey: id)?.cancel() }
}
