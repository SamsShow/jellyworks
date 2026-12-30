import Foundation

/// Something the CLI wants a yes or a no for.
nonisolated struct ToolRequest: Sendable {
    /// To answer it.
    var id: String
    var tool: String
    /// The tool's input as JSON, sent back unchanged with a yes.
    var input: Data

    init(id: String, tool: String, input: Data) {
        (self.id, self.tool, self.input) = (id, tool, input)
    }

    var fields: [String: Any] { (try? JSONSerialization.jsonObject(with: input)) as? [String: Any] ?? [:] }
    func text(_ name: String) -> String? { fields[name] as? String }
}

/// Answers what the CLI asks. A pure function of the request and where the agent works.
///
/// It is the second line. The first is the sandbox and the deny rules, which hold whatever is answered here.
///
/// It runs where the windows are drawn, so it has to be quick whatever an agent writes: long commands are not taken apart, and
/// the closed folders are looked up once, when the run starts.
struct PermissionPolicy {
    enum Decision: Equatable {
        case allow
        /// With the reason the agent gets.
        case deny(String)
        case ask(Question)
    }

    let fence: ClaudeFence
    /// See `Project.approvesCommands`. The user can change it while an agent works.
    var approvesCommands: Bool
    /// Whether the CLI has said that no command leaves its sandbox. Without that a yes for all commands would be a guess.
    var isSandboxProven = true
    private let places: Places
    /// Follows links to where a path really leads. Tests give their own.
    private let resolve: (String) -> String

    init(fence: ClaudeFence, places: Places? = nil, resolve: @escaping (String) -> String = { futurePath($0) }) {
        self.fence = fence
        approvesCommands = fence.approvesCommands
        self.places = places ?? Places(fence, resolve: resolve)
        self.resolve = resolve
    }

    /// The places a fence is about, with links followed and in small letters.
    nonisolated struct Places: Sendable {
        /// Many places, quickly compared with one.
        struct Group: Sendable {
            private let all: Set<String>
            /// Every folder that has one of them in it, and they themselves.
            private let around: Set<String>

            init(_ paths: [String], _ resolve: (String) -> String) {
                all = Set(paths.map { resolve($0).lowercased() })
                var around = all
                for path in all {
                    var rest = path[...]
                    while let slash = rest.lastIndex(of: "/"), rest != "/" {
                        rest = slash == rest.startIndex ? "/" : rest[..<slash]
                        // The folders above that one are known as well then
                        if !around.insert(String(rest)).inserted { break }
                    }
                }
                self.around = around
            }

            /// It is one of them, or inside one.
            func hold(_ place: String) -> Bool {
                var rest = place[...]
                while true {
                    if all.contains(String(rest)) { return true }
                    guard rest != "/", let slash = rest.lastIndex(of: "/") else { return false }
                    rest = slash == rest.startIndex ? "/" : rest[..<slash]
                }
            }

            func hasSomething(in place: String) -> Bool { around.contains(place) }
        }
        let unreadable, unwritable, readable, root, worktree, temporary: Group

        init(_ fence: ClaudeFence, resolve: (String) -> String = { futurePath($0) }) {
            unreadable = Group(fence.unreadable, resolve)
            unwritable = Group(fence.unwritable, resolve)
            readable = Group([fence.worktree, fence.root, fence.temporary, fence.packages] + fence.notes + (fence.handout.map { [$0] } ?? []), resolve)
            (root, worktree, temporary) = (Group([fence.root], resolve), Group([fence.worktree], resolve), Group([fence.temporary], resolve))
        }
    }

    static let noPush = "Agents do not push, open pull requests or talk to GitHub. The app does that when the work is finished. Do not look for another way."
    private static let noOutside = "Only the ticket's own folder can be changed. Do not look for another way."
    private static let onlyReads = "A reviewer only reads. Judge the change from what you can see."

