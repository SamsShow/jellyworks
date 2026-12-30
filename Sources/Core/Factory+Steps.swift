import Foundation

// What the app does itself between two agents: commit, check, publish. Each step is written down before
// it begins and is safe to do twice, so a quit in the middle only means that it is done again.

extension Factory {
    /// Does the ticket's open step, unless it is being done already.
    func takeStep(_ ticket: Ticket) {
        guard !isClosed, let step = flow(ticket).step, !line(ticket).isStepping else { return }
        guard let place = ticket.place else { return waitForUser(ticket, .failed("Its folder is gone."), "Its folder is gone") }
        line(ticket).isStepping = true
        switch step {
        case .update: update(ticket, place)
        case .commit: commit(ticket, place)
        case .check: check(ticket, place)
        case .compare: compare(ticket, place)
        case .publish: publish(ticket, place)
        }
    }

    func show(_ ticket: Ticket, _ stage: Stage, _ line: String, _ progress: Double) {
        change(ticket) {
            $0.stage = stage
            $0.statusLine = line
            $0.progress = progress
        }
        runs[ticket.id]?.agent.activity = line
    }

    private func commit(_ ticket: Ticket, _ place: Workplace) {
        show(ticket, ticket.status == .working ? .testing : .checks, Rules.savingLine, ticket.status == .working ? 0.92 : 0)
        let message = flow(ticket).head == nil ? ticket.title : "\(ticket.title): more changes", settled = flow(ticket).hasSettled == true
        ask(ticket) { [workshop] in
            let head = try await workshop.commit(place, message: message, settled: settled)
            // The numbers are only for show, so no trouble about them
            return (head: head, size: head == nil ? DiffSize() : try? await workshop.size(of: place))
        } learn: { [unowned self] saved in
            note(ticket) {
                $0.head = saved.head
                $0.forgetConflicts()
            }
            if let size = saved.size { setSize(size, of: ticket) }
        } then: { [unowned self] in
            line(ticket).isStepping = false
            switch $0 {
            case .success((nil, _)): foundNothing(ticket)
            case .success:
                note(ticket) { $0.failures = 0 }
                goOnToCheck(ticket)
            case .failure(let error as UnresolvedConflicts): returnConflicts(ticket, error.files)
            case .failure(let error): stumble(ticket, "Could not save the work: \(error.words)", needsUser: error.needsUser)
            }
        }
    }

    /// There is nothing in the branch that the base does not have.
    func foundNothing(_ ticket: Ticket) {
        note(ticket) { $0.step = nil }
        let words = flow(ticket).isApproved ? "Everything in it is in \(project.baseBranch) already." : ticket.summary ?? ""
        waitForUser(ticket, .noChange(words), Rules.nothingLine)
        log(ticket.id, .system, .note, Rules.nothingLine)
    }

    /// The work is saved.
    func goOnToCheck(_ ticket: Ticket) {
        note(ticket) { $0.step = checkCommand == nil ? nil : .check }
        if checkCommand == nil { passOn(ticket) } else { takeStep(ticket) }
    }

    private var checkCommand: String? {
        let command = project.checkCommand?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return command.isEmpty ? nil : command
    }

    /// The user said to go on without the check, and the command is still the same.
    func isCheckSkipped(_ ticket: Ticket) -> Bool { checkCommand != nil && flow(ticket).skippedCheck == checkCommand }

    private func check(_ ticket: Ticket, _ place: Workplace) {
        guard let command = checkCommand, !isCheckSkipped(ticket) else {
            line(ticket).isStepping = false
            note(ticket) { ($0.step, $0.failedCheck) = (nil, nil) }
            return passOn(ticket)
        }
        show(ticket, ticket.status == .working ? .testing : .checks, "Running \(command)", ticket.status == .working ? 0.96 : 0)
        ask(ticket, .stoppable) { [workshop, project] in
            try await workshop.check(project, place)
        } then: { [unowned self] in
            line(ticket).isStepping = false
            if case .success(let result) = $0, let aside = result.setAside { tell(ticket, aside, command) }
            switch $0 {
            case .success(let result) where result.passed:
                log(ticket.id, .system, .command, "\(command) passed")
                note(ticket) {
                    ($0.step, $0.failedCheck) = (nil, nil)
                    ($0.failures, $0.checkFailures) = (0, 0)
                }
                passOn(ticket)
            case .success(let result):
                log(ticket.id, .system, .error, "\(command) failed")
                if flow(ticket).soundBase == Self.soundness(place, command) { return failCheck(ticket, command, result.tail) }
                note(ticket) { ($0.step, $0.failedCheck, $0.failures) = (.compare, result.tail, 0) }
                takeStep(ticket)
            case .failure(let error): stumble(ticket, "Could not run \(command): \(error.words)", needsUser: error.needsUser)
            }
        }
    }

