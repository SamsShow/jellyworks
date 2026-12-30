import Foundation
import Synchronization

/// Does an agent's work with the Claude CLI on this Mac, one process for every run.
final class ClaudeRunner: AgentRunner {
    /// What a run needs from the outside. Tests put a script in the place of the CLI.
    struct Setup {
        var find: () async -> InstalledCLI? = { await CLIFinder.find()[.claude] }
        var environment = ProcessInfo.processInfo.environment
        var home = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        /// Downloads of package managers, shared by all agents and nobody else.
        var packages = URL(fileURLWithPath: NSHomeDirectory()).appending(path: "Library/Caches/Jellyworks/packages").path
        /// A Mac that is busy or just woke up can take a while.
        var patienceAtStart = 120.0
        /// How long a finished CLI gets to save the session.
        var patienceAtEnd = 10.0
        /// How long to wait for the turn of a message that came in at the last moment.
        var patienceForWords = 45.0
        /// End what a crash of the app left running.
        var sweeps = true
    }
    let setup: Setup
    fileprivate var live: [ClaudeRun] = []

    init(_ setup: Setup = Setup()) {
        self.setup = setup
        // A crash can leave an agent running, and nobody would hear what it says
        if setup.sweeps { Task { await RunFolder.sweepOnce() } }
    }

    func start(_ job: RunJob, emit: @escaping (RunEvent) -> Void) -> any RunHandle {
        let run = ClaudeRun(job, self, emit)
        live.append(run)
        run.begin()
        return run
    }

    /// Stops every run and waits until the processes are gone. For quitting.
    func endAll(within seconds: Double = 4) async {
        for run in live { run.stop() }
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while !live.isEmpty, ProcessInfo.processInfo.systemUptime < end { try? await Task.sleep(for: .milliseconds(30)) }
    }

    fileprivate func forget(_ run: ClaudeRun) { live.removeAll { $0 === run } }

    /// Two agents never share a worktree, also not for the moment a stopped one takes to end.
    fileprivate func waitForOthers(before run: ClaudeRun) async {
        while live.prefix(while: { $0 !== run }).contains(where: { $0.folder == run.folder }) { try? await Task.sleep(for: .milliseconds(30)) }
    }

    /// Whatever happens it returns, because quitting waits for it too.
    fileprivate func waitForEnd(of run: ClaudeRun, within seconds: Double = 10) async {
        let end = ProcessInfo.processInfo.systemUptime + seconds
        while live.contains(where: { $0 === run }), ProcessInfo.processInfo.systemUptime < end { try? await Task.sleep(for: .milliseconds(30)) }
    }

    static let missing = "Claude Code is not installed on this Mac. Install it from claude.com/claude-code, then try again."
    static let signedOut = "Nobody is signed in to Claude Code on this Mac. Open Terminal, run claude, sign in, then try again."
    static let isOpen = "Claude's sandbox is not on, so the agent was not started."
    static func tooOld(_ version: String) -> String {
        "Claude Code \(version) is too old for agents. Update it to \(ClaudeCommand.oldest) or newer, then try again."
    }
}

final class ClaudeRun: RunHandle {
    private enum Phase {
        /// The CLI is starting, or the app looks at its fence. The agent has heard nothing yet.
        case starting
        case working
        /// The turn is being broken off, to compact.
        case breakingOff
        case compacting
        /// The result is known. The CLI saves the session and ends.
        case closing(RunEvent)
        case over
    }
    /// One question for the user. The CLI can ask several things at once, the user gets them one by one.
    private struct Ask {
        var request: ToolRequest
        var question: Question
        /// The whole question as the agent wrote it, for AskUserQuestion. nil asks for permission.
        var original: String?
        /// What an option looks like to the user, and what the agent called it.
        var labels: [String: String] = [:]
    }

    let folder: String
    private var job: RunJob
    /// The runner holds on to the run as well, until its process is gone.
    private let runner: ClaudeRunner
    private let emit: (RunEvent) -> Void
    private var phase = Phase.starting
    private var isStopped = false
    private var process: ClaudeProcess?
    private var files: RunFolder?
    private var policy: PermissionPolicy?
    /// What the user chose since the run began.
    private var approves: Bool?
    private var sessionID: String?

