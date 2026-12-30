import Foundation

// How the engine asks the workshop for things. The answer can take minutes, and by then the ticket
// may be deleted, dragged away, stopped, or its project closed.

extension Factory {
    enum Errand {
        /// Only if the ticket still waits for it by the time it is its turn.
        case wanted
        /// The same, and it can be told to break off. It does that where no harm is done.
        case stoppable
        /// Tidying up, which also happens for a ticket that is gone.
        case always
    }

    /// `learn` hears every answer, because what happened has happened. `then` decides what comes
    /// next, and is only called while the ticket still waits for it. `after` is always called.
    func ask<T: Sendable>(_ ticket: Ticket, _ errand: Errand = .wanted, _ work: @escaping () async throws -> T,
                          learn: @escaping (T) -> Void = { _ in }, after: @escaping () -> Void = {},
                          then: @escaping (Result<T, any Error>) -> Void) {
        guard !isClosed else { return after() }
        let line = line(ticket), turn = line.turn, previous = line.last, id = line.nextID
        line.nextID += 1
        line.count += 1
        errandsUnderWay += 1
        let isWanted = { [unowned self] in
            !isClosed && (errand == .always || line.turn == turn && self.ticket(ticket.id) === ticket)
        }
        let task = Task { [self] in
            await previous?.value
            var result: Result<T, any Error>?
            if isWanted() {
                do { result = .success(try await work()) } catch { result = .failure(error) }
            }
            line.stoppable[id] = nil
            line.count -= 1
            errandsUnderWay -= 1
            act {
                after()
                guard let result else { return }
                if case .success(let value) = result { learn(value) }
                if isWanted() { then(result) }
            }
            endIfDone(line, of: ticket)
        }
        line.last = task
        if errand == .stoppable { line.stoppable[id] = task }
    }

    /// An agent that was stopped may still write for a moment. Saving or removing its folder has to wait for that.
    func waitForEnd(of handle: any RunHandle, on ticket: Ticket) {
        let line = line(ticket), previous = line.last
        // Counts like everything else in the line, or whoever finishes before it would take it for the end of the line
        line.count += 1
        line.last = Task { [self] in
            await previous?.value
            await handle.ended()
            line.count -= 1
            endIfDone(line, of: ticket)
        }
    }

    private func endIfDone(_ line: Line, of ticket: Ticket) {
        guard line.count == 0 else { return }
        line.last = nil
        if self.ticket(ticket.id) == nil { lines[ticket.id] = nil }
    }

    func line(_ ticket: Ticket) -> Line {
        if let known = lines[ticket.id] { return known }
        let line = Line()
        lines[ticket.id] = line
        return line
    }

    // MARK: - The size of a change

    /// Agents touch files many times a second. The numbers follow every couple of seconds.
    func measureSoon(_ ticket: Ticket) {
        let id = ticket.id
        guard measuring[id] == nil else { return }
        measuring[id] = scheduler.after(Rules.measure) { [unowned self] in
            measuring[id] = nil
            guard self.ticket(id) === ticket, let place = ticket.place else { return }
            // Something slow is still going on in there, and may well be the last measurement
            guard line(ticket).count == 0 else { return measureSoon(ticket) }
            ask(ticket, .stoppable) { [workshop] in
                try await workshop.size(of: place)
            } then: { [unowned self] in
                if let size = try? $0.get() { setSize(size, of: ticket) }
            }
        }
    }

    func setSize(_ size: DiffSize, of ticket: Ticket) {
        if ticket.additions != size.additions || ticket.deletions != size.deletions {
            change(ticket) { ($0.additions, $0.deletions) = (size.additions, size.deletions) }
        }
        note(ticket) { $0.files = size.files }
    }

    // MARK: - Tidying up

    /// Where the ticket's folder has to be when nobody has said so yet: it was being made and set up, and that was broken off.
    func likelyPlace(of ticket: Ticket) -> Workplace? {
        guard ticket.place == nil, let branch = flow(ticket).branch else { return nil }
        let folder = project.root.appending(path: ".jellyworks/worktrees/\(ticket.folderName(flow(ticket).generation))", directoryHint: .isDirectory)
        return Workplace(folder: folder, branch: branch, baseCommit: "")
    }

    /// Removes the worktree of a ticket that no longer needs it. The workshop refuses if work would be lost, and then it stays.
    func tidy(_ ticket: Ticket, orElse likely: Workplace? = nil, quietly: Bool = false) {
        let known = ticket.place
        ask(ticket, .always) { [workshop, project] () -> Workplace? in
            // Looked up now, because an errand before this one may have made it
            guard let place = known ?? ticket.place ?? likely else { return nil }
            try await workshop.discard(project, place)
            return place
        } learn: { [unowned self] removed in
            guard let removed, ticket.place == removed else { return }
            ticket.place = nil
            if self.ticket(ticket.id) === ticket { saver.touch(ticket) }
        } then: { [unowned self] in
            guard case .failure(let error) = $0, !quietly, let place = known ?? ticket.place ?? likely else { return }
            log(self.ticket(ticket.id) == nil ? nil : ticket.id, .system, .note,
                "Kept the folder of \(ticket.key), \(place.folder.path): \(error.words)")
        }
    }
}
