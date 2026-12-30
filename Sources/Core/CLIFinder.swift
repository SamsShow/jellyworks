import Foundation

struct InstalledCLI: Equatable, Sendable {
    let path: String
    /// nil when it is there but did not answer in time.
    let version: String?

    /// 2.1.332 comes after 2.1.179, and anything comes after no answer.
    fileprivate nonisolated var numbers: [Int] {
        version?.prefix { $0 != "-" }.split(separator: ".").map { Int($0) ?? 0 } ?? []
    }
}

/// Which agent CLIs this Mac has. It only ever asks them for their version. An answer is kept for a while, unless Claude
/// cannot be used as it was found: then the user is told to install or update it and to try again, and that has to help.
enum CLIFinder {
    private static let cacheTime: TimeInterval = 5 * 60
    private static var cached: (at: Date, search: Task<[AgentCLI: InstalledCLI], Never>)?

    /// A CLI that is missing from the answer is not installed.
    static func find() async -> [AgentCLI: InstalledCLI] {
        if let cached, -cached.at.timeIntervalSinceNow < cacheTime { return await cached.search.value }
        let search = Task {
            async let claude = look(for: AgentCLI.claude.rawValue)
            async let codex = look(for: AgentCLI.codex.rawValue)
            async let cursor = look(for: AgentCLI.cursor.rawValue)
            let found: [AgentCLI: InstalledCLI?] = await [.claude: claude, .codex: codex, .cursor: cursor]
            return found.compactMapValues { $0 }
        }
        cached = (Date(), search)
        let found = await search.value
        if !isWorthKeeping(found), cached?.search == search { cached = nil }
        return found
    }

    static func isWorthKeeping(_ found: [AgentCLI: InstalledCLI]) -> Bool {
        found[.claude]?.version.map(ClaudeCommand.isNewEnough) ?? false
    }

    private nonisolated static func look(for name: String) async -> InstalledCLI? {
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .utility).async { done.resume(returning: newest(name, in: folders)) }
        }
    }

    /// Several copies can be installed at once, for example by Homebrew and by the tool itself. An old one
    /// would turn model names into old models, so the newest wins. Of two equal ones the first folder wins.
    nonisolated static func newest(_ name: String, in folders: [String]) -> InstalledCLI? {
        var seen: Set<String> = []
        let copies = folders.map { "\($0)/\(name)" }.filter {
            FileManager.default.isExecutableFile(atPath: $0) && seen.insert(URL(fileURLWithPath: $0).resolvingSymlinksInPath().path).inserted
        }
        var best: InstalledCLI?
        for path in copies {
            let copy = InstalledCLI(path: path, version: version(of: path))
            if let current = best, !current.numbers.lexicographicallyPrecedes(copy.numbers) { continue }
            best = copy
        }
        return best
    }

    /// An app opened from the Dock has a short PATH, so the usual install folders come first.
    private nonisolated static var folders: [String] {
        let inherited = ProcessInfo.processInfo.environment["PATH"]?.split(separator: ":").map(String.init) ?? []
        return ["\(NSHomeDirectory())/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.claude/local"] + inherited
    }

    nonisolated static func version(of path: String, timeout: TimeInterval = 10) -> String? {
        let process = Process(), output = Pipe(), exited = DispatchSemaphore(value: 0)
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = ["--version"]
        process.environment = ProcessInfo.processInfo.environment.merging(["PATH": folders.joined(separator: ":")]) { $1 }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in exited.signal() }
        guard (try? process.run()) != nil else { return nil }
        guard exited.wait(timeout: .now() + timeout) == .success else {
            process.terminate()
            return nil
        }
        // Something it left behind may still hold the pipe open, so take what is there and do not wait for the end.
        let handle = output.fileHandleForReading.fileDescriptor
        _ = fcntl(handle, F_SETFL, O_NONBLOCK)
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = max(0, Darwin.read(handle, &buffer, buffer.count))
        return String(decoding: buffer.prefix(count), as: UTF8.self).firstMatch(of: /\d+(\.\d+)+[\w.\-]*/).map { String($0.0) }
    }
}