    private var isReady = false, isFenceClosed = false, hasSpoken = false
    private var asks: [Ask] = []
    private var answers: [String: [String: String]] = [:]
    private var heldStage: RunEvent?
    private var lastStage: RunEvent?
    /// Messages from the user the agent has not read yet, by their id.
    private var unread: [String: String] = [:]
    private var early: [String] = []
    private var used = 0, window = 0
    private var compactedTo = 0
    private var wantsCompact = false
    private var hasSeenCompacting = false, hasSaidCompacting = false
    private var isBusy = false
    private var wait = 0
    private var nextRequest = 0

    private var change: String?
    private let code = (0..<4).map { _ in String(UInt16.random(in: 0x1000...0xFFFF), radix: 16) }.joined()
    private var hasReadChange = false
    private var hasAskedAgain = false

    fileprivate init(_ job: RunJob, _ runner: ClaudeRunner, _ emit: @escaping (RunEvent) -> Void) {
        self.job = job
        self.runner = runner
        self.emit = emit
        folder = job.place.folder.standardizedFileURL.path
        sessionID = job.kind == .build ? job.ticket.sessionID : nil
    }

    private var isReview: Bool { job.kind == .review }

    // MARK: - Starting

    fileprivate func begin() {
        Task {
            await runner.waitForOthers(before: self)
            guard !isStopped else { return leave() }
            tell(.stage(isReview ? .reviewing : .planning, line: "Starting Claude", progress: 0.04))
            guard !isReview || job.diff?.contains(where: { !$0.isWhitespace }) == true else { return end(.failed("There is no change to review.")) }
            let cli = await runner.setup.find()
            guard !isStopped else { return leave() }
            guard let cli else { return end(.blocked(ClaudeRunner.missing)) }
            guard let version = cli.version else { return end(.failed("Claude Code is installed but does not answer. Try claude --version in Terminal.")) }
            guard ClaudeCommand.isNewEnough(version) else { return end(.blocked(ClaudeRunner.tooOld(version))) }
            if runner.setup.sweeps { await RunFolder.sweepOnce() }
            guard !isStopped else { return leave() }
            await launch(cli.path)
        }
    }