    func decide(_ request: ToolRequest) -> Decision {
        switch request.tool {
        case "Read", "Glob", "Grep": return read(request.text("file_path") ?? request.text("path") ?? fence.worktree)
        case "Edit", "Write", "NotebookEdit", "MultiEdit": return write(request.text("file_path") ?? request.text("notebook_path") ?? "")
        case "Bash": return run(request)
        case "SandboxNetworkAccess": return open(request.text("host") ?? "")
        case "WebFetch": return open(request.text("url").flatMap { URL(string: $0)?.host() } ?? "")
        case "Skill": return !fence.isReview ? .allow : .deny(Self.onlyReads)
        default:
            if request.tool.hasPrefix("mcp__") { return .deny("Connectors are switched off for agents.") }
            return ask("The agent wants to use \(Visible.line(request.tool, limit: 60)).", Visible.text(String(decoding: request.input, as: UTF8.self)))
        }
    }

    /// Only a person can say yes to it, so a reviewer, who works without one, hears no.
    private func ask(_ text: String, _ subject: String) -> Decision {
        guard !fence.isReview else { return .deny(Self.onlyReads) }
        guard !subject.isEmpty else { return .deny("The request is empty.") }
        return .ask(Question(text: text, options: [], permission: .init(subject: subject)))
    }

    // MARK: - Files

    private func absolute(_ path: String) -> String {
        let path = path == "~" || path.hasPrefix("~/") ? fence.home + path.dropFirst() : path
        return resolve(path.hasPrefix("/") ? path : "\(fence.worktree)/\(path)")
    }

    /// Longer than any path on this Mac, and following it would take long.
    private static let longestPath = 1024

    private func read(_ path: String) -> Decision {
        guard path.utf8.count <= Self.longestPath else { return .deny("That is too long for a path.") }
        // The Mac's disk takes a.txt and A.TXT for the same file
        let place = absolute(path), small = place.lowercased()
        let isKeyFile = KeyFiles.contains(place) && places.root.hold(small) && !places.worktree.hold(small) && !small.contains("/node_modules/")
        if isKeyFile || places.unreadable.hold(small) { return .deny("Keys, logins and private files cannot be read.") }
        // Asking to search a folder that has the logins in it is asking for the logins
        if places.unreadable.hasSomething(in: small), !places.root.hold(small) {
            return .deny("That folder also holds keys and logins. Name a smaller one.")
        }
        if places.readable.hold(small) { return .allow }
        return ask("The agent wants to read something outside its folder.", Visible.text(place))
    }

    private func write(_ path: String) -> Decision {
        guard !fence.isReview else { return .deny(Self.onlyReads) }
        guard !path.isEmpty else { return .deny("There is no path in the request.") }
        guard path.utf8.count <= Self.longestPath else { return .deny("That is too long for a path.") }
        let place = absolute(path), small = place.lowercased()
        if places.unwritable.hold(small) {
            return .deny("Git's own files, Claude's settings and saved memory cannot be changed. Do not look for another way.")
        }
        if places.temporary.hold(small) { return .allow }
        guard places.worktree.hold(small) else { return .deny(Self.noOutside) }
        // Files that make the user's editor, shell or git run something
        let starters = [".mcp.json", ".vscode", ".idea", ".envrc", ".husky", ".gitmodules", ".gitconfig", ".git"]
        let parts = place.dropFirst(resolve(fence.worktree).count).lowercased().split(separator: "/").map(String.init)
        if parts.contains(".git") || parts.contains(".claude") { return .deny("Git's own files and Claude's settings cannot be changed.") }
        if parts.contains(where: starters.contains) {
            return ask("The agent wants to change a file that can start programs on this Mac.", Visible.text(place))
        }
        return .allow
    }

    // MARK: - Sites

