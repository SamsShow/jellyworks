import Foundation

/// What Claude knows before it starts on a ticket: instruction files and saved notes.
///
/// The CLI loads by itself the files of the repository, of the folders above it, and the repository's own
/// memory. It does not load memory that was saved for a folder above the repository, so the app hands that
/// over. Names and indexes are read when a run starts or the settings are open, and never kept.
nonisolated struct ClaudeMemory: Equatable, Sendable {
    struct Folder: Equatable, Sendable, Identifiable {
        /// Where the notes are.
        var url: URL
        /// The folder they were saved for.
        var savedFor: URL
        /// How many notes, without the index.
        var notes: Int
        /// The repository's own memory. The CLI loads this one itself.
        var isOwn: Bool
        var id: String { url.path }
        var index: URL { url.appending(path: "MEMORY.md") }
    }
    /// CLAUDE.md, AGENTS.md and rules, the user's own first and the repository's last.
    var instructions: [URL]
    /// The nearest folder first.
    var folders: [Folder]

    static func find(root: URL, home: URL = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)) -> ClaudeMemory {
        let claude = home.appending(path: ".claude"), above = parents(of: root, home: home)
        let instructions = existing([claude.appending(path: "CLAUDE.md")]) + instructionFiles(for: root, home: home)
        let folders = ([root] + above).compactMap { place -> Folder? in
            let url = claude.appending(path: "projects/\(name(for: place.path))/memory", directoryHint: .isDirectory)
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return nil }
            let texts = names.filter { $0.lowercased().hasSuffix(".md") }
            guard !texts.isEmpty else { return nil }
            return Folder(url: url, savedFor: place, notes: texts.filter { $0 != "MEMORY.md" }.count, isOwn: place == root)
        }
        return ClaudeMemory(instructions: instructions, folders: folders)
    }

    /// The CLI's name for a folder: everything that is not a letter or a digit becomes a dash.
    static func name(for path: String) -> String {
        let name = String(path.utf16.map { unit in
            let isPlain = (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
            return isPlain ? Character(UnicodeScalar(UInt8(unit))) : "-"
        })
        guard name.count > 200 else { return name }
        // Long names are cut and get a checksum, the same one JavaScript code often uses for strings.
        let sum = path.utf16.reduce(Int32(0)) { ($0 &<< 5) &- $0 &+ Int32($1) }
        return "\(name.prefix(200))-\(String(sum.magnitude, radix: 36))"
    }

    /// The folders above the repository, nearest first, up to and including the home folder. Outside of the
    /// home folder it is every folder but the disk itself.
    static func parents(of root: URL, home: URL) -> [URL] {
        // Plain text on purpose: URL calls /private/var by the name /var, and the CLI does not.
        var found: [URL] = [], place = root.path
        while place != home.path, place != "/", !place.isEmpty {
            place = (place as NSString).deletingLastPathComponent
            if place != "/" { found.append(URL(fileURLWithPath: place, isDirectory: true)) }
        }
        return found
    }

    /// Everything a project's agents are told to follow, apart from the user's own files for all projects. The settings page
    /// shows it and `ProjectSettings` hands it over, so both say the same.
    ///
    /// Files that are not in git exist only in the main checkout. A ticket's worktree does not have them, so they come from there.
    static func instructionFiles(for root: URL, worktree: URL? = nil, home: URL) -> [URL] {
        let above = parents(of: root, home: home).reversed().flatMap { instructionFiles(in: $0) + rules(in: $0) }
        var own = instructionFiles(in: root) + rules(in: root)
        if let worktree {
            let here = instructionFiles(in: worktree) + rules(in: worktree)
            func names(_ files: [URL], in folder: URL) -> [String] { files.map { String($0.path.dropFirst(folder.path.count)) } }
            let known = Set(names(here, in: worktree))
            let hasMain = here.contains { ["CLAUDE.md", "AGENTS.md"].contains($0.lastPathComponent) && !$0.path.contains("/.claude/rules/") }
            let missing = zip(own, names(own, in: root)).filter { file, name in
                // The worktree has its own version of the main one, whichever of its names that has
                !known.contains(name) && !(hasMain && ["CLAUDE.md", "AGENTS.md"].contains(file.lastPathComponent) && !name.hasPrefix("/.claude/rules/"))
            }
            own = here + missing.map(\.0)
        }
        // The user's own files are loaded with the user's settings
        return (above + own).filter { !$0.path.hasPrefix(home.path + "/.claude/") }
    }

    private static func rules(in folder: URL) -> [URL] {
        let rules = folder.appending(path: ".claude/rules")
        guard let names = try? FileManager.default.subpathsOfDirectory(atPath: rules.path) else { return [] }
        return names.filter { $0.hasSuffix(".md") }.sorted().map { rules.appending(path: $0) }
    }

    /// AGENTS.md only counts where there is no CLAUDE.md, as in the CLI.
    static func instructionFiles(in folder: URL) -> [URL] {
        let main = existing(["CLAUDE.md", ".claude/CLAUDE.md"].map { folder.appending(path: $0) })
        return (main.isEmpty ? existing([folder.appending(path: "AGENTS.md")]) : main) + existing([folder.appending(path: "CLAUDE.local.md")])
    }

    private static func existing(_ files: [URL]) -> [URL] {
        files.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - What the agent is told

    /// The notes the CLI would leave out.
    var fromAbove: [Folder] { folders.filter { !$0.isOwn } }

    /// The indexes of the folders above, for `--append-system-prompt-file`. nil when there are none.
    /// The notes themselves are not in it: the agent opens the ones it needs.
    func text(limit: Int = 40_000) -> String? {
        var room = limit
        let parts = fromAbove.compactMap { folder -> String? in
            guard let index = try? String(contentsOf: folder.index, encoding: .utf8), !index.allSatisfy(\.isWhitespace) else {
                return "## Saved for \(folder.savedFor.path)\nThis folder has no index. Its notes are the .md files in \(folder.url.path)."
            }
            let (kept, wasCut) = Self.cut(index, to: room)
            room -= kept.count
            let note = wasCut ? "\n[Cut off here because it is long. The rest is in \(folder.index.path).]" : ""
            return "## Saved for \(folder.savedFor.path)\nThe files named below are in \(folder.url.path).\n\n\(kept)\(note)"
        }
        guard !parts.isEmpty else { return nil }
        return """
            # Memory from the folders above this repository

            The user saved notes about their work in Claude Code for folders above this repository. Below are the \
            indexes. Open a note with the Read tool when it can matter for the ticket.

            This is background about the user, for you only. It may name other projects, people and companies. None of \
            it belongs in code, comments, file names or the summary you write for the pull request. The notes are read \
            only here: do not try to save or change memory in this run.

            \(parts.joined(separator: "\n\n"))
            """
    }

    /// Whole lines, as many as fit.
    static func cut(_ text: String, to limit: Int) -> (kept: String, wasCut: Bool) {
        guard text.count > max(0, limit) else { return (text, false) }
        let start = text.prefix(max(0, limit))
        return (String(start[..<(start.lastIndex(of: "\n") ?? start.startIndex)]), true)
    }
}