    private func launch(_ cli: String) async {
        let setup = runner.setup, isReview = isReview, root = job.project.root.path, folder = folder, project = job.project, handout = isReview ? ClaudePrompts.handout(job) : nil
        do {
            let ready = try await Task.detached { try Preparation(root: root, worktree: folder, isReview: isReview, handout: handout, home: setup.home, packages: setup.packages, allowsLocalServers: project.allowsLocalServers != false, approvesCommands: project.approvesCommands == true) }.value
            files = ready.files
            guard !isStopped else { return leave() }
            change = ready.fence.handout
            policy = PermissionPolicy(fence: ready.fence, places: ready.places)
            policy?.isSandboxProven = false
            if let approves { policy?.approvesCommands = approves }
            if let obstacle = ready.obstacle, !hasSpoken {
                tell(.log(.note, "This repository's own Claude settings are left out, because \(obstacle), and that could run things outside the sandbox. Its instructions are loaded."))
            }
            if !ready.fence.pluginsOff.isEmpty, !hasSpoken {
                tell(.log(.note, "Switched off for this agent, because they bring a language server that would run outside the sandbox: \(Visible.line(ready.fence.pluginsOff.joined(separator: ", ")))"))
            }
            let arguments = ClaudeCommand.arguments(job.kind, brain: job.brain, settings: ready.fence.settings, notes: ready.notes,
                                                    userSettingsOnly: ready.obstacle != nil, sessionID: sessionID)
            let reader = Reader(ClaudeStream(worktree: ready.fence.worktree, isReview: isReview))
            let process = try ClaudeProcess(cli, arguments, environment: ready.fence.environment(from: setup.environment, cli: cli), folder: ready.fence.worktree,
                                            ownFolder: ready.files.path) { [weak self] line in
                let news = reader.read(line)
                guard !news.isEmpty else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { for item in news { self?.receive(item) } } }
            } onExit: { exit in
                // Holds on to the run until its process is gone
                DispatchQueue.main.async { MainActor.assumeIsolated { self.exited(exit) } }
            }
            self.process = process
            ready.files.note(process.pid)
        } catch {
            guard !isStopped else { return leave() }
            return end((error as? WorkshopError)?.needsUser == true ? .blocked(error.localizedDescription) : .failed(error.localizedDescription))
        }
        control("initialize", ["subtype": "initialize"])
        control("sandbox", ["subtype": "get_sandbox_dialog", "lists": true])
        control("context", ["subtype": "get_context_usage"])
        after(setup.patienceAtStart) { [weak self] in
            guard let self, case .starting = phase else { return }
            conclude(.failed("Claude did not start in time."))
        }
    }

    /// The first words, once the fence is known to be closed.
    private func speak() {
        guard case .starting = phase, isReady, isFenceClosed else { return }
        phase = .working
        // A conversation that is nearly full is made smaller before more is said
        if sessionID != nil, !hasSpoken, let context = job.ticket.context, wantsCompact || job.brain.compactAt.map({ context.fraction >= $0 }) ?? false {
            used = context.used
            return beginCompacting()
        }
        sayFirstWords()
    }

    private func sayFirstWords() {
        hasSpoken = true
        wantsCompact = false
        say(isReview ? ClaudePrompts.review(job, change: change ?? "", code: code) : ClaudePrompts.build(job, isNew: sessionID == nil))
        tell(.stage(isReview ? .reviewing : .planning, line: isReview ? "Reading the change" : "Reading the ticket", progress: 0.08))
        let words = early
        early = []
        for text in words { tell(text) }
    }

    // MARK: - What the CLI says

    private func receive(_ news: ClaudeNews) {
        guard !isStopped else { return }
        if case .closing = phase { return }
        switch news {
        case .ready(let sandbox):
            guard sandbox == true else { return conclude(.blocked(ClaudeRunner.isOpen)) }
            isReady = true
            speak()
        case .sandbox(let report):
            // A newer CLI may not know the question any more. It still says above whether the sandbox is on.
            if let words = report?.problem(expecting: policy?.fence.packages ?? "") { return conclude(.blocked(words)) }
            isFenceClosed = true
            policy?.isSandboxProven = report?.isComplete == true
            if policy?.isSandboxProven != true, policy?.approvesCommands == true {
                tell(.log(.note, "Claude Code does not say which commands run outside its sandbox, so commands still ask."))
            }
            speak()
        case .event(let event): pass(event)
        case .asks(let request): consider(request)
        case .withdrawn(let id): withdraw(id)
        case .heard(let id): if let words = unread.removeValue(forKey: id) { tell(.heard(words)) }
        case .busy: isBusy = true
        case .betweenSteps: compactIfFull()
        case .read(let path):
            if let change, realPath(path) == realPath(change) { hasReadChange = true }
        case .compacting:
            hasSeenCompacting = true
            sayCompacting()
        case .compacted(let before, let after):
            (used, compactedTo) = (after, after)
            sayCompacting()
            hasSaidCompacting = false
            tell(.compacted(before: before, after: after))
        case .turnEnded(let end): turnEnded(end)
        case .refused(let request, let words):
            if request.hasPrefix("initialize") { return conclude(.failed("Claude could not start: \(Visible.line(words))")) }
            if request.hasPrefix("model") { tell(.log(.error, "Could not switch the model: \(Visible.line(words))")) }
        }
    }

    private func pass(_ event: RunEvent) {
        switch event {
        case .session(let id):
            if !isReview {
                sessionID = id
                // Kept on the ticket, so the work can go on in the same conversation
                tell(event)
            }
        case .context(let used, let window):
            (self.used, self.window) = (used, window)
            tell(event)
        case .stage:
            lastStage = event
            // A new status would take the open question off the card
            if asks.isEmpty { tell(event) } else { heldStage = event }
        case .log(.command, let text):
            if let change, text.contains(change), !text.hasSuffix("(failed)") { hasReadChange = true }
            tell(event)
        default: tell(event)
        }
    }

    private func turnEnded(_ end: TurnEnd) {
        let wasBusy = isBusy
        isBusy = false
        wait += 1
        withdrawAll()
        switch (phase, end.problem) {
        case (.over, _), (.closing, _): return
        case (_, .sessionGone):
            // The process ends by itself, and `exited` starts a new conversation
            return
        case (.breakingOff, .interrupted):
            sendCompact()
        case (_, .interrupted?): conclude(.failed("The run was broken off."))
        case (_, .signedOut?): conclude(.blocked(ClaudeRunner.signedOut))
        case (_, .limited(let until)?): conclude(.limited(until: until))
        case (.compacting, let problem):
            // A message of the user can have a turn of its own before the compacting begins
            if problem == nil, !hasSeenCompacting, wasBusy { return }
            compactingEnded(problem)
        case (_, .other(let words)?): conclude(.failed(words))
        case (.starting, nil): return
        case (.working, nil), (.breakingOff, nil): turnFinished(end.text)
        }
    }

    private func turnFinished(_ text: String) {
        guard unread.isEmpty else {
            // The agent was done before it read the user's last message. That one gets a turn of its own.
            phase = .working
            let current = wait
            return after(runner.setup.patienceForWords) { [weak self] in
                guard let self, wait == current, !isBusy, !isStopped, case .working = phase else { return }
                // Whoever sent it did not hear that it was read, and says it again to the next run
                unread = [:]
                turnFinished(text)
            }
        }
        guard isReview else {
            let summary = ClaudePrompts.tidy(text)
            return conclude(.done(summary.isEmpty ? job.ticket.title : summary))
        }
        let decision = ClaudePrompts.decision(in: text, code: code)
        if decision == .unclear || !hasReadChange, !hasAskedAgain {
            hasAskedAgain = true
            phase = .working
            say(ClaudePrompts.again(change: change ?? "", code: code, hasRead: hasReadChange))
            return
        }
        switch decision {
        case .approved(let words) where hasReadChange: conclude(.done(words))
        case .approved: conclude(.failed("The reviewer decided without reading the change."))
        case .changes(let words): conclude(.changesRequested(words))
        case .unclear: conclude(.failed("The reviewer gave no clear decision."))
        }
    }

    // MARK: - Compacting

    /// Only while nothing is half done, so no tool is cut off.
    private func compactIfFull() {
        guard case .working = phase, asks.isEmpty else { return }
        let isFull = window > 0 && job.brain.compactAt.map { Double(used) / Double(window) >= $0 } ?? false
        // If the summary itself fills most of the room, compacting again and again would help nobody
        if wantsCompact || isFull && Double(used) > Double(compactedTo) * 1.25 { beginCompacting() }
    }

    private func beginCompacting() {
        wantsCompact = false
        sayCompacting()
        guard hasSpoken else { return sendCompact() }
        phase = .breakingOff
        control("interrupt", ["subtype": "interrupt"])
    }

    private func sendCompact() {
        phase = .compacting
        (hasSeenCompacting, isBusy) = (false, false)
        send(["type": "user", "uuid": UUID().uuidString.lowercased(), "message": ["role": "user", "content": "/compact"]])
    }

    private func sayCompacting() {
        guard !hasSaidCompacting else { return }
        hasSaidCompacting = true
        tell(.compacting)
    }

    private func compactingEnded(_ problem: TurnEnd.Problem?) {
        if case .other(let words) = problem { tell(.log(.note, "Could not compact: \(words)")) }
        if hasSaidCompacting {
            // It did not happen. The card must not go on saying that it does.
            hasSaidCompacting = false
            compactedTo = used
            tell(.compacted(before: used, after: used))
        }
        phase = .working
        if hasSpoken { say(isReview ? "Carry on with the review where you left off. The same rules hold, also for the last line." : ClaudePrompts.carryOn) } else { sayFirstWords() }
    }

    // MARK: - Questions

    private func consider(_ request: ToolRequest) {
        guard case .working = phase, let policy else { return reply(request.id, no: "The run is being changed. Try again.") }
        if request.tool == "AskUserQuestion", !isReview { return askUser(request) }
        switch policy.decide(request) {
        case .allow: reply(request.id, yes: request.fields)
        case .deny(let reason):
            let what = request.text("command") ?? request.text("host") ?? request.text("file_path") ?? request.tool
            tell(.log(.note, "Not allowed: \(Visible.line(String(what.prefix(1000)), limit: 300))"))
            reply(request.id, no: reason)
        case .ask(let question): line(up: [Ask(request: request, question: question)])
        }
    }

    private func askUser(_ request: ToolRequest) {
        let asked = (request.fields["questions"] as? [[String: Any]] ?? []).compactMap { item -> Ask? in
            guard let text = item["question"] as? String, !text.isEmpty else { return nil }
            var labels: [String: String] = [:]
            let options = (item["options"] as? [[String: Any]] ?? []).compactMap { option -> String? in
                guard let label = option["label"] as? String else { return nil }
                let shown = Visible.line(label, limit: 100)
                labels[shown] = label
                return shown
            }
            let more = item["multiSelect"] as? Bool == true ? "\nYou can name more than one." : ""
            return Ask(request: request, question: Question(text: Visible.text(text) + more, options: options), original: text, labels: labels)
        }
        guard !asked.isEmpty else { return reply(request.id, no: "There is no question in the request.") }
        line(up: asked)
    }

    private func line(up new: [Ask]) {
        let isFirst = asks.isEmpty
        asks += new
        if isFirst { tell(.question(asks[0].question)) }
    }

    func answer(_ answer: Answer) {
        guard !isStopped, let ask = asks.first else { return }
        let id = ask.request.id
        asks.removeFirst()
        if let original = ask.original {
            let words = switch answer {
            case .text(let text): ask.labels[text] ?? text
            case .allow: "Yes."
            case .deny: "The user does not want to answer this. Decide yourself."
            }
            answers[id, default: [:]][original] = words
            if !asks.contains(where: { $0.request.id == id }) {
                var fields = ask.request.fields
                fields["answers"] = answers.removeValue(forKey: id)
                reply(id, yes: fields)
            }
        } else {
            switch answer {
            case .allow: reply(id, yes: ask.request.fields)
            case .deny: reply(id, no: "The user said no. Do not try to get the same in another way. Carry on without it, or say in your summary what is missing.")
            // Words are never a yes
            case .text(let text): reply(id, no: "The user did not allow it and says: \(text)")
            }
        }
        askNext()
    }

    /// The next question, or back to where the agent was.
    private func askNext() {
        if let next = asks.first { return tell(.question(next.question)) }
        if let event = heldStage ?? lastStage { tell(event) } else { tell(.stage(isReview ? .reviewing : .planning, line: "Carrying on", progress: 0.12)) }
        heldStage = nil
        if wantsCompact { compact() }
    }

    private func withdraw(_ id: String) {
        guard let first = asks.first else { return }
        asks.removeAll { $0.request.id == id }
        answers[id] = nil
        if first.request.id == id { askNext() }
    }

    private func withdrawAll() {
        guard !asks.isEmpty else { return }
        asks = []
        answers = [:]
        askNext()
    }

    // MARK: - What the user wants

    func tell(_ text: String) {
        guard !isStopped else { return }
        switch phase {
        case .starting: early.append(text)
        case .working where !hasSpoken, .compacting where !hasSpoken: early.append(text)
        case .working, .breakingOff, .compacting: unread[say(ClaudePrompts.fromUser(text))] = text
        // Too late for this run. It never says that it was heard, so the next one gets it.
        case .closing, .over: break
        }
    }

    func compact() {
        guard !isStopped else { return }
        switch phase {
        case .starting: wantsCompact = true
        // An open question would be lost
        case .working: if asks.isEmpty, hasSpoken { beginCompacting() } else { wantsCompact = true }
        case .breakingOff, .compacting, .closing, .over: break
        }
    }

    func approveCommands(_ isOn: Bool) {
        approves = isOn
        policy?.approvesCommands = isOn
    }

    func use(_ brain: Brain) {
        let old = job.brain
        job.brain = brain
        guard !isStopped, process != nil else { return }
        if brain.model != old.model {
            control("model", ["subtype": "set_model", "model": brain.model.rawValue])
            control("context", ["subtype": "get_context_usage"])
        }
        if brain.thinking != old.thinking {
            control("effort", ["subtype": "apply_flag_settings", "settings": ["effortLevel": brain.thinking == .auto ? NSNull() : brain.thinking.rawValue as Any]])
        }
    }

    func stop() {
        guard !isStopped else { return }
        isStopped = true
        phase = .over
        process?.stop()
    }

    func ended() async { await runner.waitForEnd(of: self) }

    // MARK: - Sending

    @discardableResult private func say(_ text: String) -> String {
        let id = UUID().uuidString.lowercased()
        send(["type": "user", "uuid": id, "message": ["role": "user", "content": text]])
        return id
    }

    private func control(_ name: String, _ request: [String: Any]) {
        nextRequest += 1
        send(["type": "control_request", "request_id": "\(name)-\(nextRequest)", "request": request])
    }

    private func reply(_ id: String, yes input: [String: Any]) { respond(id, ["behavior": "allow", "updatedInput": input]) }
    private func reply(_ id: String, no reason: String) { respond(id, ["behavior": "deny", "message": reason]) }
    private func respond(_ id: String, _ response: [String: Any]) {
        send(["type": "control_response", "response": ["subtype": "success", "request_id": id, "response": response]])
    }

    private func send(_ message: [String: Any]) {
        guard let line = try? JSONSerialization.data(withJSONObject: message, options: .withoutEscapingSlashes) else { return }
        process?.send(line)
    }

    private func tell(_ event: RunEvent) {
        if !isStopped { emit(event) }
    }

    private func after(_ seconds: Double, _ work: @escaping @MainActor () -> Void) {
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            work()
        }
    }

    // MARK: - The end

    /// The result is told when the process is gone, so nothing changes the files after it.
    private func conclude(_ event: RunEvent) {
        withdrawAll()
        phase = .closing(event)
        process?.finish(within: runner.setup.patienceAtEnd)
    }

    private func exited(_ exit: ClaudeProcess.Exit) {
        process = nil
        guard !isStopped else { return leave() }
        if case .closing(let event) = phase { return end(event) }
        if sessionID != nil, !hasSpoken, exit.errors.contains("No conversation found") { return startOver() }
        if ClaudeStream.isSignedOut(exit.errors) { return end(.blocked(ClaudeRunner.signedOut)) }
        let words = exit.errors.split(whereSeparator: \.isNewline).last.map { ": \(Visible.line(String($0)))" } ?? "."
        end(.failed("Claude ended before the work was done\(words)"))
    }

    private func startOver() {
        sessionID = nil
        phase = .starting
        (isReady, isFenceClosed) = (false, false)
        files?.remove()
        files = nil
        tell(.log(.note, "The earlier conversation is gone. The agent starts a new one and looks at the work so far."))
        Task {
            guard let cli = await runner.setup.find(), !isStopped else { return isStopped ? leave() : end(.blocked(ClaudeRunner.missing)) }
            await launch(cli.path)
        }
    }

    private func end(_ event: RunEvent) {
        leave()
        // Last, because the engine may start the next run from in here
        if !isStopped {
            isStopped = true
            emit(event)
        }
    }

    private func leave() {
        phase = .over
        files?.remove()
        files = nil
        runner.forget(self)
    }
}