    private static func soundness(_ place: Workplace, _ command: String) -> String { "\(place.baseCommit) \(command)" }

    private func tell(_ ticket: Ticket, _ aside: SetAside, _ command: String) {
        let names = aside.files.prefix(5).joined(separator: ", ") + (aside.files.count > 5 ? " and \(aside.files.count - 5) more" : "")
        if !aside.files.isEmpty {
            log(ticket.id, .system, .note, "While \(command) ran, something changed \(names). That is not part of the ticket, so it was taken out of the folder. "
                + "If it was yours, git has a copy for some weeks: git show \(aside.ref). If the check makes it every time, add it to .gitignore.")
        }
        if !aside.stuck.isEmpty {
            log(ticket.id, .system, .note, "\(command) left something in the folder that git cannot take: \(aside.stuck.prefix(5).joined(separator: ", ")). It stays there and does not become part of the ticket.")
        }
    }

    /// The check failed. A new copy of a project often misses something that is only on this Mac, and then it fails for
    /// everybody. That costs no agent a run. Only asked once for each base commit.
    private func compare(_ ticket: Ticket, _ place: Workplace) {
        guard let command = checkCommand, !isCheckSkipped(ticket) else { return check(ticket, place) }
        show(ticket, ticket.status == .working ? .testing : .checks, "\(command) failed. Trying it without the change", ticket.status == .working ? 0.97 : 0)
        ask(ticket, .stoppable) { [workshop, project] in
            try await workshop.checkWithoutChange(project, place)
        } then: { [unowned self] in
            line(ticket).isStepping = false
            if case .success(let result) = $0, let aside = result?.setAside { tell(ticket, aside, command) }
            switch $0 {
            case .success(nil):
                // The change is about packages, so nobody can tell. Whoever changed them looks first.
                failCheck(ticket, command, flow(ticket).failedCheck ?? "")
            case .success(let result?) where result.passed:
                note(ticket) { $0.soundBase = Self.soundness(place, command) }
                failCheck(ticket, command, flow(ticket).failedCheck ?? "")
            case .success(let result?):
                log(ticket.id, .system, .error, "\(command) also fails without this change")
                // Try again means the check itself, because the user may have put something right
                note(ticket) { $0.step = .check }
                waitForUser(ticket, .checkIsBroken(result.tail), "\(command) also fails without this change")
            case .failure(let error): stumble(ticket, "Could not run \(command): \(error.words)", needsUser: error.needsUser)
            }
        }
    }

    /// The check failed before the change too, and the ticket is about just that.
    func letAgentFixCheck(_ id: String) {
        guard let ticket = ticket(id), !isClosed, let place = ticket.place, let command = checkCommand, case .checkIsBroken? = need(of: ticket) else { return }
        act {
            log(id, .user, .note, "Asked the agent to put \(command) right")
            note(ticket) {
                $0.startCounting()
                $0.soundBase = Self.soundness(place, command)
            }
            failCheck(ticket, command, flow(ticket).failedCheck ?? "")
        }
    }

    /// Back to the worker with the output. If it is still at the card it goes on right away.
    private func failCheck(_ ticket: Ticket, _ command: String, _ tail: String) {
        let what = flow(ticket).isApproved ? "after the newest \(project.baseBranch) was merged into your branch" : "on your change"
        note(ticket) {
            ($0.step, $0.failedCheck) = (nil, nil)
            $0.failures = 0
            $0.checkFailures += 1
            $0.notes = "The project's check, \(command), failed \(what). The end of its output:\n\(tail)"
        }
        if flow(ticket).checkFailures >= Rules.rounds {
            waitForUser(ticket, .checkFails(tail), "\(command) keeps failing")
        } else {
            giveBack(ticket)
        }
    }

