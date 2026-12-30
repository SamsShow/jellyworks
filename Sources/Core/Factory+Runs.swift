import Foundation

// Talking with an agent at work.

extension Factory {
    /// Starts the conversation, or carries on in the one the ticket already has.
    func launch(_ run: Run) {
        let (ticket, agent) = (run.ticket, run.agent)
        guard !isClosed, let place = ticket.place else { return }
        if run.kind == .build {
            change(ticket) {
                $0.stage = .planning
                $0.statusLine = "Planning"
                $0.progress = 0
                $0.question = nil
            }
            agent.activity = "Planning"
        } else {
            // A review is a conversation of its own, so it does not start with the worker's numbers.
            change(ticket) { $0.context = nil }
        }
        agent.status = .working
        run.brain = brain(for: ticket, by: agent)
        run.talk += 1
        run.isTalking = true
        talks += 1
        run.order = talks
        note(ticket) { $0.runs += 1 }
        let talk = run.talk
        let job = RunJob(kind: run.kind == .review ? .review : .build, project: project, place: place, ticket: ticket, agent: agent,
                         brain: run.brain!, notes: run.kind == .build ? notes(for: run) : nil, diff: run.diff)
        run.isResumed = false
        let handle = runner.start(job) { [weak self, weak run] event in
            guard let self, let run, runs[ticket.id] === run, run.talk == talk, run.isTalking else { return }
            receive(event, from: run)
        }
        if runs[ticket.id] === run, run.talk == talk, run.isTalking { run.handle = handle } else { handle.stop() }
    }

    /// What a worker hears when it does not start from nothing. nil for the first run of a ticket.
    private func notes(for run: Run) -> String? {
        let ticket = run.ticket
        takeUpUntold(ticket)
        let state = flow(ticket), brief = "\(ticket.title)\n\n\(ticket.details)"
        note(ticket) { $0.briefed = brief }
        // First, because nothing else can go on before that
        let conflicts = state.openConflicts.map { Rules.conflictNotes(project.baseBranch, $0, withGitHub: state.conflictsWithGitHub == true) }
        run.knowsConflicts = conflicts != nil
        guard ticket.sessionID != nil else {
            let parts = [conflicts, state.notes].compactMap(\.self)
            return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
        }
        var parts = (run.isResumed ? [Rules.carryOnAfterQuit] : []) + [conflicts].compactMap(\.self)
        if let briefed = state.briefed, briefed != brief { parts.append("The ticket was changed. It now says:\n\(brief)") }
        if let notes = state.notes { parts.append(notes) }
        return parts.isEmpty ? Rules.carryOn : parts.joined(separator: "\n\n")
    }

    /// What the last run did not get to read. From here on it is a note like any other, and stays until a build is finished.
    @discardableResult private func takeUpUntold(_ ticket: Ticket) -> Bool {
        let words = flow(ticket).untold
        guard !words.isEmpty else { return false }
        note(ticket) {
            $0.untold = []
            $0.notes = ([$0.notes].compactMap(\.self) + words.map { "The user says: \($0)" }).joined(separator: "\n\n")
        }
        return true
    }

    private func receive(_ event: RunEvent, from run: Run) {
        let (ticket, agent) = (run.ticket, run.agent)
        let actor = Actor.agent(agent.id)
        switch event {
        case .stage(let stage, let line, let progress):
            change(ticket) {
                $0.stage = run.kind == .review ? .reviewing : [.planning, .editing, .testing].contains(stage) ? stage : .editing
                $0.statusLine = line
                $0.progress = progress
                $0.question = nil
            }
            agent.status = .working
            agent.activity = line
        case .touchedFiles:
            if run.kind == .build { measureSoon(ticket) }
        case .log(let kind, let text):
            log(ticket.id, actor, kind, text)
        case .session(let id):
            // The ticket keeps the worker's session, so changes can be made where the work was done.
            if run.kind == .build { change(ticket) { $0.sessionID = id } }
        case .heard(let words):
            note(ticket) { state in state.untold.firstIndex(of: words).map { _ = state.untold.remove(at: $0) } }
        case .plan(let use): setPlan(use)
        case .spent(let tokens): note(ticket) { $0.tokens += tokens }
        case .context(let used, let window):
            // Only a real answer has numbers. From a conversation that began after the one that showed the trouble it means that
            // this is over, and whoever waited for it can begin. An older one may simply not have noticed.
            if trouble != nil, run.order > troubledTalk { act { setTrouble(nil) } }
            change(ticket) {
                var context = $0.context ?? ContextUse(used: used, window: window)
                context.used = used
                context.window = window
                $0.context = context
            }
        case .compacting:
            run.lineBeforeCompacting = ticket.statusLine
            change(ticket) {
                $0.context?.isCompacting = true
                $0.statusLine = Rules.compactingLine
            }
        case .compacted(let before, let after):
            change(ticket) {
                $0.context?.used = after
                $0.context?.compactions += 1
                $0.context?.isCompacting = false
                if $0.statusLine == Rules.compactingLine { $0.statusLine = run.lineBeforeCompacting }
            }
            log(ticket.id, actor, .compacted, "Compacted \(before.inThousands) to \(after.inThousands) tokens")
        case .question(let question):
            // A second question before the first is answered goes back to the same place
            if ticket.stage != .waiting { run.stageBeforeQuestion = ticket.stage }
            change(ticket) {
                $0.stage = .waiting
                $0.statusLine = question.permission == nil ? "Has a question" : "Asks for permission"
                $0.question = question
            }
            agent.status = .waiting
            agent.activity = ticket.statusLine ?? ""
            log(ticket.id, actor, .question, [question.text, question.permission?.subject].compactMap(\.self).joined(separator: "\n"))
        case .limited(let until):
            act {
                run.hearEnd()
                log(ticket.id, actor, .note, "Reached the plan's limit")
                beginLimit(until: until)
                clear(ticket)
                if run.kind == .build { queue(ticket, by: .system) } else { awaitReview(ticket) }
            }
        case .done(let summary):
            act {
                run.hearEnd()
                run.kind == .build ? finishBuild(run, summary) : approve(run, summary)
            }
        case .changesRequested(let summary):
            act {
                run.hearEnd()
                requestChanges(run, summary)
            }
        case .failed(let reason):
            act {
                run.hearEnd()
                stumble(ticket, run.kind == .build ? "The run failed: \(reason)" : "The review failed: \(reason)")
            }
        case .blocked(let reason):
            act {
                run.hearEnd()
                log(ticket.id, actor, .error, reason)
                setTrouble(reason)
                troubledTalk = max(troubledTalk, run.order)
                waitForUser(ticket, .failed(reason), reason.firstSentence)
            }
        }
    }

