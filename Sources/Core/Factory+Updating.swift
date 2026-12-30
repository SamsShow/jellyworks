import Foundation

// Bringing a ticket that is ready up to date with its base, when they conflict or when the user asks. The base
// is merged into the ticket's branch, never the other way round.

extension Factory {
    /// Whether `bringUpToDate` would do something: the ticket is ready.
    func canBringUpToDate(_ ticket: Ticket) -> Bool {
        let state = flow(ticket)
        guard ticket.status == .review, ticket.place != nil, state.isApproved, state.step == nil, !state.isMerged, !merging.contains(ticket.id),
              state.need.map({ [.merge, .conflict].contains($0) || $0.isRefusal }) == true else { return false }
        return ticket.pullRequest.map { $0.state == .open } ?? (project.gitHub == nil)
    }

    /// Merges the newest base into the ticket's branch, and before that what somebody else has pushed to it. Without conflicts
    /// the ticket is checked and published again, and reviewed if something in it is new. With conflicts it goes back to its
    /// worker, and then through check and review once more.
    func bringUpToDate(_ id: String) {
        guard let ticket = ticket(id), !isClosed, canBringUpToDate(ticket) else { return }
        act {
            log(id, .user, .note, "Asked to bring it up to date with \(project.baseBranch)")
            beginUpdate(ticket)
        }
    }

    /// The app does it by itself once for every conflict. After that it is up to the user.
    func hasNewConflict(_ ticket: Ticket) -> Bool {
        flow(ticket).need == .conflict && !flow(ticket).hasUpdated && canBringUpToDate(ticket)
    }

    /// The next dispatch takes the step.
    func beginUpdate(_ ticket: Ticket) {
        note(ticket) {
            $0.startCounting()
            $0.step = .update
            $0.hasUpdated = true
        }
        change(ticket) { $0.settle(.checks, updateLine) }
    }

    private var updateLine: String { "Bringing it up to date with \(project.baseBranch)" }

    func update(_ ticket: Ticket, _ place: Workplace) {
        show(ticket, .checks, updateLine, 0)
        let reviewed = flow(ticket).isApproved ? flow(ticket).head : nil
        ask(ticket, .stoppable) { [workshop, project] in
            let result = try await workshop.bringUpToDate(project, place, reviewed: reviewed)
            // The numbers are only for show, so no trouble about them
            return (result, size: try? await workshop.size(of: result.place))
        } learn: { [unowned self] result, size in
            // From now on the change is measured against the newer base, whatever happens to the ticket
            if ticket.place?.folder == place.folder { change(ticket) { $0.place = result.place } }
            if let size { setSize(size, of: ticket) }
            // The merge is open in the folder now, whoever works there next
            note(ticket) {
                $0.forgetConflicts()
                if !result.conflicts.isEmpty { ($0.openConflicts, $0.conflictsWithGitHub) = (result.conflicts, result.isWithGitHub) }
            }
        } then: { [unowned self] in
            line(ticket).isStepping = false
            switch $0 {
            case .success((let result, _)) where result.conflicts.isEmpty:
                log(ticket.id, .system, .note, "Brought up to date with \(project.baseBranch)")
                note(ticket) { ($0.failures, $0.head) = (0, result.head) }
                guard result.head != nil else { return foundNothing(ticket) }
                if result.needsReview, flow(ticket).isApproved {
                    log(ticket.id, .system, .note, "It has changes in it now that nobody here has read, so it is reviewed again")
                    note(ticket) { $0.isApproved = false }
                }
                goOnToCheck(ticket)
            case .success((let result, _)):
                log(ticket.id, .system, .note, "Conflicts with \(otherSide(of: ticket)) in \(result.conflicts.joined(separator: ", "))")
                giveBack(ticket)
            case .failure(let error): stumble(ticket, "Could not bring it up to date: \(error.words)", needsUser: error.needsUser)
            }
        }
    }

    private func otherSide(of ticket: Ticket) -> String { flow(ticket).conflictsWithGitHub == true ? "commits from GitHub" : project.baseBranch }

    /// There are files left that conflict, so nothing was committed. Either the worker was told and says it is done, or nobody
    /// has told one yet, because the user took the ticket away in the middle of the update.
    func returnConflicts(_ ticket: Ticket, _ files: [String]) {
        let wasTold = flow(ticket).hasSettled == true, line = "Still has conflicts with \(otherSide(of: ticket))"
        log(ticket.id, .system, .error, "\(line) in \(files.joined(separator: ", "))")
        note(ticket) {
            ($0.step, $0.failures) = (nil, 0)
            ($0.openConflicts, $0.hasSettled) = (files, nil)
            guard wasTold else { return }
            $0.checkFailures += 1
            $0.notes = "There are still conflict markers."
        }
        guard flow(ticket).checkFailures >= Rules.rounds else { return giveBack(ticket) }
        // Not in review, because there is nothing whole to review
        if ticket.status == .review { enterWorking(ticket, by: .system, at: 0) }
        waitForUser(ticket, .failed("\(line) in \(files.joined(separator: ", "))."), line)
    }
}