    /// The worker has something to put right, see the flow's notes. If it is still at the card it goes on right away.
    func giveBack(_ ticket: Ticket) {
        if let run = runs[ticket.id] { return launch(run) }
        enterWorking(ticket, by: .system, at: 0)
        queue(ticket, by: .system)
    }

    /// The change is saved and checked, so it is a reviewer's turn, unless one has approved it already.
    func passOn(_ ticket: Ticket) {
        guard let run = runs[ticket.id] else { return flow(ticket).isApproved ? deliver(ticket) : awaitReview(ticket) }
        runs[ticket.id] = nil
        enterReview(ticket, by: .agent(run.agent.id), at: board[.review].count)
        linger(run.agent, "Handing it over")
    }

    /// Approved. With GitHub the next dispatch opens the pull request, or updates it.
    func deliver(_ ticket: Ticket) {
        note(ticket) {
            $0.startCounting()
            $0.isApproved = true
            // Whatever reviewers wanted before is settled with this
            $0.notes = nil
            $0.step = project.gitHub == nil ? nil : .publish
        }
        change(ticket) {
            $0.settle(.openingPR, "Approved")
            $0.context = nil
        }
        if project.gitHub == nil { becomeReady(ticket) }
    }

    /// Pushes the branch and opens the pull request, or brings the one that is there up to date.
    private func publish(_ ticket: Ticket, _ place: Workplace) {
        let isNew = ticket.pullRequest?.state != .open
        show(ticket, .openingPR, isNew ? "Opening the pull request" : "Updating the pull request", 0.9)
        let title = ticket.title, body = ticket.summary ?? ticket.details, allowed = flow(ticket).allowedMark, reviewed = flow(ticket).head
        let knowsOpenBase = settings.knownOpenBase == project.baseBranch
        ask(ticket) { [workshop, project] in
            try await workshop.publish(project, place, title: title, body: body, reviewed: reviewed, allowing: allowed, knowsOpenBase: knowsOpenBase)
        } learn: { [unowned self] request in
            change(ticket) { $0.pullRequest = request }
            let what = "\(isNew ? "Opened" : "Updated") pull request #\(request.number)"
            if self.ticket(ticket.id) === ticket {
                log(ticket.id, .system, .note, what)
            } else {
                log(nil, .system, .note, "\(what) for \(ticket.key), which is deleted")
            }
        } then: { [unowned self] in
            line(ticket).isStepping = false
            switch $0 {
            case .success: becomeReady(ticket)
            case .failure(let error as StartsOnServer):
                log(ticket.id, .system, .note, "Not pushed yet, because it changes what GitHub runs by itself: \(error.files.joined(separator: ", "))")
                note(ticket) { ($0.step, $0.askedMark, $0.asksAboutBase) = (nil, error.mark, nil) }
                waitForUser(ticket, .startsOnServer(error.files), "Changes what GitHub runs by itself")
            case .failure(let error as OpenBase):
                log(ticket.id, .system, .note, "Not pushed yet. GitHub does not protect \(error.base), and these run on every push with the scripts of the pushed branch: \(error.workflows.joined(separator: ", ")). "
                    + "It is best to protect \(error.base) on GitHub: Settings, Branches, and there require a pull request.")
                note(ticket) { ($0.step, $0.askedMark, $0.asksAboutBase) = (nil, nil, true) }
                waitForUser(ticket, .startsOnServer(error.workflows), "\(error.base) is not protected on GitHub")
            case .failure(is MissingCommits):
                log(ticket.id, .system, .note, "Somebody pushed to its branch on GitHub, so those commits are fetched first")
                note(ticket) { ($0.step, $0.failures) = (.update, 0) }
                takeStep(ticket)
            case .failure(let error): stumble(ticket, "Could not open the pull request: \(error.words)", needsUser: error.needsUser)
            }
        }
    }
}
