import Foundation

/// A private folder for one run: notes for the CLI, and a temporary folder for the agent inside it. The agent
/// can write only in the inner one. The path is short, because sockets that tests make have little room.
nonisolated struct RunFolder: Sendable {
    let path: String
    var temporary: String { "\(path)/t" }
    /// Where the CLI lets the agent's commands write. It makes this folder itself.
    var commands: String { "\(temporary)/claude-\(getuid())" }
    var empty: String { "\(path)/empty" }
    private static let prefix = "/private/tmp/jw-\(getuid())-"

    init() throws {
        var pattern = Array("\(Self.prefix)XXXXXX".utf8CString)
        guard mkdtemp(&pattern) != nil else { throw WorkshopError(message: "There is no room for temporary files.") }
        path = pattern.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
        for folder in [temporary, empty] { try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: false) }
        // Says whose it is, so that the next start of the app can tell what a crash left behind.
        try write("\(getpid()) \(ProcessTree.started(getpid()) ?? 0)", to: "app")
    }

    /// Only the user can read it.
    @discardableResult func write(_ text: String, to name: String) throws -> String {
        let file = "\(path)/\(name)"
        guard FileManager.default.createFile(atPath: file, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw WorkshopError(message: "There is no room for temporary files.")
        }
        return file
    }

    /// Remembers the run's process, for the case that the app does not get to end it.
    func note(_ pid: pid_t) { _ = try? write("\(pid) \(ProcessTree.started(pid) ?? 0)", to: "run") }

    func remove() { try? FileManager.default.removeItem(atPath: path) }

    /// Ends what a crashed app left running and removes its folders. Folders of an app that still runs stay.
    static func sweep() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: "/private/tmp")) ?? []
        for path in names.map({ "/private/tmp/\($0)" }) where path.hasPrefix(prefix) {
            var info = stat()
            guard lstat(path, &info) == 0, info.st_uid == getuid(), info.st_mode & S_IFMT == S_IFDIR else { continue }
            func process(_ name: String) -> ProcessTree.Member? {
                let parts = (try? String(contentsOfFile: "\(path)/\(name)", encoding: .utf8))?.split(separator: " ") ?? []
                guard parts.count == 2, let pid = pid_t(parts[0]), let started = UInt64(parts[1]) else { return nil }
                return .init(pid: pid, started: started)
            }
            guard let app = process("app"), !app.isRunning else { continue }
            if let run = process("run"), run.isRunning { ProcessTree.kill(ProcessTree.members(under: run.pid) + [run]) }
            ProcessTree.killStrays(of: path)
            try? FileManager.default.removeItem(atPath: path)
        }
    }

    private static let firstSweep = Task.detached(priority: .utility) { sweep() }
    /// Once for the whole app. What a crash left running could still write to a ticket's folder, so nothing begins there before.
    static func sweepOnce() async { await firstSweep.value }
}

/// Finds everything a process has started, also what moved to a process group of its own.
nonisolated enum ProcessTree {
    /// Numbers are used again, so a process is known by its number and the moment it began.
    struct Member: Hashable, Sendable {
        var pid: pid_t
        var started: UInt64
        var isRunning: Bool { ProcessTree.started(pid) == started }
    }

    /// nil when there is no such process, or only its remains.
    static func started(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    static func members(under pid: pid_t) -> [Member] {
        var found: [Member] = [], open = [pid], seen: Set<pid_t> = [pid]
        while let parent = open.popLast() {
            var children = [pid_t](repeating: 0, count: 512)
            let count = proc_listchildpids(parent, &children, Int32(children.count * MemoryLayout<pid_t>.size))
            for child in children.prefix(max(0, Int(count))) where child > 1 && seen.insert(child).inserted {
                open.append(child)
                if let started = started(child) { found.append(Member(pid: child, started: started)) }
            }
        }
        return found
    }

    static func kill(_ members: [Member], with signal: Int32 = SIGKILL) {
        for member in members where member.isRunning { _ = Darwin.kill(member.pid, signal) }
    }

    // MARK: - Strays

    /// A process that forks twice and starts a session of its own has no parent and no group that lead to it. Its sandbox
    /// stays with it whatever it does, though. A run's sandbox lets it write in the inner folder and never in the one around it.
    /// Other programs of the user have no sandbox, or one that treats both alike: some may write everywhere in /tmp.
    ///
    /// `path` is that of a `RunFolder`.
    static func strays(of path: String) -> [Member] {
        // macOS can only be asked about a folder that is there. Whoever took it away, or put something else in its place, is just
        // who is looked for, and its rules know the folder by its name.
        if fileType(path) == .typeDirectory, fileType("\(path)/t") != .typeDirectory {
            try? FileManager.default.removeItem(atPath: "\(path)/t")
            try? FileManager.default.createDirectory(atPath: "\(path)/t", withIntermediateDirectories: false)
        }
        let inner = ["\(path)/t/claude-\(getuid())", "\(path)/t"].filter(FileManager.default.fileExists)
        guard let mayWrite, !inner.isEmpty else { return [] }
        var pids = [pid_t](repeating: 0, count: 16_384)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        return pids.prefix(max(0, Int(count))).compactMap { pid in
            guard pid > 1, pid != getpid(), let started = started(pid), inner.contains(where: { mayWrite(pid, $0) }), !mayWrite(pid, path) else { return nil }
            return Member(pid: pid, started: started)
        }
    }

    /// Looks again until nobody is left, because one can start another in between.
    static func killStrays(of path: String) {
        for _ in 0..<20 {
            let found = strays(of: path)
            if found.isEmpty { return }
            kill(found)
            usleep(5000)
        }
    }

    /// true for a process in a sandbox that lets it write to this file or folder, which has to exist. nil when macOS does not
    /// offer the question any more. Then only what leads back to its parent is found.
    private static let mayWrite: (@Sendable (pid_t, String) -> Bool)? = {
        // int sandbox_check(pid_t, const char *operation, int type, ...) is not in a header. On this kind of processor
        // the "..." begins on the stack, so five numbers fill up the registers before it.
        typealias Check = @convention(c) (pid_t, UnsafePointer<CChar>?, Int32, Int, Int, Int, Int, Int, UnsafePointer<CChar>?) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sandbox_check") else { return nil }
        let check = unsafeBitCast(symbol, to: Check.self), isPath: Int32 = 1, withoutReport: Int32 = 0x4000_0000
        return { pid, path in
            check(pid, nil, 0, 0, 0, 0, 0, 0, nil) == 1 && check(pid, "file-write-data", isPath | withoutReport, 0, 0, 0, 0, 0, path) == 0
        }
    }()
}
