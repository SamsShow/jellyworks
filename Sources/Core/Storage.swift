import Foundation
import SQLite3

/// The SQLite file. It knows rows of JSON and nothing about what is in them.
/// The connection is only ever touched on its own queue, which is why it may cross threads.
nonisolated final class Storage: @unchecked Sendable {
    struct Failure: Error {
        let code: Int32
        let message: String
        /// The file itself is broken, as opposed to busy, read only or on a full disk.
        var isDamage: Bool { [SQLITE_CORRUPT, SQLITE_NOTADB].contains(code & 0xFF) }
    }

    /// The board, the tickets on it and the latest activity, each row as it is.
    struct Contents: Sendable {
        var board: Data?
        var tickets: [Data]
        var activity: [Data]
    }

    /// Goes to disk in one transaction, or not at all.
    struct Batch: Sendable {
        var board: Data?
        var tickets: [(id: String, isArchived: Bool, data: Data)] = []
        var removedTickets: [String] = []
        var activity: [(id: Int, ticketID: String?, data: Data)] = []
    }

    private let queue = DispatchQueue(label: "jellyworks.storage", qos: .utility)
    private var db: OpaquePointer?
    private var statements: [String: OpaquePointer] = [:]
    /// Batches that are not on disk yet. A failed one stays here and is tried again with the next.
    private var waiting: [Batch] = []
    private var isFailing = false

    init(file: URL) throws {
        do {
            try check(sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil))
            sqlite3_extended_result_codes(db, 1)
            sqlite3_busy_timeout(db, 1000)
            try run("PRAGMA journal_mode = WAL")
            try run("PRAGMA synchronous = NORMAL")
            var problems: [String] = []
            try each("PRAGMA quick_check(1)") { problems.append(String(cString: sqlite3_column_text($0, 0))) }
            guard problems == ["ok"] else { throw Failure(code: SQLITE_CORRUPT, message: problems.joined()) }
            try run("CREATE TABLE IF NOT EXISTS board (id INTEGER PRIMARY KEY CHECK (id = 1), data TEXT NOT NULL)")
            try run("CREATE TABLE IF NOT EXISTS tickets (id TEXT PRIMARY KEY, archived INTEGER NOT NULL, data TEXT NOT NULL)")
            try run("CREATE TABLE IF NOT EXISTS activity (id INTEGER PRIMARY KEY, ticket TEXT, data TEXT NOT NULL)")
            try run("CREATE INDEX IF NOT EXISTS activity_by_ticket ON activity (ticket, id)")
        } catch {
            shut()
            throw error
        }
    }

    deinit { shut() }

    func read(activityLimit: Int) throws -> Contents {
        try queue.sync {
            var board: Data?
            try each("SELECT data FROM board") { board = blob($0) }
            return try Contents(
                board: board,
                tickets: rows("SELECT data FROM tickets WHERE archived = 0"),
                activity: rows("SELECT data FROM (SELECT id, data FROM activity ORDER BY id DESC LIMIT \(activityLimit)) ORDER BY id"))
        }
    }

    func history(of ticketID: String) throws -> Data {
        try queue.sync { try array("SELECT data FROM activity WHERE ticket = ? ORDER BY id", [.text(ticketID)]) }
    }

    /// Tickets that are not on the board any more, the last ones first. `text` is in the key, the title or the summary. The rest of
    /// a record has words of its own in it, such as "status" or "merged".
    func archived(containing text: String, limit: Int, after start: Int = 0) throws -> [Data] {
        let words = ["key", "title", "summary"].map { "ifnull(json_extract(data, '$.\($0)'), '')" }.joined(separator: " || char(10) || ")
        let sql = "SELECT data FROM tickets WHERE archived = 1 AND CASE WHEN json_valid(data) THEN instr(lower(\(words)), ?) > 0 ELSE 0 END ORDER BY rowid DESC LIMIT ? OFFSET ?"
        return try queue.sync { try rows(sql, [.text(text.lowercased()), .int(limit), .int(start)]) }
    }

    /// `failed` is called on the storage queue, once until a write works again.
    func write(_ batch: Batch, failed: @escaping @Sendable (String) -> Void) {
        queue.async { [self] in
            waiting.append(batch)
            do {
                try writeWaiting()
                isFailing = false
            } catch {
                if !isFailing { failed((error as? Failure)?.message ?? "\(error)") }
                isFailing = true
            }
        }
    }

    /// Returns when every write so far is done, with everything in the one main file.
    func finish() {
        queue.sync {
            try? writeWaiting()
            try? run("PRAGMA wal_checkpoint(TRUNCATE)")
        }
    }

    func close() { queue.sync { shut() } }

    // MARK: - On the queue

    private enum Value {
        case int(Int)
        case text(String)
        case json(Data)
        case null
    }

    private func writeWaiting() throws {
        guard !waiting.isEmpty else { return }
        do {
            try run("BEGIN IMMEDIATE")
            try waiting.forEach(apply)
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
        waiting = []
    }

    private func apply(_ batch: Batch) throws {
        if let board = batch.board { try run("INSERT OR REPLACE INTO board VALUES (1, ?)", [.json(board)]) }
        for ticket in batch.tickets {
            try run("INSERT OR REPLACE INTO tickets VALUES (?, ?, ?)", [.text(ticket.id), .int(ticket.isArchived ? 1 : 0), .json(ticket.data)])
        }
        for entry in batch.activity {
            try run("INSERT OR REPLACE INTO activity VALUES (?, ?, ?)", [.int(entry.id), entry.ticketID.map(Value.text) ?? .null, .json(entry.data)])
        }
        for id in batch.removedTickets {
            try run("DELETE FROM tickets WHERE id = ?", [.text(id)])
            try run("DELETE FROM activity WHERE ticket = ?", [.text(id)])
        }
    }

    private func rows(_ sql: String, _ values: [Value] = []) throws -> [Data] {
        var found: [Data] = []
        try each(sql, values) { found.append(blob($0)) }
        return found
    }

    private func run(_ sql: String, _ values: [Value] = []) throws { try each(sql, values) { _ in } }

    /// Joins the rows into one JSON array, because decoding once is much faster than decoding every row.
    private func array(_ sql: String, _ values: [Value] = []) throws -> Data {
        var json = Data("[".utf8)
        try each(sql, values) {
            if json.count > 1 { json.append(UInt8(ascii: ",")) }
            json.append(blob($0))
        }
        json.append(UInt8(ascii: "]"))
        return json
    }

    private func blob(_ row: OpaquePointer) -> Data {
        guard let bytes = sqlite3_column_blob(row, 0) else { return Data() }
        return Data(bytes: bytes, count: Int(sqlite3_column_bytes(row, 0)))
    }

    private func each(_ sql: String, _ values: [Value] = [], _ row: (OpaquePointer) -> Void) throws {
        let statement = try prepared(sql)
        defer {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
        }
        for (index, value) in values.enumerated() { try bind(value, to: Int32(index + 1), of: statement) }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: row(statement)
            case SQLITE_DONE: return
            case let code: throw failure(code)
            }
        }
    }

    private func prepared(_ sql: String) throws -> OpaquePointer {
        if let known = statements[sql] { return known }
        var statement: OpaquePointer?
        try check(sqlite3_prepare_v2(db, sql, -1, &statement, nil))
        guard let statement else { throw failure(SQLITE_ERROR) }
        statements[sql] = statement
        return statement
    }

    private func bind(_ value: Value, to index: Int32, of statement: OpaquePointer) throws {
        // SQLite's own name for "copy this, I may free it", which Swift cannot import.
        let copy = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        let code = switch value {
        case .int(let number): sqlite3_bind_int64(statement, index, Int64(number))
        case .text(let text): sqlite3_bind_text(statement, index, text, -1, copy)
        case .json(let data): data.withUnsafeBytes {
            sqlite3_bind_text(statement, index, $0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), copy)
        }
        case .null: sqlite3_bind_null(statement, index)
        }
        try check(code)
    }

    private func check(_ code: Int32) throws {
        if code != SQLITE_OK { throw failure(code) }
    }

    private func failure(_ code: Int32) -> Failure {
        Failure(code: code, message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "Out of memory")
    }

    private func shut() {
        for statement in statements.values { sqlite3_finalize(statement) }
        statements = [:]
        sqlite3_close(db)
        db = nil
    }
}
