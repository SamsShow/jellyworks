import Foundation

// What the user can do with a ticket. Merging has its own file.

extension Factory {
    @discardableResult
    func createTicket(title: String, details: String = "", labels: [TicketLabel] = [], priority: Priority = .medium,
                      agentID: String? = nil, brain: BrainOverride = BrainOverride()) -> Ticket {
        act {
            let ticket = newTicket(title: title, details: details, labels: labels, priority: priority)
            ticket.agentID = worker(agentID)?.id
            ticket.brain = brain
            board.insert(ticket, at: board[.todo].count)
            saver.touch(ticket)
            saver.touchBoard()
            jelliesMayMove = true
            log(ticket.id, .user, .created, "Created the ticket")
            return ticket
        }
    }

    /// Title, details, labels, priority, agentID and brain. The agent can only change while nobody is on the ticket.
    func edit(_ ticket: Ticket, _ change: (Ticket) -> Void) {
        guard self.ticket(ticket.id) === ticket else { return }
        act {
            let chosen = ticket.agentID
            self.change(ticket, change)
            if ticket.agentID != chosen, !canReassign(ticket) || (ticket.agentID != nil && worker(ticket.agentID) == nil) {
                ticket.agentID = chosen
            }
            passOnBrains()
        }
    }

    /// Whether another worker can be chosen for the ticket right now.
    func canReassign(_ ticket: Ticket) -> Bool {
        runs[ticket.id] == nil && !flow(ticket).isMerged && (ticket.status == .todo || ticket.status == .working)
    }

    /// Puts the ticket in front of `before`, or at the end. A change of lane stops whatever run was on it.
    /// Nothing gets to Merged this way, see `mergeRequest(for:)`. Ask `refusal(_:to:)` for the reason when nothing happens.
    func move(_ id: String, to status: TicketStatus, before: String? = nil) {
        guard let ticket = ticket(id), !isClosed, refusal(id, to: status) == nil else { return }
        act {
            guard ticket.status != status else {
                board.reorder(ticket, before: before)
                saver.touchBoard()
                jelliesMayMove = true
                return
            }
            let origin = ticket.status
            let index = board.index(of: before, in: status)
            log(id, .user, .moved, "Moved to \(status.laneName)")
            switch status {
            case .todo:
                returnToList(ticket, by: .user, at: index)
                park(ticket)
            case .working:
                enterWorking(ticket, by: .user, at: index)
                if origin == .review { note(ticket) { $0.notes = $0.notes ?? Rules.movedBack } }
                note(ticket) { $0.startCounting() }
                letAnyoneTake(ticket, from: origin)
                startOrQueue(ticket)
            case .review:
                enterReview(ticket, by: .user, at: index)
                note(ticket) {
                    $0.startCounting()
                    $0.step = .commit
                }
            case .merged:
                break
            }
        }
    }

    /// Why the ticket cannot go to that lane, in words for the user. nil when it can.
    func refusal(_ id: String, to status: TicketStatus) -> String? {
        guard let ticket = ticket(id) else { return "This ticket is gone." }
        if ticket.status == status { return nil }
        if merging.contains(id) { return "It is being merged right now." }
        if flow(ticket).isMerged, ticket.status != .merged { return "It is merged already." }
        switch status {
        case .todo, .working: return nil
        case .review: return ticket.status != .merged && ticket.place != nil ? nil : "There is nothing to review yet."
        case .merged: return mergeRefusal(for: id) ?? "Only you can merge. Use Approve and merge."
        }
    }

    /// Whether `start` would do something.
    func canStart(_ ticket: Ticket) -> Bool {
        guard runs[ticket.id] == nil, !flow(ticket).isMerged, !merging.contains(ticket.id) else { return false }
        switch ticket.status {
        case .todo: return true
        case .working: return ticket.stage == .queued || need(of: ticket) != nil
        case .review:
            return switch need(of: ticket) {
            case .noChange, .rounds, .checkFails, .checkIsBroken, .stopped, .failed: true
            case .merge, .conflict, .closed, .startsOnServer, .refused, nil: false
            }
        case .merged: return false
        }
    }

    /// Gives a ticket to a worker, or queues it when none is free. A ticket that waits for the user goes on where it was.
    func start(_ id: String, with agentID: String? = nil) {
        guard let ticket = ticket(id), !isClosed, canStart(ticket) else { return }
        if agentID != nil, worker(agentID) == nil { return }
        act {
            if let agentID { change(ticket) { $0.agentID = agentID } }
            log(id, .user, .started, "Started the ticket")
            // The user may know better than the last message about the plan, or have put right what was wrong
            endLimit()
            setTrouble(nil)
            dropHold(id)
            let need = need(of: ticket)
            note(ticket) { $0.startCounting() }
            guard ticket.status == .review else { return startOrQueue(ticket) }
            switch need {
            case .stopped, .failed, .checkIsBroken:
                // A step that is still open is taken up by the next dispatch
                awaitReview(ticket)
            default:
                enterWorking(ticket, by: .user, at: 0)
                letAnyoneTake(ticket, from: .review)
                startOrQueue(ticket)
            }
        }
    }

