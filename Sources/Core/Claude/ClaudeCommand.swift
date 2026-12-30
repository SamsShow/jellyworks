/// Turns choices into arguments for the `claude` CLI. It never starts anything.
///
/// The words themselves go in through standard input, so a prompt that starts with a dash is never read as a
/// flag and nothing private shows up in the process list.
enum ClaudeCommand {
    /// The oldest version the fence was tested with. Before that, a repository's settings could open it.
    static let oldest = "2.1.332"

    /// Reviewers have nothing to edit with. No list has a tool that starts sessions, schedules or sends messages.
    static func tools(_ kind: RunJob.Kind) -> String {
        switch kind {
        case .build: "Read,Glob,Grep,Edit,Write,Bash,Skill,AskUserQuestion"
        case .review: "Read,Glob,Grep,Bash"
        }
    }

    /// `notes` is a file for the system prompt. `userSettingsOnly` leaves out the repository's own settings.
    static func arguments(_ kind: RunJob.Kind, brain: Brain, settings: String, notes: String? = nil, userSettingsOnly: Bool = false,
                          sessionID: String? = nil) -> [String] {
        var arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--replay-user-messages",
                         "--permission-prompt-tool", "stdio", "--strict-mcp-config", "--tools", tools(kind),
                         // Always given, because the user's own default can be a mode that asks nobody.
                         "--permission-mode", kind == .build ? "acceptEdits" : "manual",
                         "--settings", settings, "--model", brain.model.rawValue]
        if brain.thinking != .auto { arguments += ["--effort", brain.thinking.rawValue] }
        if let notes { arguments += ["--append-system-prompt-file", notes] }
        if userSettingsOnly { arguments += ["--setting-sources", "user"] }
        if let sessionID { arguments += ["--resume", sessionID] }
        return arguments
    }

    /// "2.1.332" is new enough for "2.1.332", and "2.2" too.
    static func isNewEnough(_ version: String) -> Bool {
        func numbers(_ text: String) -> [Int] { text.prefix { $0 != "-" }.split(separator: ".").map { Int($0) ?? 0 } }
        return !numbers(version).lexicographicallyPrecedes(numbers(oldest))
    }
}