    /// The user has put right what kept Claude from working. Whoever was stopped by it goes on.
    func tryClaudeAgain() {
        guard !isClosed, let trouble else { return }
        act {
            setTrouble(nil)
            for ticket in waitingForUser where need(of: ticket) == .failed(trouble) { start(ticket.id) }
        }
    }

    /// Tells the runs whose model, thinking or compacting changed under them.
    func passOnBrains() {
        for run in runs.values {
            guard let handle = run.handle, let old = run.brain else { continue }
            let new = brain(for: run.ticket, by: run.agent)
            guard new != old else { continue }
            run.brain = new
            handle.use(new)
        }
    }

    // MARK: - What a run leads to

    private func finishBuild(_ run: Run, _ summary: String) {
        let ticket = run.ticket
        log(ticket.id, .agent(run.agent.id), .note, summary)
        change(ticket) {
            $0.summary = summary
            $0.context?.isCompacting = false
        }
        // The user said something that it did not get to read any more. That comes first, before anybody reviews this.
        if takeUpUntold(ticket) {
            note(ticket) { $0.failures = 0 }
            return launch(run)
        }
        note(ticket) {
            $0.step = .commit
            $0.notes = nil
            $0.failures = 0
            if run.knowsConflicts, $0.openConflicts != nil { $0.hasSettled = true }
        }
        takeStep(ticket)
    }

    private func approve(_ run: Run, _ summary: String) {
        let ticket = run.ticket
        runs[ticket.id] = nil
        log(ticket.id, .agent(run.agent.id), .review, summary)
        linger(run.agent, "Approved")
        deliver(ticket)
    }

    private func requestChanges(_ run: Run, _ summary: String) {
        let ticket = run.ticket, actor = Actor.agent(run.agent.id)
        log(ticket.id, actor, .review, "Asked for changes: \(summary)")
        note(ticket) {
            $0.rounds += 1
            $0.failures = 0
            $0.notes = "A reviewer read the change and asks for this:\n\(summary)"
        }
        change(ticket) { $0.context = nil }
        if flow(ticket).rounds >= Rules.rounds {
            return waitForUser(ticket, .rounds(summary), "Reviewed \(Rules.rounds) times and still not right")
        }
        runs[ticket.id] = nil
        enterWorking(ticket, by: actor, at: 0)
        change(ticket) { $0.settle(.queued, "Changes requested") }
        linger(run.agent, "Asked for changes")
    }

    /// Something went wrong. It is tried again after a break, and after a few times in a row the user decides.
    /// The step stays, so what is tried again is the step and not the whole run. With `needsUser` the user decides at once.
    func stumble(_ ticket: Ticket, _ what: String, needsUser: Bool = false) {
        log(ticket.id, runs[ticket.id].map { .agent($0.agent.id) } ?? .system, .error, what)
        note(ticket) { $0.failures += 1 }
        let failures = flow(ticket).failures
        guard failures <= Rules.breaks.count, !needsUser else {
            if ticket.status == .todo { enterWorking(ticket, by: .system, at: 0) }
            return waitForUser(ticket, .failed(what), needsUser ? what.firstSentence : "Needs your help")
        }
        clear(ticket)
        if ticket.status == .review {
            if flow(ticket).step == .publish { change(ticket) { $0.settle(.openingPR, nil) } } else { awaitReview(ticket) }
        } else {
            queue(ticket, by: .system)
        }
        let line = "\(what.firstSentence) Tries again soon."
        hold(ticket, for: Rules.breaks[failures - 1], line)
        say(line, on: ticket)
    }
}