    /// Whether `stop` would do something.
    func canStop(_ ticket: Ticket) -> Bool {
        guard !flow(ticket).isMerged, !merging.contains(ticket.id) else { return false }
        if ticket.status == .review { return need(of: ticket) == nil }
        return runs[ticket.id] != nil || ticket.stage == .queued
    }

    /// The work so far is kept. A stopped build goes back to To do. A stopped review stays where it is and waits for the user.
    func stop(_ id: String) {
        guard let ticket = ticket(id), !isClosed, canStop(ticket) else { return }
        act {
            if ticket.status == .review {
                log(id, .user, .stopped, "Stopped the review")
                waitForUser(ticket, .stopped, "Stopped")
            } else {
                log(id, .user, .stopped, "Stopped the run")
                if ticket.status == .todo { shelve(ticket) } else { returnToList(ticket, by: .user, at: 0) }
                park(ticket)
            }
        }
    }

    /// Whether the user can approve the ticket instead of a reviewer. What is not saved and checked yet cannot be.
    func canApprove(_ ticket: Ticket) -> Bool {
        let state = flow(ticket)
        guard ticket.status == .review, ticket.place != nil, state.head != nil, state.step == nil, !state.isApproved, !state.isMerged else { return false }
        return switch state.need {
        case nil, .rounds, .stopped, .failed: true
        case .merge, .noChange, .checkFails, .checkIsBroken, .conflict, .closed, .startsOnServer, .refused: false
        }
    }

    /// Whether the user can go on without the check, because it fails and cannot or need not be put right.
    func canSkipCheck(_ ticket: Ticket) -> Bool {
        guard ticket.place != nil, flow(ticket).head != nil else { return false }
        return switch need(of: ticket) {
        case .checkFails, .checkIsBroken: true
        default: false
        }
    }

    /// For this ticket and this check command only. What comes after the check comes now: a review, or the pull request
    /// if the change was approved before.
    func skipCheck(_ id: String) {
        guard let ticket = ticket(id), !isClosed, canSkipCheck(ticket), let command = project.checkCommand else { return }
        act {
            log(id, .user, .note, "Goes on without \(command)")
            if ticket.status == .working { enterReview(ticket, by: .user, at: 0) }
            note(ticket) {
                $0.startCounting()
                $0.skippedCheck = command.trimmingCharacters(in: .whitespacesAndNewlines)
                ($0.step, $0.notes, $0.failedCheck) = (nil, nil, nil)
            }
            passOn(ticket)
        }
    }

    /// The user has seen which files start something on GitHub, and lets exactly these go out. That opens or updates the pull
    /// request. It merges nothing. When the question was about a base that GitHub does not protect, the yes is for the project.
    func publishAnyway(_ id: String) {
        guard let ticket = ticket(id), !isClosed, case .startsOnServer(let files)? = need(of: ticket) else { return }
        act {
            if flow(ticket).asksAboutBase == true {
                log(id, .user, .note, "Lets pull requests of this project go to GitHub although \(project.baseBranch) is not protected there")
                updateSettings { [base = project.baseBranch] in $0.knownOpenBase = base }
            } else {
                log(id, .user, .note, "Let these go to GitHub: \(files.joined(separator: ", "))")
            }
            note(ticket) {
                $0.startCounting()
                // A yes to files of this change stays when the question was about the base
                if $0.asksAboutBase == true { $0.asksAboutBase = nil } else { ($0.allowedMark, $0.askedMark) = ($0.askedMark, nil) }
                $0.step = .publish
            }
            change(ticket) { $0.settle(.openingPR, "Approved") }
        }
    }

    /// The user has protected the base on GitHub, or says so. GitHub is asked again, and nothing is allowed by this.
    func lookAtBaseAgain(_ id: String) {
        guard let ticket = ticket(id), !isClosed, case .startsOnServer? = need(of: ticket), flow(ticket).asksAboutBase == true else { return }
        act {
            note(ticket) {
                $0.startCounting()
                ($0.asksAboutBase, $0.step) = (nil, .publish)
            }
            change(ticket) { $0.settle(.openingPR, "Approved") }
        }
    }

    /// Whether the ticket can be closed without merging anything: there is no change, or its pull request was closed.
    func canClose(_ ticket: Ticket) -> Bool {
        return switch need(of: ticket) {
        case .noChange, .closed: true
        default: false
        }
    }

    /// Takes a ticket that is done off the board. It stays in the database with its history, see `closedTickets(matching:)`.
    /// Its folder goes if no work is lost with it.
    func closeTicket(_ id: String) {
        guard let ticket = ticket(id), !isClosed, canClose(ticket) else { return }
        act {
            log(id, .user, .note, "Closed the ticket")
            change(ticket) { $0.settle(nil, nil) }
            let place = likelyPlace(of: ticket)
            takeOff(ticket)
            forget(ticket, forGood: false)
            tidy(ticket, orElse: place)
        }
    }

