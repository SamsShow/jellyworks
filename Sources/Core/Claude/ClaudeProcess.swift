import Foundation
import Synchronization

/// One running CLI: lines in, lines out. Nothing here blocks the main actor.
///
/// It leads a process group of its own. When it ends, or is ended, everything it started goes with it.
nonisolated final class ClaudeProcess: Sendable {
    struct Exit: Sendable {
        /// The exit code, or minus the signal.
        var status: Int32
        /// The end of what it wrote to standard error.
        var errors: String
    }

    let pid: pid_t
    private let input: Int32, output: Int32, errors: Int32
    /// Written to when the process is gone, to wake the reader even if a leftover still holds the pipes.
    private let wake: (read: Int32, write: Int32)
    private struct State {
        var isEnding = false
        var isInputOpen = true
        var isGone = false
        var family: Set<ProcessTree.Member> = []
    }
    private let state = Mutex(State())
    private let writing = DispatchQueue(label: "jellyworks.claude.input", qos: .userInitiated)
    private let ended = DispatchGroup()
    /// See `ProcessTree.strays`.
    private let ownFolder: String?

    /// `onLine` and `onExit` are called on one thread of their own, in order, `onExit` last and once. `ownFolder` is
    /// the path of the run's `RunFolder`. Whoever belongs to it ends with the run.
    init(_ tool: String, _ arguments: [String], environment: [String: String], folder: String, ownFolder: String? = nil,
         onLine: @escaping @Sendable (Data) -> Void, onExit: @escaping @Sendable (Exit) -> Void) throws {
        var pipes: [[Int32]] = []
        func fail(_ words: String) -> WorkshopError {
            for end in pipes.joined() { close(end) }
            return WorkshopError(message: words)
        }
        for _ in 0..<4 {
            var ends: [Int32] = [0, 0]
            guard pipe(&ends) == 0 else { throw fail("Too many files are open to start an agent.") }
            for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            pipes.append(ends)
        }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        posix_spawn_file_actions_init(&actions)
        posix_spawnattr_init(&attributes)
        defer {
            posix_spawn_file_actions_destroy(&actions)
            posix_spawnattr_destroy(&attributes)
        }
        posix_spawn_file_actions_adddup2(&actions, pipes[0][0], 0)
        posix_spawn_file_actions_adddup2(&actions, pipes[1][1], 1)
        posix_spawn_file_actions_adddup2(&actions, pipes[2][1], 2)
        posix_spawn_file_actions_addchdir_np(&actions, folder)
        // Signals the app ignores or holds back must not be ignored in there
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))

        var words = ([tool] + arguments).map { strdup($0) }, names = environment.map { strdup("\($0.key)=\($0.value)") }
        defer { for text in words + names { free(text) } }
        words.append(nil)
        names.append(nil)
        var child: pid_t = 0
        let result = posix_spawn(&child, tool, &actions, &attributes, words, names)
        guard result == 0 else {
            var isFolder: ObjCBool = false
            let isThere = FileManager.default.fileExists(atPath: folder, isDirectory: &isFolder) && isFolder.boolValue
            throw fail(isThere ? "Claude Code could not be started: \(String(cString: strerror(result)))." : "The ticket's folder is gone.")
        }
        for end in [pipes[0][0], pipes[1][1], pipes[2][1]] { close(end) }
        pid = child
        self.ownFolder = ownFolder
        (input, output, errors, wake) = (pipes[0][1], pipes[1][0], pipes[2][0], (pipes[3][0], pipes[3][1]))
        for end in [input, output, errors] { _ = fcntl(end, F_SETFL, O_NONBLOCK) }
        _ = fcntl(input, F_SETNOSIGPIPE, 1)

        ended.enter()
        Thread { [self] in waitForExit() }.start()
        let reader = Thread { [self] in
            onExit(read(onLine))
            ended.leave()
        }
        reader.stackSize = 4 << 20
        reader.start()
    }

    // MARK: - In

    /// Adds one line. Returns right away: a full pipe holds up only the queue behind this.
    func send(_ line: Data) {
        writing.async { [self] in
            var rest = (line + [0x0A])[...]
            while !rest.isEmpty, state.withLock({ $0.isInputOpen && !$0.isGone }) {
                let count = rest.withUnsafeBytes { write(input, $0.baseAddress, $0.count) }
                if count > 0 {
                    rest = rest.dropFirst(count)
                } else if count < 0, errno == EAGAIN {
                    var full = pollfd(fd: input, events: Int16(POLLOUT), revents: 0)
                    poll(&full, 1, 500)
                } else if errno != EINTR {
                    return
                }
            }
        }
    }

    /// Nothing more will be said. The CLI saves the session and ends by itself. If it does not, it is ended.
    func finish(within seconds: Double = 10) {
        state.withLock { state in
            if !state.isGone { state.family.formUnion(ProcessTree.members(under: pid)) }
        }
        closeInput()
        DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in self?.stop() }
    }

    private func closeInput() {
        writing.async { [self] in
            let isMine = state.withLock { state in
                defer { state.isInputOpen = false }
                return state.isInputOpen
            }
            if isMine { close(input) }
        }
    }

    // MARK: - The end

    /// Asks everything to end, and makes it after a short wait. Safe to call more than once.
    func stop(patience: Double = 2) {
        let isFirst = state.withLock { state in
            guard !state.isGone, !state.isEnding else { return false }
            state.isEnding = true
            // Children lose their parent when it ends, so they are looked up before.
            state.family.formUnion(ProcessTree.members(under: pid))
            _ = kill(-pid, SIGTERM)
            return true
        }
        guard isFirst else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience) { [weak self] in self?.kill9() }
    }

    private func kill9() {
        state.withLock { state in
            guard !state.isGone else { return }
            state.family.formUnion(ProcessTree.members(under: pid))
            _ = kill(-pid, SIGKILL)
        }
    }

    /// true when it and everything it started is gone.
    func waitUntilEnded(within seconds: Double) -> Bool { ended.wait(timeout: .now() + seconds) == .success }

    private func waitForExit() {
        var info = siginfo_t()
        // It stays in the process list as remains until it is reaped, so nobody else can get its number meanwhile.
        while waitid(P_PID, id_t(pid), &info, WEXITED | WNOWAIT) != 0, errno == EINTR {}
        state.withLock { state in
            _ = kill(-pid, SIGKILL)
            ProcessTree.kill(Array(state.family))
            state.isGone = true
        }
        if let ownFolder { ProcessTree.killStrays(of: ownFolder) }
        var byte: UInt8 = 1
        write(wake.write, &byte, 1)
    }

    // MARK: - Out

    private func read(_ onLine: (Data) -> Void) -> Exit {
        var lines = LineSplitter(), tail = Data(), buffer = [UInt8](repeating: 0, count: 1 << 16)
        var isOpen = (output: true, errors: true), isOver = false
        while isOpen.output || isOpen.errors {
            var ends = [
                pollfd(fd: isOpen.output ? output : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: isOpen.errors ? errors : -1, events: Int16(POLLIN), revents: 0),
                pollfd(fd: isOver ? -1 : wake.read, events: Int16(POLLIN), revents: 0),
            ]
            let ready = poll(&ends, 3, isOver ? 100 : -1)
            if ready < 0 {
                if errno == EINTR { continue } else { break }
            }
            // Gone, and what was left in the pipes is read. Whoever still holds them is not part of this.
            if ready == 0 { break }
            if ends[2].revents != 0 { isOver = true }
            if ends[0].revents != 0 {
                let count = Darwin.read(output, &buffer, buffer.count)
                if count > 0 { lines.add(buffer[..<count], onLine) } else if count == 0 || errno != EAGAIN && errno != EINTR { isOpen.output = false }
            }
            if ends[1].revents != 0 {
                let count = Darwin.read(errors, &buffer, buffer.count)
                if count > 0 {
                    tail.append(contentsOf: buffer[..<count])
                    if tail.count > 1 << 16 { tail = Data(tail.suffix(1 << 13)) }
                } else if count == 0 || errno != EAGAIN && errno != EINTR {
                    isOpen.errors = false
                }
            }
        }
        lines.finish(onLine)
        // Both pipes can be closed by a process that goes on, so this waits for the end itself
        while !isOver {
            var end = pollfd(fd: wake.read, events: Int16(POLLIN), revents: 0)
            isOver = poll(&end, 1, -1) > 0
        }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) < 0, errno == EINTR {}
        closeInput()
        for end in [output, errors, wake.read, wake.write] { close(end) }
        let code = status & 0x7F == 0 ? (status >> 8) & 0xFF : -(status & 0x7F)
        return Exit(status: code, errors: String(decoding: tail.suffix(1 << 13), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Puts lines together from pieces of any size.
nonisolated struct LineSplitter {
    /// Far more than any real line. Something that never ends a line must not eat the memory.
    static let longest = 256 << 20
    private var open = Data()
    private var isSkipping = false

    mutating func add(_ bytes: ArraySlice<UInt8>, _ onLine: (Data) -> Void) {
        var rest = bytes
        while let end = rest.firstIndex(of: 0x0A) {
            if !isSkipping {
                open.append(contentsOf: rest[..<end])
                if !open.isEmpty { onLine(open) }
            }
            open = Data()
            isSkipping = false
            rest = rest[(end + 1)...]
        }
        guard !isSkipping else { return }
        open.append(contentsOf: rest)
        if open.count > Self.longest {
            open = Data()
            isSkipping = true
        }
    }

    /// The last line can come without an end.
    mutating func finish(_ onLine: (Data) -> Void) {
        if !open.isEmpty, !isSkipping { onLine(open) }
        open = Data()
    }
}
