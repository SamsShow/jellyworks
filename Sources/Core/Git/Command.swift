import Foundation
import Synchronization

/// One run of a program: an executable and its arguments, never a line for a shell. It reads no input,
/// has no terminal to ask questions on, and ends after a time limit or when its task is cancelled.
nonisolated struct Command: Sendable {
    /// Which part of a long output to keep. The rest is read and thrown away, so the program never gets stuck.
    enum Keep: Sendable {
        case first(Int), last(Int)
    }

    struct Output: Sendable {
        var code: Int32
        var text: String
        var errors: String
        /// More came out than was kept.
        var wasCut: Bool
        var timedOut: Bool
        var succeeded: Bool { code == 0 && !timedOut }
    }

    /// The full path. Nothing is looked up in PATH here.
    var tool: String
    var arguments: [String]
    var folder: String
    var environment: [String: String]
    var seconds: Double = 120
    var keep: Keep = .first(32 << 20)
    /// Puts errors into `text`, in the order they came.
    var joinsErrors = false
    /// Also ends what the program left running behind it.
    var endsLeftovers = false
    /// The path of a `RunFolder`. Whoever belongs to it ends with this program, see `ProcessTree.strays`.
    var ownFolder: String?
    /// Hears the number of the program as soon as it runs.
    var onStart: (@Sendable (pid_t) -> Void)?

    /// Throws only if the program cannot be started or the task is cancelled. A failure is in the output.
    func run() async throws -> Output {
        let cancel = Flag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                DispatchQueue.global(qos: .userInitiated).async {
                    done.resume(with: Result { try work(until: cancel) })
                }
            }
        } onCancel: {
            cancel.raise()
        }
    }

    private final class Flag: Sendable {
        private let value = Mutex(false)
        var isRaised: Bool { value.withLock { $0 } }
        func raise() { value.withLock { $0 = true } }
    }

    // MARK: - The work, on a background thread

    /// Stands still while the Mac sleeps, so closing the lid does not use up a time limit.
    private static var now: Double { ProcessInfo.processInfo.systemUptime }

    private func work(until cancel: Flag) throws -> Output {
        if cancel.isRaised { throw CancellationError() }
        var text = Reader(keep: keep), errors = Reader(keep: .last(64 << 10))
        let pid = try launch(&text, &errors)
        onStart?(pid)
        defer {
            text.close()
            errors.close()
        }

        let end = Self.now + seconds
        var timedOut = false, exited = false
        while !exited {
            var waits = [text, errors].filter(\.isOpen).map { pollfd(fd: $0.end, events: Int16(POLLIN), revents: 0) }
            // Something that outlives the program can hold its output open, so the program itself is asked too.
            if waits.isEmpty { usleep(1000) } else { poll(&waits, nfds_t(waits.count), 50) }
            text.read()
            errors.read()
            exited = hasExited(pid)
            if !exited, cancel.isRaised || Self.now >= end {
                timedOut = !cancel.isRaised
                stop(pid, reading: &text, &errors)
                exited = true
            }
        }
        text.read()
        errors.read()
        // Before the program is reaped its number cannot belong to anybody else.
        if endsLeftovers || timedOut || cancel.isRaised { kill(-pid, SIGKILL) }
        if let ownFolder { ProcessTree.killStrays(of: ownFolder) }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1, errno == EINTR {}
        if cancel.isRaised, !timedOut { throw CancellationError() }
        let signal = status & 0x7f
        return Output(code: signal == 0 ? (status >> 8) & 0xff : 128 + signal, text: text.string, errors: errors.string,
                      wasCut: text.wasCut, timedOut: timedOut)
    }

    private func hasExited(_ pid: pid_t) -> Bool {
        var info = siginfo_t()
        return waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) == 0 && info.si_pid == pid
    }

    /// Asks nicely, waits two seconds, then insists. Keeps reading, or a full pipe would stop it from ending.
    private func stop(_ pid: pid_t, reading text: inout Reader, _ errors: inout Reader) {
        kill(-pid, SIGTERM)
        let last = Self.now + 2
        while !hasExited(pid), Self.now < last {
            text.read()
            errors.read()
            usleep(10_000)
        }
        kill(-pid, SIGKILL)
        while !hasExited(pid) { usleep(1000) }
    }

    private func launch(_ text: inout Reader, _ errors: inout Reader) throws -> pid_t {
        var files: posix_spawn_file_actions_t?, traits: posix_spawnattr_t?
        posix_spawn_file_actions_init(&files)
        posix_spawnattr_init(&traits)
        defer {
            posix_spawn_file_actions_destroy(&files)
            posix_spawnattr_destroy(&traits)
        }
        let textEnd = try text.open()
        let errorsEnd = joinsErrors ? textEnd : try errors.open()
        defer {
            Darwin.close(textEnd)
            if errorsEnd != textEnd { Darwin.close(errorsEnd) }
        }
        posix_spawn_file_actions_addopen(&files, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&files, textEnd, 1)
        posix_spawn_file_actions_adddup2(&files, errorsEnd, 2)
        posix_spawn_file_actions_addchdir_np(&files, folder)

        // A session of its own: no terminal to ask on, and one number to end it all. No other open file of the
        // app is passed on.
        posix_spawnattr_setflags(&traits, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK))
        var all = sigset_t(), none = sigset_t()
        sigfillset(&all)
        sigemptyset(&none)
        posix_spawnattr_setsigdefault(&traits, &all)
        posix_spawnattr_setsigmask(&traits, &none)

        var pid: pid_t = 0
        let result = withCStrings([tool] + arguments) { arguments in
            withCStrings(environment.map { "\($0.key)=\($0.value)" }) { environment in
                posix_spawn(&pid, tool, &files, &traits, arguments, environment)
            }
        }
        guard result == 0 else {
            let name = URL(fileURLWithPath: tool).lastPathComponent
            throw WorkshopError(message: "Could not start \(name) in \(folder): \(String(cString: strerror(result))).")
        }
        return pid
    }

    private func withCStrings<T>(_ strings: [String], _ body: ([UnsafeMutablePointer<CChar>?]) -> T) -> T {
        let copies = strings.map { strdup($0) }
        defer { copies.forEach { free($0) } }
        return body(copies + [nil])
    }

    /// One pipe and what came out of it so far.
    private struct Reader {
        let keep: Keep
        private(set) var end: Int32 = -1
        private(set) var wasCut = false
        private var data = Data()

        init(keep: Keep) { self.keep = keep }

        var isOpen: Bool { end >= 0 }
        var string: String { String(decoding: data, as: UTF8.self) }

        /// Returns the end the program writes to.
        mutating func open() throws -> Int32 {
            var ends: [Int32] = [-1, -1]
            guard pipe(&ends) == 0 else { throw WorkshopError(message: "This Mac has too many files open.") }
            for end in ends { _ = fcntl(end, F_SETFD, FD_CLOEXEC) }
            _ = fcntl(ends[0], F_SETFL, O_NONBLOCK)
            end = ends[0]
            return ends[1]
        }

        /// Takes what is there and never waits.
        mutating func read() {
            guard isOpen else { return }
            var buffer = [UInt8](repeating: 0, count: 64 << 10)
            // A bounded number of rounds, so a program that never stops talking cannot outrun its time limit.
            for _ in 0..<256 {
                let count = Darwin.read(end, &buffer, buffer.count)
                if count > 0 {
                    add(buffer.prefix(count))
                } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                    return close()
                } else {
                    return
                }
            }
        }

        private mutating func add(_ bytes: ArraySlice<UInt8>) {
            switch keep {
            case .first(let limit):
                let room = max(0, limit - data.count)
                data.append(contentsOf: bytes.prefix(room))
                if bytes.count > room { wasCut = true }
            case .last(let limit):
                data.append(contentsOf: bytes)
                // Cut now and then, not for every line.
                if data.count > limit * 2 {
                    data = Data(data.suffix(limit))
                    wasCut = true
                }
            }
        }

        mutating func close() {
            if isOpen { Darwin.close(end) }
            end = -1
        }
    }
}