    private func takeOff(_ ticket: Ticket) {
        clear(ticket)
        dropHold(ticket.id)
        queuedByUser.remove(ticket.id)
        unpark(ticket.id)
        if ticket.status == .merged { countMerged(-1) }
        board.remove(ticket)
        saver.touchBoard()
        jelliesMayMove = true
    }

    /// The user's own review, whether a reviewer is at it, has given up, or is not there at all. The app then opens
    /// the pull request as always. It merges nothing: that is a question of its own, see `mergeRequest(for:)`.
    func approve(_ id: String) {
        guard let ticket = ticket(id), !isClosed, canApprove(ticket) else { return }
        act {
            log(id, .user, .review, "Approved it")
            clear(ticket)
            dropHold(id)
            change(ticket) { $0.reviewerID = nil }
            deliver(ticket)
        }
    }

    /// Notes for the worker. An agent at work on the change hears them at its next step. Otherwise the ticket
    /// goes back to its worker, in the same conversation, from any lane but Merged.
    func sendBack(_ id: String, notes: String) {
        let notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ticket = ticket(id), !isClosed, !notes.isEmpty, ticket.status != .merged, refusal(id, to: .working) == nil else { return }
        act {
            log(id, .user, .note, notes)
            if let run = runs[id], run.kind == .build, let handle = run.handle { return tell(ticket, handle, notes) }
            let origin = ticket.status
            if origin == .working { clear(ticket) } else { enterWorking(ticket, by: .user, at: 0) }
            endLimit()
            setTrouble(nil)
            dropHold(id)
            note(ticket) {
                $0.startCounting()
                $0.step = nil
                $0.notes = [$0.notes, "The user says: \(notes)"].compactMap(\.self).joined(separator: "\n\n")
            }
            letAnyoneTake(ticket, from: origin)
            startOrQueue(ticket)
        }
    }

    /// Written down first, because the run can end before the agent has read it.
    private func tell(_ ticket: Ticket, _ handle: any RunHandle, _ words: String) {
        note(ticket) { $0.untold.append(words) }
        handle.tell(words)
    }

    /// The answer to an open question. Typing something instead of Allow or Don't allow means no, and the agent hears what was typed.
    func answer(_ id: String, _ text: String) {
        guard let ticket = ticket(id), let question = ticket.question else { return }
        guard question.permission != nil else { return reply(id, .text(text), text) }
        let handle = runs[id]?.handle
        reply(id, .deny, "No. \(text)")
        if let handle { tell(ticket, handle, text) }
    }

    /// The answer to a question that asks for permission.
    func answer(_ id: String, isAllowed: Bool) {
        guard ticket(id)?.question?.permission != nil else { return }
        reply(id, isAllowed ? .allow : .deny, isAllowed ? "Allowed it" : "Did not allow it")
    }

    private func reply(_ id: String, _ answer: Answer, _ words: String) {
        guard let ticket = ticket(id), let run = runs[id], let handle = run.handle else { return }
        act {
            log(id, .user, .answer, words)
            change(ticket) {
                $0.question = nil
                $0.stage = run.stageBeforeQuestion
                $0.statusLine = "Got it, carrying on"
            }
            run.agent.status = .working
            run.agent.activity = "Got it, carrying on"
            handle.answer(answer)
        }
    }

    /// Does nothing unless an agent is at work on the ticket.
    func compact(_ id: String) {
        guard let handle = runs[id]?.handle, ticket(id)?.context?.isCompacting != true else { return }
        act { handle.compact() }
    }

    // MARK: - Deleting

    /// What the user should know before deleting the ticket, in short sentences. Empty when there is nothing to lose.
    func whatDeletingMeans(_ id: String) -> [String] {
        guard let ticket = ticket(id) else { return [] }
        let state = flow(ticket)
        var facts: [String] = []
        if let run = runs[id], run.kind != .carry { facts.append("\(run.agent.name) is at work on it and will be stopped.") }
        if let request = ticket.pullRequest, request.state == .open, !state.isMerged {
            facts.append("Pull request #\(request.number) stays open on GitHub.")
        }
        if ticket.status != .merged, !state.isMerged, let place = ticket.place, state.files > 0, !isPublished(ticket) {
            facts.append("Its changes to \(state.files.of("file")) are only on this Mac. They stay in \(place.folder.path).")
        }
        return facts
    }

    /// Everything the crew did is in the pull request.
    private func isPublished(_ ticket: Ticket) -> Bool {
        let state = flow(ticket)
        return ticket.status == .review && state.step == nil && state.head != nil && ticket.pullRequest?.head == state.head
    }

    /// Stops the run. The worktree goes only if its work is safe somewhere else. Does nothing during a merge.
    func deleteTicket(_ id: String) {
        guard let ticket = ticket(id), !isClosed, !merging.contains(id) else { return }
        act {
            let place = likelyPlace(of: ticket)
            takeOff(ticket)
            forget(ticket, forGood: true)
            log(nil, .user, .note, "Deleted \(ticket.key), \(ticket.title)")
            tidy(ticket, orElse: place)
        }
    }
}
