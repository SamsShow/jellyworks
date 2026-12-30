import Foundation

// Merging, and what happens on GitHub. Nothing here merges without a `MergePermit`, and only the merge
// dialog can get one. `merge(with:)` is the only place that calls `Workshop.merge`.

extension Factory {
    // MARK: - Asking the user

    /// What the merge dialog asks about. nil when the ticket is not ready, see `mergeRefusal(for:)`.
    func mergeRequest(for id: String) -> MergeRequest? {
        guard mergeRefusal(for: id) == nil, let ticket = ticket(id), let place = ticket.place, let head = ticket.pullRequest?.head ?? flow(ticket).head
        else { return nil }
        return MergeRequest(ticketID: id, pullRequest: ticket.pullRequest, branch: place.branch, base: project.baseBranch, head: head,
                            size: DiffSize(files: flow(ticket).files, additions: ticket.additions, deletions: ticket.deletions))
    }

    /// Why the ticket cannot be merged now, in words for the user. nil when it is ready.
    func mergeRefusal(for id: String) -> String? {
        guard let ticket = ticket(id) else { return "This ticket is gone." }
        let state = flow(ticket)
        if ticket.status == .merged || state.isMerged { return "It is merged already." }
        if merging.contains(id) { return "It is being merged right now." }
        if ticket.status == .working, case .noChange? = state.need { return "There is nothing to merge. It was finished without a change." }
        guard ticket.status == .review else { return "It has not been reviewed yet." }
        if state.isApproved, let step = state.step, step != .publish { return "It is being brought up to date with \(project.baseBranch)." }
        if state.step == .publish, ticket.pullRequest?.state == .open { return "Its pull request is being updated." }
        if state.step == .publish || (project.gitHub != nil && state.need == .merge && ticket.pullRequest == nil) {
            return "Its pull request is not open yet."
        }
        switch state.need {
        case .merge, .refused: return ticket.place == nil || (ticket.pullRequest == nil && state.head == nil) ? "There is nothing to merge." : nil
        case .conflict: return "It conflicts with \(project.baseBranch)."
        case .closed: return "Its pull request was closed on GitHub."
        case .startsOnServer:
            return state.asksAboutBase == true ? "\(project.baseBranch) is not protected on GitHub, and that waits for your yes." : "It changes what GitHub runs by itself, and that waits for your yes."
        case .noChange: return "There is nothing to merge. It was finished without a change."
        case .checkIsBroken: return "Its check fails with and without the change."
        default: return "It has not been approved yet."
        }
    }

    /// Reviewed, and published if there is GitHub. From here on it waits for the user.
    func becomeReady(_ ticket: Ticket) {
        note(ticket) {
            $0.step = nil
            $0.failures = 0
            $0.need = .merge
        }
        change(ticket) {
            $0.settle(.approved, "Ready to merge")
            $0.progress = 1
        }
        judge(ticket)
    }

    /// Puts what GitHub says about the pull request on the card of a ticket that is ready.
    func judge(_ ticket: Ticket) {
        let state = flow(ticket)
        guard ticket.status == .review, !state.isMerged, let current = state.need, [.merge, .conflict, .closed].contains(current) || current.isRefusal,
              !merging.contains(ticket.id) else { return }
        guard let request = ticket.pullRequest else { return say("Ready to merge", on: ticket) }
        let (need, line): (Need, String) = switch request.state {
        case .merged: (.merge, Rules.mergedLine)
        case .closed: (.closed, "Closed on GitHub")
        case .open where request.isMergeable == false: (.conflict, "Conflicts with \(project.baseBranch)")
        // Somebody added commits on GitHub. They would be merged too.
        case .open where request.head != state.head: (.merge, "Ready, with commits nobody here reviewed")
        case .open where request.isDraft: (.merge, "Ready, but still a draft on GitHub")
        case .open where request.decision == "CHANGES_REQUESTED": (.merge, "Changes requested on GitHub")
        case .open where request.decision == "REVIEW_REQUIRED": (.merge, "Waits for a review on GitHub")
        case .open where request.checks == .failed: (.merge, "Ready, but checks on GitHub failed")
        case .open where request.checks == .running: (.merge, "Ready, checks on GitHub are running")
        case .open: (.merge, "Ready to merge")
        }
        note(ticket) {
            $0.need = need
            if request.isMergeable == true { $0.hasUpdated = false }
        }
        change(ticket) {
            $0.stage = need == .closed ? nil : .approved
            $0.statusLine = line
        }
        if request.state == .merged { sealMerged(ticket, "Merged on GitHub") }
    }

    // MARK: - Merging

    /// Hands the permit over to the errand that uses it. It can be taken out once.
    private final class Envelope {
        private var permit: MergePermit?
        init(_ permit: consuming MergePermit) { self.permit = consume permit }
        func open() -> MergePermit? { permit.take() }
    }

