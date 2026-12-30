import Foundation

/// One thing the CLI said, in the app's own terms.
nonisolated enum ClaudeNews: Sendable {
    /// It is up and answers. nil when it does not say whether its sandbox is on.
    case ready(sandbox: Bool?)
    case sandbox(SandboxReport?)
    case event(RunEvent)
    /// It waits for a yes or a no, or for an answer to its question.
    case asks(ToolRequest)
    /// It no longer waits for this one.
    case withdrawn(String)
    /// A message the app sent has been read.
    case heard(String)
    /// It is thinking or using tools, so a turn is under way.
    case busy
    /// Every tool has answered and nothing is half done.
    case betweenSteps
    /// A file was read to the agent, by the name it used.
    case read(String)
    case compacting
    case compacted(before: Int, after: Int)
    case turnEnded(TurnEnd)
    case refused(request: String, words: String)
}

nonisolated struct TurnEnd: Equatable, Sendable {
    enum Problem: Equatable, Sendable {
        case signedOut
        case limited(Date?)
        case sessionGone
        /// The app broke it off itself, or somebody else did.
        case interrupted
        case other(String)
    }
    /// The agent's last words.
    var text: String
    /// nil when the turn came to its own end.
    var problem: Problem?
}

/// Turns the CLI's lines into news. No processes and no clock, so recorded streams can be played through it.
nonisolated struct ClaudeStream {
    let worktree: String
    let isReview: Bool

    private struct Use {
        var tool: String
        var subject: String
        /// Only looks, so the change on disk stays as it is.
        var isReading: Bool
        var file: String?
    }
    private var open: [String: Use] = [:]
    private var order: [String] = []
    private var hasEdited = false
    private var stage = Stage.planning
    private var lastLine: String?
    private var lastEdit: String?
    private var model: String?
    private var used = 0
    private var window = 0
    private var knowsWindow = false
    private var limit: (isReached: Bool, until: Date?) = (false, nil)
    private var lastError: String?
    private var session: String?

    init(worktree: String, isReview: Bool) {
        self.worktree = worktree
        self.isReview = isReview
        if isReview { stage = .reviewing }
    }

    /// Where a stage sits in the lane. Not a measurement.
    static func progress(_ stage: Stage) -> Double {
        switch stage {
        case .planning: 0.12
        case .editing: 0.45
        case .testing: 0.78
        case .reviewing: 0.5
        default: 0
        }
    }

    // MARK: - Lines

    mutating func read(_ line: Data) -> [ClaudeNews] {
        guard let message = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let type = message["type"] as? String else { return [] }
        // What a helper of the agent does is its own business
        if message["parent_tool_use_id"] is String { return [] }
        switch type {
        case "system": return system(message)
        case "assistant": return assistant(message)
        case "user": return user(message)
        case "result": return result(message)
        case "control_request": return request(message)
        case "control_response": return answer(message["response"] as? [String: Any] ?? [:])
        case "control_cancel_request": return (message["request_id"] as? String).map { [.withdrawn($0)] } ?? []
        case "rate_limit_event":
            let info = message["rate_limit_info"] as? [String: Any]
            limit = (info?["status"] as? String == "rejected", (info?["resetsAt"] as? Double).map { Date(timeIntervalSince1970: $0) })
            return plan(info ?? [:])
        default: return []
        }
    }

    /// There is one window for a few hours and one for a week. The fuller one is what counts.
    private func plan(_ info: [String: Any]) -> [ClaudeNews] {
        let windows = (info["unifiedWindows"] as? [String: [String: Any]] ?? [:]).values.compactMap { $0["utilization"] as? Double }
        guard let most = (windows + [info["utilization"] as? Double].compactMap(\.self)).max() else { return [] }
        return [.event(.plan(PlanUse(fraction: min(1, max(0, most)), isPaidExtra: info["isUsingOverage"] as? Bool ?? false)))]
    }

    private mutating func system(_ message: [String: Any]) -> [ClaudeNews] {
        switch message["subtype"] as? String {
        case "init":
            model = message["model"] as? String ?? model
            guard let id = message["session_id"] as? String, id != session else { return [] }
            session = id
            return [.event(.session(id))]
        case "status" where message["status"] as? String == "compacting":
            return [.compacting]
        case "status" where message["compact_result"] as? String == "failed":
            return [.event(.log(.error, "Could not compact: \(Visible.line(message["compact_error"] as? String ?? "no reason given"))"))]
        case "compact_boundary":
            let numbers = message["compact_metadata"] as? [String: Any]
            let before = numbers?["pre_tokens"] as? Int ?? used, after = numbers?["post_tokens"] as? Int ?? 0
            used = after
            return [.compacted(before: before, after: after)]
        case "permission_denied" where message["decision_reason_type"] as? String == "rule":
            // The fence held. The user should know what was tried. What a hook of the user says no to is not news.
            guard let id = message["tool_use_id"] as? String, let use = open[id] else { return [] }
            return [.event(.log(.note, "Not allowed: \(use.subject)"))]
        default: return []
        }
    }

    // MARK: - What the agent does

    private mutating func assistant(_ message: [String: Any]) -> [ClaudeNews] {
        let body = message["message"] as? [String: Any] ?? [:]
        lastError = message["error"] as? String
        var news: [ClaudeNews] = [.busy]
        // Words the CLI wrote itself, for example that nobody is signed in
        if body["model"] as? String == "<synthetic>" { return lastError == nil ? [] : news }
        if let usage = body["usage"] as? [String: Any] {
            let now = ["input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens", "output_tokens"].reduce(0) { $0 + (usage[$1] as? Int ?? 0) }
            if now > 0, now != used {
                used = now
                news += contextNews
            }
        }
        for block in body["content"] as? [[String: Any]] ?? [] where block["type"] as? String == "tool_use" {
            guard let id = block["id"] as? String, let tool = block["name"] as? String else { continue }
            let use = describe(tool, block["input"] as? [String: Any] ?? [:])
            open[id] = use
            order.append(id)
            news += step(tool, use)
        }
        return news
    }

    private var contextNews: [ClaudeNews] { window > 0 && used > 0 ? [.event(.context(used: used, window: window))] : [] }

    private func describe(_ tool: String, _ input: [String: Any]) -> Use {
        func text(_ name: String) -> String { input[name] as? String ?? "" }
        switch tool {
        case "Read": return Use(tool: tool, subject: short(text("file_path")), isReading: true, file: text("file_path"))
        case "Glob", "Grep": return Use(tool: tool, subject: Visible.line(text("pattern"), limit: 40), isReading: true)
        case "Edit", "Write", "NotebookEdit":
            let path = text("file_path").isEmpty ? text("notebook_path") : text("file_path")
            return Use(tool: tool, subject: short(path), isReading: false, file: path)
        case "Bash":
            let command = withoutFolder(text("command"))
            return Use(tool: tool, subject: Visible.line(command, limit: 300), isReading: false)
        case "Skill": return Use(tool: tool, subject: Visible.line(text("skill"), limit: 40), isReading: true)
        default: return Use(tool: tool, subject: Visible.line(tool, limit: 40), isReading: true)
        }
    }

    private mutating func step(_ tool: String, _ use: Use) -> [ClaudeNews] {
        let line: String
        switch tool {
        case "Read":
            let count = open.values.count { $0.tool == "Read" }
            line = count > 1 ? "Reading \(count) files" : "Reading \(use.subject)"
        case "Glob", "Grep": line = use.subject.isEmpty ? "Searching" : "Searching for \(use.subject)"
        case "Edit", "NotebookEdit": line = "Editing \(use.subject)"
        case "Write": line = "Writing \(use.subject)"
        case "Bash": line = "Running \(Visible.line(use.subject, limit: 48))"
        case "Skill": line = "Using \(use.subject)"
        // The question itself follows
        case "AskUserQuestion": return []
        default: line = "Using \(use.subject)"
        }
        if !isReview {
            if Self.editors.contains(tool) {
                stage = .editing
            } else if tool == "Bash", hasEdited, Self.isCheck(use.subject) {
                stage = .testing
            }
        }
        return show(line)
    }

    private mutating func show(_ line: String) -> [ClaudeNews] {
        guard line != lastLine else { return [] }
        lastLine = line
        return [.event(.stage(stage, line: line, progress: Self.progress(stage)))]
    }

    private mutating func user(_ message: [String: Any]) -> [ClaudeNews] {
        if message["isReplay"] as? Bool == true { return (message["uuid"] as? String).map { [.heard($0)] } ?? [] }
        guard let blocks = (message["message"] as? [String: Any])?["content"] as? [[String: Any]] else { return [] }
        // Says which results come from a hook or a rule instead of the tool
        let stopped = Set((message["tool_result_meta"] as? [[String: Any]] ?? []).filter { $0["non_execution_kind"] != nil }.compactMap { $0["id"] as? String })
        var news: [ClaudeNews] = []
        for block in blocks where block["type"] as? String == "tool_result" {
            guard let id = block["tool_use_id"] as? String, let use = open.removeValue(forKey: id) else { continue }
            order.removeAll { $0 == id }
            guard !stopped.contains(id) else {
                // The first edit did not happen after all
                if !isReview, !hasEdited, Self.editors.contains(use.tool) { stage = .planning }
                continue
            }
            news += finished(use, failed: block["is_error"] as? Bool ?? false)
            if open.isEmpty { news.append(.betweenSteps) }
        }
        return news
    }

    private mutating func finished(_ use: Use, failed: Bool) -> [ClaudeNews] {
        switch use.tool {
        case "Read": return failed ? [] : [.read(use.file ?? "")]
        case "Edit", "Write", "NotebookEdit":
            guard !failed else { return [] }
            defer { lastEdit = use.subject }
            hasEdited = true
            return (use.subject == lastEdit ? [] : [.event(.log(.edit, use.subject))]) + [.event(.touchedFiles)]
        case "Bash":
            lastEdit = nil
            return [.event(.log(.command, use.subject + (failed ? " (failed)" : ""))), .event(.touchedFiles)]
        default: return []
        }
    }

    // MARK: - Questions and answers

    private func request(_ message: [String: Any]) -> [ClaudeNews] {
        guard let id = message["request_id"] as? String, let request = message["request"] as? [String: Any], request["subtype"] as? String == "can_use_tool",
              let tool = request["tool_name"] as? String,
              let input = try? JSONSerialization.data(withJSONObject: request["input"] as? [String: Any] ?? [:], options: [.withoutEscapingSlashes, .sortedKeys]) else { return [] }
        return [.asks(ToolRequest(id: id, tool: tool, input: input))]
    }

    private mutating func answer(_ response: [String: Any]) -> [ClaudeNews] {
        let id = response["request_id"] as? String ?? "", content = response["response"] as? [String: Any] ?? [:]
        let isFine = response["subtype"] as? String == "success"
        switch id.prefix(while: { $0 != "-" }) {
        case "initialize" where isFine: return [.ready(sandbox: content["sandbox_enabled"] as? Bool)]
        case "sandbox": return [.sandbox(isFine ? SandboxReport(content) : nil)]
        case "context":
            // The smaller of the model's window and what the user set as the size to compact at
            guard let size = content["maxTokens"] as? Int, size > 0 else { return [] }
            window = size
            knowsWindow = true
            return contextNews
        default: return isFine ? [] : [.refused(request: id, words: response["error"] as? String ?? "")]
        }
    }

    // MARK: - The end of a turn

    private mutating func result(_ message: [String: Any]) -> [ClaudeNews] {
        // Tools that were cut off never answer
        open = [:]
        order = []
        lastLine = nil
        var news: [ClaudeNews] = []
        let models = message["modelUsage"] as? [String: [String: Any]] ?? [:]
        if !knowsWindow, let size = (model.flatMap { models[$0] } ?? models.values.first)?["contextWindow"] as? Int, size > 0 {
            window = size
            news += contextNews
        }
        // The numbers of this turn alone
        let spent = message["usage"] as? [String: Any] ?? [:]
        let tokens = ["input_tokens", "cache_creation_input_tokens", "output_tokens"].reduce(0) { $0 + (spent[$1] as? Int ?? 0) }
        if tokens > 0 { news.append(.event(.spent(tokens))) }
        let text = message["result"] as? String ?? ""
        let isError = message["is_error"] as? Bool ?? (message["subtype"] as? String != "success")
        news.append(.turnEnded(TurnEnd(text: text, problem: isError ? problem(message, text) : nil)))
        return news
    }

    private func problem(_ message: [String: Any], _ text: String) -> TurnEnd.Problem {
        let errors = (message["errors"] as? [String] ?? []).joined(separator: " "), words = text.isEmpty ? errors : text
        if (message["terminal_reason"] as? String ?? "").hasPrefix("aborted") { return .interrupted }
        if errors.contains("No conversation found") { return .sessionGone }
        if Self.isSignedOut(words, lastError) { return .signedOut }
        // "Too many requests" for a moment is not the plan's limit
        let isLimit = limit.isReached && ["rate_limit", "billing_error", nil].contains(lastError)
        if isLimit || words.contains(/(?i)^(claude ai )?(you've (hit|reached) your|usage limit reached|you're out of)/) { return .limited(limit.isReached ? limit.until : nil) }
        return .other(Visible.line(words.isEmpty ? "Claude stopped without saying why." : words, limit: 300))
    }

    static func isSignedOut(_ words: String, _ code: String? = nil) -> Bool {
        ["authentication_failed", "oauth_org_not_allowed"].contains(code) || words.contains(/(?i)please run \/login|not logged in|invalid api key|oauth token (has )?(expired|revoked)|login expired/)
    }

    // MARK: - Words

    /// A path as the user knows it: from the top of the repository.
    private func short(_ path: String) -> String {
        for folder in [worktree, URL(fileURLWithPath: worktree).resolvingSymlinksInPath().path] where path.hasPrefix(folder + "/") {
            return Visible.line(String(path.dropFirst(folder.count + 1)), limit: 80)
        }
        let isPlain = !path.hasPrefix("/")
        return Visible.line(isPlain ? path : (path as NSString).lastPathComponent, limit: 80)
    }

    /// Many commands begin by going to the folder they are in already.
    private func withoutFolder(_ command: String) -> String {
        for start in ["cd \(worktree) && ", "cd \"\(worktree)\" && ", "cd '\(worktree)' && "] where command.hasPrefix(start) {
            return String(command.dropFirst(start.count))
        }
        return command
    }

    private static let editors: Set = ["Edit", "Write", "NotebookEdit"]
    private static let checkers: Set = [
        "jest", "vitest", "pytest", "tsc", "eslint", "biome", "oxlint", "prettier", "mocha", "ava", "playwright", "cypress", "xcodebuild", "swiftc", "make", "just",
        "gradle", "gradlew", "mvn", "mvnw", "rspec", "rubocop", "phpunit", "phpstan", "tox", "nox", "ruff", "mypy", "pyright", "clippy", "forge", "anchor", "cmake", "ctest", "bazel",
    ]
    private static let launchers: Set = [
        "npm", "pnpm", "yarn", "bun", "npx", "pnpx", "bunx", "deno", "node", "cargo", "go", "swift", "dotnet", "uv", "uvx", "poetry", "python", "python3", "bundle", "rake", "composer", "mix", "turbo", "nx",
    ]

    /// Looks at programs and their first words, so that reading a file with "test" in its name does not count.
    static func isCheck(_ command: String) -> Bool {
        ShellWords(command).commands.map(ShellWords.core).contains { words in
            guard let program = words.first else { return false }
            if checkers.contains(program) { return true }
            if ["sh", "bash", "zsh"].contains(program) || program.hasSuffix(".sh") {
                return words.prefix(2).contains { $0.contains(/(?i)(^|[\/_\-])(test|check|build|lint|ci)s?([_\-.]|$)/) }
            }
            guard launchers.contains(program) else { return false }
            return words.dropFirst().prefix(4).contains { word in
                checkers.contains(word) || word.contains(/(?i)^-{0,2}(test|tests|spec|check|build|lint|typecheck|type-check|types|vet|clippy|e2e|unit|unittest|validate)([:\-_.]\S*)?$/)
            }
        }
    }
}