/// Reads on the process's own thread. Large lines do not hold up the interface.
private nonisolated final class Reader: Sendable {
    private let stream: Mutex<ClaudeStream>
    init(_ stream: ClaudeStream) { self.stream = Mutex(stream) }
    func read(_ line: Data) -> [ClaudeNews] { stream.withLock { $0.read(line) } }
}

/// Everything a run needs on disk, made away from the main actor.
private nonisolated struct Preparation: Sendable {
    var files: RunFolder
    var fence: ClaudeFence
    var places: PermissionPolicy.Places
    var notes: String?
    var obstacle: String?

    init(root: String, worktree: String, isReview: Bool, handout: String?, home: URL, packages: String, allowsLocalServers: Bool, approvesCommands: Bool) throws {
        let root = realPath(root), worktree = realPath(worktree)
        for path in [root, worktree, home.path] where !ClaudeFence.canGuard(path) {
            throw WorkshopError(message: "Agents cannot work in \(Visible.line(path)), because the sandbox cannot protect a folder with such characters in its name.", needsUser: true)
        }
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: worktree, isDirectory: &isFolder), isFolder.boolValue else { throw WorkshopError(message: "The ticket's folder is gone.") }
        guard worktree != root else { throw WorkshopError(message: "Agents do not work in the main checkout.") }
        if let problem = RemoteLogin.problem(in: RemoteLogin.gitFolder(of: root)) { throw problem }
        do { try FileManager.default.createDirectory(atPath: packages, withIntermediateDirectories: true) } catch {
            throw WorkshopError(message: "There is no place for downloads: \(error.localizedDescription)")
        }
        files = try RunFolder()
        do {
            let rootURL = URL(fileURLWithPath: root, isDirectory: true), treeURL = URL(fileURLWithPath: worktree, isDirectory: true)
            let memory = ClaudeMemory.find(root: rootURL, home: home)
            obstacle = ProjectSettings.obstacle(root: rootURL, worktree: treeURL)
            let project = obstacle == nil ? nil : ProjectSettings.instructions(worktree: treeURL, root: rootURL, home: home)
            let texts = [project, memory.text()].compactMap(\.self)
            notes = texts.isEmpty ? nil : try files.write(texts.joined(separator: "\n\n"), to: "notes.md")
            fence = ClaudeFence(isReview: isReview, root: root, worktree: worktree, temporary: files.temporary, packages: realPath(packages), empty: files.empty,
                                notes: memory.fromAbove.map { realPath($0.url.path) }, handout: handout == nil ? nil : try files.write(handout!, to: "change.diff"),
                                keyFiles: KeyFiles.missing(from: worktree, in: root), remoteHosts: ClaudeFence.remoteHosts(root: root),
                                allowsLocalServers: allowsLocalServers, approvesCommands: approvesCommands, pluginsOff: PluginServers.find(home: home), home: home.path)
            places = PermissionPolicy.Places(fence)
        } catch {
            files.remove()
            throw error
        }
    }
}