    /// Merges what the user said yes to, and nothing else. If the ticket changed since the user looked, it
    /// does nothing and says so. The card moves only once it is really merged, and then the lead carries it.
    func merge(with permit: consuming MergePermit) {
        let request = permit.request, id = request.ticketID
        guard !isClosed, let ticket = ticket(id) else { return }
        guard let current = mergeRequest(for: id), current.head == request.head, current.branch == request.branch,
              current.base == request.base, current.pullRequest?.number == request.pullRequest?.number else {
            act { log(id, .system, .error, "Not merged, because the ticket changed since you looked") }
            return
        }
        let envelope = Envelope(permit)
        act {
            setMerging(id, true)
            log(id, .user, .note, "Said yes to merging into \(request.base)")
            // It may have been refused before
            note(ticket) { $0.need = .merge }
            change(ticket) {
                $0.settle(.approved, "Merging into \(request.base)")
                $0.progress = 1
            }
            ask(ticket) { [workshop, project] in
                guard let permit = envelope.open() else { throw WorkshopError(message: "This yes was used before.") }
                try await workshop.merge(project, with: permit)
            } learn: { [unowned self] in
                sealMerged(ticket, "Merged after you said yes")
            } after: { [unowned self] in
                setMerging(id, false)
            } then: { [unowned self] in
                guard case .failure(let error) = $0 else { return }
                log(id, .system, .error, "Not merged: \(error.words)")
                // Stays until GitHub says something new about the pull request, or the user tries again
                waitForUser(ticket, .refused(error.words), "Not merged: \(error.words)")
                // It may have moved on, or be merged after all
                checkGitHub()
            }
        }
    }

    /// It is a fact that this is merged. Whoever is still at it goes home, and the lead carries the card.
    private func sealMerged(_ ticket: Ticket, _ how: String) {
        guard self.ticket(ticket.id) === ticket, ticket.status != .merged, !flow(ticket).isMerged else { return }
        let run = runs[ticket.id]
        clear(ticket)
        dropHold(ticket.id)
        unpark(ticket.id)
        queuedByUser.remove(ticket.id)
        note(ticket) {
            $0.isMerged = true
            ($0.need, $0.step, $0.notes, $0.untold) = (nil, nil, nil, [])
        }
        change(ticket) {
            $0.settle(.approved, Rules.mergedLine)
            $0.progress = 1
            $0.context = nil
            $0.pullRequest?.state = .merged
        }
        log(ticket.id, .system, .note, how)
        if let run { log(ticket.id, .system, .note, "\(run.agent.name) was still at work on it. That later work is not merged.") }
    }

    // MARK: - GitHub

    struct Polling {
        var cancel: Cancel?
        var isUnderWay = false
        /// Asked for again while it was under way.
        var isWantedAgain = false
        var lastEnd = -Double.infinity
        /// GitHub did not answer the last time. Said once, not every minute.
        var isFailing = false
        var task: Task<Void, Never>?
    }

    /// Asks GitHub about every pull request now, instead of at the next turn. Also about closed ones, which may be open again.
    func checkGitHub() {
        poll(tickets(withClosed: true))
    }

    private func tickets(withClosed: Bool) -> [Ticket] {
        [.review, .working, .todo].flatMap { board[$0] }.filter {
            guard let state = $0.pullRequest?.state, !flow($0).isMerged else { return false }
            return state == .open || (withClosed && state == .closed && $0.status == .review)
        }
    }

    /// Nothing is scheduled while there is no open pull request.
    func schedulePoll() {
        guard !isClosed, polling.cancel == nil, !polling.isUnderWay, !tickets(withClosed: false).isEmpty else { return }
        let pace = isWatched ? Rules.poll : Rules.pollHidden
        polling.cancel = scheduler.after(max(0, min(pace, polling.lastEnd + pace - clock.uptime))) { [unowned self] in
            polling.cancel = nil
            poll(tickets(withClosed: false))
        }
    }

    func changePollPace() {
        polling.cancel?()
        polling.cancel = nil
        schedulePoll()
    }

    /// One pull request after another, and never two rounds at the same time.
    private func poll(_ tickets: [Ticket]) {
        guard !isClosed else { return }
        if polling.isUnderWay {
            polling.isWantedAgain = true
            return
        }
        polling.cancel?()
        polling.cancel = nil
        guard !tickets.isEmpty else { return }
        polling.isUnderWay = true
        errandsUnderWay += 1
        polling.task = Task { [self] in
            for ticket in tickets {
                guard !isClosed, self.ticket(ticket.id) === ticket, let before = ticket.pullRequest else { continue }
                do {
                    let now = try await workshop.refresh(project, before)
                    polling.isFailing = false
                    act { learn(now, before, about: ticket) }
                } catch {
                    if !polling.isFailing, !isClosed { log(nil, .system, .error, "GitHub did not answer: \(error.words)") }
                    polling.isFailing = true
                }
            }
            errandsUnderWay -= 1
            polling.isUnderWay = false
            polling.lastEnd = clock.uptime
            let again = polling.isWantedAgain
            polling.isWantedAgain = false
            if again { checkGitHub() } else { act {} }
        }
    }

    private func learn(_ now: PullRequest, _ before: PullRequest, about ticket: Ticket) {
        guard self.ticket(ticket.id) === ticket, ticket.status != .merged, ticket.pullRequest?.number == now.number else { return }
        // Merged is final, so it counts whatever else is going on
        if now.state == .merged {
            change(ticket) { $0.pullRequest = now }
            return sealMerged(ticket, "Merged on GitHub")
        }
        // Anything else may be older than what a push or a merge has told us meanwhile
        guard now != before, ticket.pullRequest == before, !line(ticket).isStepping, !merging.contains(ticket.id) else { return }
        change(ticket) { $0.pullRequest = now }
        if now.state != before.state {
            log(ticket.id, .system, .note, "Pull request #\(now.number) was \(now.state == .closed ? "closed" : "opened again") on GitHub")
        }
        judge(ticket)
    }
}
