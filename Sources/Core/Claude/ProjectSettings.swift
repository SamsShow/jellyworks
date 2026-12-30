import Foundation

/// Decides if a repository's own Claude settings may be loaded.
///
/// The sandbox and the deny rules hold whatever these files say. What the CLI starts by itself is the gap: hooks run
/// outside the sandbox with all of the user's rights, and one that calls a script of the repository would run whatever
/// the agent wrote into that script. The fence switches all hooks off, and this is the second line behind that. It also
/// keeps out environment variables, plugins and status lines.
/// So a repository with only plain settings is loaded as in the terminal, and for any other one the CLI gets
/// `--setting-sources user` and the app hands over its CLAUDE.md files itself.
nonisolated enum ProjectSettings {
    /// Settings that start nothing and open nothing.
    private static let plain: Set = [
        "$schema", "permissions", "model", "effortLevel", "outputStyle", "language", "attribution", "includeCoAuthoredBy", "cleanupPeriodDays",
        "respectGitignore", "enabledMcpjsonServers", "disabledMcpjsonServers", "enableAllProjectMcpServers", "claudeMdExcludes",
    ]
    private static let plainPermissions: Set = ["allow", "deny", "ask", "defaultMode", "disableAutoMode", "disableBypassPermissionsMode"]

    /// nil when everything may be loaded, or what stands in the way.
    static func obstacle(root: URL, worktree: URL) -> String? {
        let tree = realPath(worktree.path)
        for folder in [worktree, root] {
            let claude = folder.appending(path: ".claude")
            for name in ["settings.json", "settings.local.json"] {
                let file = claude.appending(path: name)
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                if isOpen(file.path, tree) { return "\(name) leads to a file that an agent can change" }
                guard let data = try? Data(contentsOf: file), let settings = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return "\(name) cannot be read"
                }
                if let key = settings.keys.sorted().first(where: { !plain.contains($0) }) { return "\(name) sets \(key)" }
                if let what = permissions(settings["permissions"]) { return "\(name) \(what)" }
            }
            for kind in ["skills", "agents", "commands"] {
                if let what = trouble(in: claude.appending(path: kind).path, worktree: tree) { return "its \(kind) \(what)" }
            }
        }
        return nil
    }

    private static func permissions(_ value: Any?) -> String? {
        guard let value else { return nil }
        guard let rules = value as? [String: Any] else { return "has permissions that cannot be read" }
        if let key = rules.keys.sorted().first(where: { !plainPermissions.contains($0) }) { return "sets \(key)" }
        // Commands stay in the sandbox whatever is allowed. Rules for files could reach outside the worktree.
        let allowed = (rules["allow"] as? [Any] ?? []).map { $0 as? String ?? "" }
        let isPlain = allowed.allSatisfy { rule in ["Bash", "mcp__", "WebFetch", "WebSearch", "Skill"].contains { rule.hasPrefix($0) } }
        return isPlain ? nil : "allows more than commands"
    }

    /// Skills, agents and commands can bring hooks in the block at the top of their file. Links are followed.
    private static func trouble(in path: String, worktree: String, depth: Int = 0) -> String? {
        if isOpen(path, worktree) { return "lead to files that an agent can change" }
        let place = realPath(path)
        switch fileType(place) {
        case .typeDirectory:
            guard depth < 12, let names = try? FileManager.default.contentsOfDirectory(atPath: place) else { return "cannot be read" }
            return names.lazy.compactMap { trouble(in: "\(place)/\($0)", worktree: worktree, depth: depth + 1) }.first
        case .typeRegular: return path.lowercased().hasSuffix(".md") && hasHooks(place) ? "have hooks" : nil
        default: return nil
        }
    }

    /// Agents cannot write in their worktree's `.claude`. A link in there can still lead to a file that they can write, and
    /// that one could change after this look at it.
    private static func isOpen(_ path: String, _ worktree: String) -> Bool {
        let place = realPath(path)
        return place.hasPrefix(worktree + "/") && place != "\(worktree)/.claude" && !place.hasPrefix("\(worktree)/.claude/")
    }

    /// Anything but a plain block at the top counts as one with hooks.
    private static func hasHooks(_ file: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: file) else { return fileType(file) != nil }
        guard let text = String(data: data, encoding: .utf8) else { return true }
        // "\r\n" is one character, and a file can begin with an invisible mark
        let lines = text.trimmingPrefix("\u{FEFF}").split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        guard let start = lines.firstIndex(where: { !$0.allSatisfy(\.isWhitespace) }), lines[start].trimmingPrefix(while: \.isWhitespace).hasPrefix("---") else { return false }
        let rest = lines[(start + 1)...]
        guard let end = rest.firstIndex(where: { $0.hasPrefix("---") }) else { return true }
        // Quotes and escapes can write the same word in other ways
        return rest[..<end].contains { $0.localizedCaseInsensitiveContains("hooks") || $0.contains("\\") || $0.trimmingPrefix(while: \.isWhitespace).hasPrefix("{") }
    }

    /// The instruction files the CLI leaves out together with the settings, as one text.
    static func instructions(worktree: URL, root: URL, home: URL, limit: Int = 100_000) -> String? {
        var room = limit
        let parts = ClaudeMemory.instructionFiles(for: root, worktree: worktree, home: home).compactMap { file -> String? in
            guard let text = try? String(contentsOf: file, encoding: .utf8), !text.allSatisfy(\.isWhitespace) else { return nil }
            let (kept, wasCut) = ClaudeMemory.cut(text, to: room)
            room -= kept.count
            return "## \(file.path)\n\n\(kept)" + (wasCut ? "\n[Cut off here because it is long. Read the rest in the file.]" : "")
        }
        guard !parts.isEmpty else { return nil }
        return """
            # Instructions for this repository

            These are the project's own instruction files. Follow them. Where one names another file with @, read that \
            file too. Folders further down can have a CLAUDE.md of their own: read it before you change files there.

            \(parts.joined(separator: "\n\n"))
            """
    }
}