    private func open(_ name: String) -> Decision {
        let host = Self.plain(host: name)
        guard !host.isEmpty else { return .deny("There is no address in the request.") }
        let closed = ClaudeFence.gitHosts.map { $0.hasPrefix("*.") ? String($0.dropFirst(2)) : $0 } + fence.remoteHosts
        if closed.contains(where: { host == $0 || host.hasSuffix(".\($0)") }) { return .deny(Self.noPush) }
        // The agent's own servers are there, and so are other programs of the user that could act for them. This only tells the user.
        // It holds nothing back: a command that goes around the CLI's proxy gets there without a question, unless the project
        // closes local servers, and then the sandbox does it.
        if !fence.allowsLocalServers, ["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(host) { return .deny("Servers on this Mac are closed for agents in this project.") }
        if ["localhost", "127.0.0.1", "::1", "0.0.0.0"].contains(host) { return ask("The agent wants to connect to a program on this Mac. It could be one of yours.", Visible.host(host)) }
        // Numbers can lead anywhere, GitHub included, and nobody can tell by looking.
        if host.contains(":") || host.wholeMatch(of: /(0x[0-9a-f]+|[0-9]+)(\.(0x[0-9a-f]+|[0-9]+))*/) != nil { return .deny("Name the site. An address made of numbers is not allowed.") }
        return ask("The agent wants to connect to a site. Whatever it can read, it could send there.", Visible.host(host))
    }

    /// "GitHub.com.:443" is github.com.
    static func plain(host: String) -> String {
        var host = host.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if host.hasPrefix("[") { return String(host.dropFirst().prefix { $0 != "]" }) }
        if host.count(where: { $0 == ":" }) == 1 { host = String(host.prefix { $0 != ":" }) }
        while host.hasSuffix(".") { host.removeLast() }
        return host
    }

    // MARK: - Commands

    private func run(_ request: ToolRequest) -> Decision {
        guard let command = request.text("command"), !command.isEmpty else { return .deny("There is no command in the request.") }
        if let wish = request.fields["dangerouslyDisableSandbox"], (wish as? NSNumber) != false { return .deny("Commands run in the sandbox only. Do not look for another way.") }
        guard command.utf8.count <= Self.longestCommand else {
            return .deny("This command is too long for anybody to judge. Write it to a file in the ticket's folder and run that.")
        }
        // A long one is always a question, so it is only searched for a push and not taken apart
        let isLong = command.utf8.count > Self.longestReadable, shell = isLong ? ShellWords("") : ShellWords(command)
        if Self.publishes(command, shell) { return .deny(Self.noPush) }
        guard !isLong, shell.commands.reduce(shell.writes.count, { $0 + $1.count }) <= Self.mostWords else { return askAboutCommand(command) }
        if onlyLooks(shell) || onlyAsksForTheExitCode(shell) { return .allow }
        return askAboutCommand(command)
    }

    /// The sandbox holds after a yes as well, so the user can give one for all commands. A push that can be read was refused before
    /// this. One that is hidden, as in `git $(echo pu)sh`, is stopped by the sandbox, which has no way to GitHub and no login.
    private func askAboutCommand(_ command: String) -> Decision {
        approvesCommands && isSandboxProven && !fence.isReview ? .allow : ask(Self.commandQuestion, Visible.text(command))
    }

    /// Also tells the screens that a question is about a command.
    static let commandQuestion = "The agent wants to run a command."
    private static let longestCommand = 32_000, longestReadable = 8000, mostWords = 200

    /// The CLI runs any command in the sandbox without asking, until there is a `$?` in it, because it cannot tell what
    /// that will be. Agents end every other test with one. If all the rest can be read, there is nothing to ask about.
    private func onlyAsksForTheExitCode(_ shell: ShellWords) -> Bool {
        guard shell.hasExitCode, !shell.isUnclear, !shell.commands.isEmpty else { return false }
        guard shell.writes.allSatisfy({ $0 == "/dev/null" || !fence.isReview && write($0) == .allow }) else { return false }
        return shell.commands.allSatisfy { command in
            if command.first == "cd", command.count != 2 || !isInWorktree(command[1]) { return false }
            return command.dropFirst().allSatisfy { if case .deny = read($0) { false } else { true } }
        }
    }

    private func isInWorktree(_ path: String) -> Bool { path.utf8.count <= Self.longestPath && places.worktree.hold(absolute(path).lowercased()) }

    /// Finds a push also where it is wrapped in another command. Errs on the side of no.
    static func publishes(_ command: String, _ shell: ShellWords) -> Bool {
        for words in shell.commands.map(ShellWords.core) {
            guard let program = words.first?.lowercased() else { continue }
            if ["gh", "hub", "glab"].contains(program) { return true }
            if program == "git", words.dropFirst().contains(where: { ["push", "send-pack", "send-email", "credential", "remote-https"].contains($0) }) { return true }
        }
        return namesPush(command) || command.range(of: "api.github.com", options: .caseInsensitive) != nil
    }

    private static let gitHubTools = Set(["gh", "hub", "glab"].map { Array($0.utf8) })
    private static let gitHubVerbs = Set(["pr", "api", "repo", "auth", "release", "workflow", "run", "secret", "issue"].map { Array($0.utf8) })

    /// "git" and later "push" or "send-pack" with no `|`, `;`, `&` or line break in between, whatever else is there. Also "gh pr"
    /// and the like, with nothing but space in between. One pass and no pattern, because a pattern starts again at every "git",
    /// and a long line with many of them would take minutes.
    private static func namesPush(_ command: String) -> Bool {
        var word: [UInt8] = [], previous: [UInt8] = [], hasGit = false
        // The sign before the word, and whether a GitHub tool came before it and then only space
        var before: UInt8 = 0x0A, last: UInt8 = 0x0A, hasTool = false
        for byte in Array(command.utf8) + [0x0A] {
            let small = (65...90).contains(byte) ? byte + 32 : byte
            if (97...122).contains(small) || (48...57).contains(small) || small == 0x5F || small >= 0x80 {
                if word.isEmpty { before = last }
                // Longer than any word that counts
                if word.count < 10 { word.append(small) }
                last = byte
                continue
            }
            last = byte
            let isSpace = byte == 0x20 || (0x09...0x0D).contains(byte)
            if word.isEmpty {
                if !isSpace { hasTool = false }
            } else {
                if hasTool, gitHubVerbs.contains(word) { return true }
                hasTool = isSpace && gitHubTools.contains(word) && " \t\n\r;|&(\"'`".utf8.contains(before)
                if hasGit, word == Array("push".utf8) || word == Array("pack".utf8) && previous == Array("send-".utf8) { return true }
                if word == Array("git".utf8) { hasGit = true }
            }
            if [0x7C, 0x3B, 0x26, 0x0A].contains(byte) { hasGit = false }
            (previous, word) = (word + [byte], [])
        }
        return false
    }

    private static let lookers: Set = [
        "ls", "cat", "head", "tail", "wc", "pwd", "echo", "printf", "true", "false", "which", "type", "file", "stat", "du", "df", "date", "uname", "basename",
        "dirname", "realpath", "readlink", "sort", "uniq", "cut", "tr", "nl", "diff", "cmp", "comm", "column", "grep", "egrep", "fgrep", "rg", "find", "tree", "jq", "test", "[",
    ]
    private static let gitLookers: Set = ["status", "diff", "log", "show", "rev-parse", "ls-files", "ls-tree", "blame", "describe", "merge-base", "shortlog", "cat-file", "grep"]
    /// Options that make one of these write a file or start a program.
    private static let sharp = [
        "-exec", "-execdir", "-ok", "-okdir", "-delete", "-fprint", "-fprint0", "-fprintf", "-fls", "--pre", "--pre-glob", "--hostname-bin", "--output", "--ext-diff",
        "--textconv", "--open-files-in-pager", "-O", "-o", "--compress-program", "-R", "--files0-from", "-f", "--from-file",
    ]

    private func onlyLooks(_ shell: ShellWords) -> Bool {
        guard !shell.isUnclear, !shell.commands.isEmpty, shell.writes.allSatisfy({ $0 == "/dev/null" }) else { return false }
        return shell.commands.allSatisfy { command in
            // Something in front, like NAME=value, can change what a program does
            guard let program = command.first, ShellWords.core(of: command) == command else { return false }
            var words = command.dropFirst()
            // From another folder the paths that follow would mean something else
            if program == "cd" { return words.count == 1 && isInWorktree(words.first!) }
            if program == "git" {
                guard let verb = words.first, Self.gitLookers.contains(verb) else { return false }
                words = words.dropFirst()
            } else if !Self.lookers.contains(program) {
                return false
            }
            return words.allSatisfy { word in
                if Self.sharp.contains(where: { word == $0 || word.hasPrefix($0 + "=") || $0.count == 2 && !program.hasPrefix("find") && word.hasPrefix($0) }) { return false }
                // Every word can be a path. What is not one ends up inside the worktree, which is fine.
                let path = word.hasPrefix("-") ? word.split(separator: "=", maxSplits: 1).dropFirst().first.map(String.init) : word
                return path.map { read($0) == .allow } ?? true
            }
        }
    }
}
