import Foundation

/// Collects what changed and writes it about once a second, off the main actor.
final class Saver {
    private static let pause = 1.0

    /// Asked for when a batch is put together, so many changes cost one record.
    var board: (() -> BoardRecord)?
    var flow: ((String) -> FlowState?)?
    /// Hears about writes that did not work. They are tried again with the next batch.
    var onTrouble: ((String) -> Void)?
    /// What went wrong while opening, in words for the user.
    let problem: String?

    /// nil when the database cannot be used. The app then runs without saving.
    private let storage: Storage?
    private let clock: any WallClock

    private var boardChanged = false
    private var tickets: [String: Ticket] = [:]
    private var archived: [String: Ticket] = [:]
    private var removed: Set<String> = []
    private var activity: [Activity] = []
    private var cancelTimer: Cancel?

    private init(storage: Storage?, clock: any WallClock, problem: String?) {
        self.storage = storage
        self.clock = clock
        self.problem = problem
    }

    /// `fresh` and `root` stand in for what an older version did not save yet.
    static func open(_ folder: URL, clock: any WallClock, root: URL, fresh: () -> Seed) -> (Saver, SavedFactory?) {
        let file = folder.appending(path: "jellyworks.db")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                let (storage, saved) = try load(file, root, fresh)
                return (Saver(storage: storage, clock: clock, problem: saved?.problems.first), saved)
            } catch let error as Storage.Failure where error.isDamage {
                // Only when the file itself is broken. What is in it but looks unusual is mended instead.
                let name = try setAside(file, at: clock.now)
                let (storage, saved) = try load(file, root, fresh)
                let note = "The saved board could not be read, so this is a new one. The old file was kept as \(name)."
                return (Saver(storage: storage, clock: clock, problem: note), saved)
            }
        } catch {
            let reason = (error as? Storage.Failure)?.message ?? error.localizedDescription
            return (Saver(storage: nil, clock: clock, problem: notSaved(reason)), nil)
        }
    }

    func touch(_ ticket: Ticket) {
        tickets[ticket.id] = ticket
        schedule()
    }

    func touchBoard() {
        boardChanged = true
        schedule()
    }

    func archive(_ ticket: Ticket) {
        tickets[ticket.id] = nil
        archived[ticket.id] = ticket
        schedule()
    }

    func remove(_ id: String) {
        tickets[id] = nil
        activity.removeAll { $0.ticketID == id }
        removed.insert(id)
        schedule()
    }

    func add(_ entry: Activity) {
        activity.append(entry)
        schedule()
    }

    /// Every entry of one ticket, or nil when there is no database to ask.
    func history(of ticketID: String) -> [Activity]? {
        guard let storage else { return nil }
        send()
        return (try? storage.history(of: ticketID)).flatMap { try? JSONDecoder.records.decode([Activity].self, from: $0) }
    }

    /// Tickets that left the board, closed or merged long ago, the last ones first. The database knows no capitals but A to Z, so
    /// it only looks for the longest plain piece of the text, and `isRight` has the last word. That goes on until enough are found.
    func archived(matching text: String, limit: Int, where isRight: (Ticket) -> Bool) -> [Ticket] {
        guard let storage else { return [] }
        send()
        let pieces: [Substring] = text.split { !($0.isASCII && ($0.isLetter || $0.isNumber || $0 == " ")) }
        let plain = String(pieces.max { $0.count < $1.count } ?? "")
        let usual = TicketRecord(Ticket(id: "", key: "", title: "Untitled"), FlowState())
        var found: [Ticket] = [], seen = 0
        while found.count < limit, let rows = try? storage.archived(containing: plain, limit: 200, after: seen), !rows.isEmpty {
            seen += rows.count
            found += rows.compactMap { Mending.read($0, usual: usual)?.ticket }.filter(isRight)
        }
        return Array(found.prefix(limit))
    }

    func flush() {
        send()
        storage?.finish()
    }

    private func schedule() {
        guard storage != nil else { return forgetPending() }
        guard cancelTimer == nil else { return }
        cancelTimer = clock.after(Self.pause) { [weak self] in self?.send() }
    }

    private func send() {
        cancelTimer?()
        cancelTimer = nil
        guard let storage, boardChanged || !(tickets.isEmpty && archived.isEmpty && removed.isEmpty && activity.isEmpty)
        else { return forgetPending() }

        let json = JSONEncoder.records
        var batch = Storage.Batch(removedTickets: Array(removed))
        do {
            if boardChanged, let board { batch.board = try json.encode(board()) }
            batch.tickets = try tickets.values.map { ($0.id, false, try json.encode(TicketRecord($0, flow?($0.id)))) }
                + archived.values.map { ($0.id, true, try json.encode(TicketRecord($0, flow?($0.id)))) }
            batch.activity = try activity.map { ($0.id, $0.ticketID, try json.encode($0)) }
        } catch {
            // Plain values always encode. A number that does not is a bug worth hearing about.
            assertionFailure("Could not encode a record: \(error)")
        }
        forgetPending()
        storage.write(batch) { [weak self] reason in
            Task { @MainActor in self?.onTrouble?(Self.notSaved(reason)) }
        }
    }

    private func forgetPending() {
        boardChanged = false
        tickets = [:]
        archived = [:]
        removed = []
        activity = []
    }

    private static func notSaved(_ reason: String) -> String { "Changes are not being saved: \(reason)" }

    // MARK: - Opening

    private static func load(_ file: URL, _ root: URL, _ fresh: () -> Seed) throws -> (Storage, SavedFactory?) {
        let storage = try Storage(file: file)
        do {
            return (storage, try SavedFactory(storage.read(activityLimit: Rules.activityLimit), fresh: fresh, root: root))
        } catch {
            storage.close()
            throw error
        }
    }

    /// Renames the database and its side files, for example to "jellyworks damaged 2026-12-29 101530.db".
    private static func setAside(_ file: URL, at date: Date) throws -> String {
        let files = FileManager.default
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyy-MM-dd HHmmss"
        let folder = file.deletingLastPathComponent()
        let base = "jellyworks damaged \(stamp.string(from: date))"
        let name = (1...).lazy.map { $0 == 1 ? "\(base).db" : "\(base) \($0).db" }
            .first { !files.fileExists(atPath: folder.appending(path: $0).path) }!
        for suffix in ["", "-wal", "-shm"] where files.fileExists(atPath: file.path + suffix) {
            try files.moveItem(atPath: file.path + suffix, toPath: folder.appending(path: name).path + suffix)
        }
        return name
    }
}
