import Foundation

/// Every git call of the app goes through here.
///
/// Files in a ticket's worktree were written by an agent. There are two kinds of call:
/// - `git`: works on commits and branches only and never opens a worktree. It has the user's rights, because
///   it needs the network and the user's signing key.
/// - `inside`: opens files of a worktree, so filters and nested repositories could run something. It is fenced:
///   no network, no logins, writing only to the worktree, its own git folder and the store of objects. Branches, settings and
///   hooks are closed, so whatever runs in there cannot move the base. The app moves branches itself, with `move`.
nonisolated struct GitRepository: Sendable {
    let tools: GitTools
    /// The top folder of the main checkout.
    let root: String
    /// The repository's own folder, usually `.git`, shared by all its worktrees.
    let common: String

    /// A checked worktree of a ticket.
    struct Tree: Sendable {
        var folder: String
        /// Its own folder inside `.git/worktrees`.
        var admin: String
    }

    static func open(_ root: String, with tools: GitTools) async throws -> GitRepository {
        guard let git = tools.git else { throw WorkshopError(message: GitWords.noGit, needsUser: true) }
        let path = realPath(root)
        guard fileType(path) == .typeDirectory else { throw WorkshopError(message: "The project's folder is gone: \(root)") }
        let output = try await Command(tool: git, arguments: safety + ["rev-parse", "--path-format=absolute", "--git-common-dir"], folder: path,
                                       environment: tools.environment, seconds: 20).run()
        guard output.succeeded else { throw GitWords.error(output, doing: "Opening the repository") }
        return GitRepository(tools: tools, root: path, common: realPath(output.text.trimmed))
    }

    /// On every call: no hooks, no watcher programs, no work in submodules, no housekeeping left running.
    static let safety = [
        "core.hooksPath=/dev/null", "core.fsmonitor=false", "core.quotePath=false", "gc.auto=0", "maintenance.auto=false",
        "submodule.recurse=false", "push.recurseSubmodules=no", "fetch.recurseSubmodules=no", "protocol.ext.allow=never",
        "color.ui=false", "log.showSignature=false", "merge.autoStash=false", "worktree.guessRemote=false", "credential.interactive=false",
        "push.followTags=false", "push.pushOption=", "user.useConfigOnly=true",
    ].flatMap { ["-c", $0] }

    // MARK: - Commits and branches

    func git(_ arguments: [String], seconds: Double = 120, keep: Command.Keep = .first(32 << 20), environment extra: [String: String] = [:]) async throws -> Command.Output {
        try await Command(tool: tools.git ?? "/usr/bin/git", arguments: Self.safety + ["--git-dir=\(common)"] + arguments, folder: root,
                          environment: tools.environment.merging(extra) { $1 }, seconds: seconds, keep: keep).run()
    }

    /// The output of a call that has to work.
    func text(_ arguments: [String], doing what: String) async throws -> String {
        let output = try await git(arguments)
        guard output.succeeded else { throw GitWords.error(output, doing: what) }
        return output.text.trimmed
    }

    /// A call to the server. ssh may not ask anything either.
    func network(_ arguments: [String], seconds: Double) async throws -> Command.Output {
        var ssh = tools.environment["GIT_SSH_COMMAND"]
        if ssh == nil { ssh = try await setting("core.sshCommand") }
        return try await git(["-c", "http.lowSpeedLimit=1000", "-c", "http.lowSpeedTime=30"] + arguments, seconds: seconds,
                             environment: ["GIT_SSH_COMMAND": "\(ssh ?? "ssh") -o BatchMode=yes -o ConnectTimeout=15"])
    }

    func setting(_ name: String) async throws -> String? {
        let output = try await git(["config", "--get", name])
        return output.succeeded && !output.text.trimmed.isEmpty ? output.text.trimmed : nil
    }

    func isOn(_ name: String) async throws -> Bool {
        try await git(["config", "--type=bool", "--get", name]).text.trimmed == "true"
    }

    /// The commit a full name such as "refs/heads/main" stands for.
    func commit(_ name: String) async throws -> String? {
        let output = try await git(["rev-parse", "--verify", "--quiet", "--end-of-options", "\(name)^{commit}"])
        return output.succeeded ? output.text.trimmed : nil
    }

    func tree(ofCommit commit: String) async throws -> String {
        try await text(["rev-parse", "--verify", "--end-of-options", "\(commit)^{tree}"], doing: "Reading a commit")
    }

    /// false too when one of them is not here.
    func isAncestor(_ old: String, of new: String) async throws -> Bool {
        try await git(["merge-base", "--is-ancestor", old, new]).code == 0
    }

    /// Moves a branch only if it is still where we saw it. `old` nil makes a new one. A branch that is only a
    /// pointer to another branch is replaced, so the other one never moves.
    func move(_ ref: String, to new: String, from old: String?, because reason: String) async throws {
        let none = String(repeating: "0", count: new.count)
        let output = try await git(["update-ref", "--no-deref", "-m", "jellyworks: \(reason)", ref, new, old ?? none])
        guard output.succeeded else { throw GitWords.error(output, doing: "Moving the branch") }
    }

    /// The common git folder's worktrees: where they are and which branch they have.
    func worktrees() async throws -> [(folder: String, branch: String?)] {
        let output = try await git(["worktree", "list", "--porcelain", "-z"])
        guard output.succeeded else { throw GitWords.error(output, doing: "Listing the worktrees") }
        var found: [(folder: String, branch: String?)] = []
        for line in output.text.split(separator: "\0") {
            if line.hasPrefix("worktree ") {
                found.append((String(line.dropFirst(9)), nil))
            } else if line.hasPrefix("branch "), !found.isEmpty {
                found[found.count - 1].branch = String(line.dropFirst(7))
            }
        }
        return found
    }

    // MARK: - Commits by the app

    /// Writes a commit with the user's own name. It is signed if the user signs commits and that works without
    /// a question.
    func write(tree: String, parents: [String], message: String, environment: [String: String] = [:]) async throws -> String {
        let call = ["commit-tree"] + parents.flatMap { ["-p", $0] } + ["-m", message.replacingOccurrences(of: "\0", with: "")]
        if try await signs() {
            let signed = try await git(call + ["-S", tree], seconds: 20, environment: environment)
            if signed.succeeded { return signed.text.trimmed }
        }
        let output = try await git(call + ["--no-gpg-sign", tree], environment: environment)
        guard output.succeeded else { throw GitWords.error(output, doing: "Making the commit") }
        return output.text.trimmed
    }

    private func signs() async throws -> Bool {
        guard try await isOn("commit.gpgSign") else { return false }
        switch try await setting("gpg.format") ?? "openpgp" {
        case "ssh":
            // Other programs, such as a password manager's, show a window each time. Without a terminal ssh-keygen
            // fails instead of asking.
            let program = try await setting("gpg.ssh.program") ?? "ssh-keygen"
            return program.hasSuffix("ssh-keygen")
        case "openpgp":
            // gpg opens a window for its password by itself, so it is asked first in a way that forbids that.
            var program = try await setting("gpg.openpgp.program")
            if program == nil { program = try await setting("gpg.program") }
            var key = try await setting("user.signingKey")
            if key == nil { key = try await setting("user.email") }
            guard let key else { return false }
            let trial = try await Command(tool: "/usr/bin/env", arguments: [program ?? "gpg", "--batch", "--no-tty", "--pinentry-mode", "error", "-u", key,
                                                                            "--output", "/dev/null", "--yes", "--detach-sign", "/dev/null"],
                                          folder: root, environment: tools.environment, seconds: 10).run()
            return trial.succeeded
        default:
            return false
        }
    }

    // MARK: - Inside a worktree

    var worktreeFolder: String { "\(root)/.jellyworks/worktrees" }

    /// The worktree at a folder, or nil if there is none. Throws if something about it was changed: git would
    /// follow a changed link to another repository, with that one's settings.
    func tree(at folder: String) throws -> Tree? {
        try checkFolders()
        let parent = URL(fileURLWithPath: folder).deletingLastPathComponent().path, name = URL(fileURLWithPath: folder).lastPathComponent
        guard realPath(parent) == worktreeFolder, name != "..", name != "." else {
            throw WorkshopError(message: "This folder is not one of the project's worktrees: \(folder)")
        }
        let path = "\(worktreeFolder)/\(name)"
        guard let type = fileType(path) else { return nil }
        let changed = WorkshopError(message: "The link between \(path) and its repository was changed, so Jellyworks leaves it alone. Look at it yourself, then move it away.")
        guard type == .typeDirectory else { throw changed }
        guard fileType("\(path)/.git") != nil else { return nil }
        guard fileType("\(path)/.git") == .typeRegular, let link = read("\(path)/.git"), link.hasPrefix("gitdir: ") else { throw changed }
        let admin = resolve(String(link.dropFirst(8)), from: path)
        guard fileType(admin) != nil else { return nil }
        guard realPath(admin) == admin, URL(fileURLWithPath: admin).deletingLastPathComponent().path == "\(common)/worktrees",
              let back = read("\(admin)/gitdir"), resolve(back, from: admin) == "\(path)/.git",
              let shared = read("\(admin)/commondir"), resolve(shared, from: admin) == common,
              fileType("\(admin)/index") != .typeSymbolicLink
        else { throw changed }
        return Tree(folder: path, admin: admin)
    }

    /// Making a worktree was cut off, by a power cut for example: only a part of the files is there, and no list of them. Git
    /// itself marks it until it is done. To go on in there would delete everything that is missing.
    func isUnfinished(_ tree: Tree) -> Bool { read("\(tree.admin)/locked")?.contains("initializing") == true }

    /// Git's list of the files. Without it every file would count as deleted.
    func hasIndex(_ tree: Tree) -> Bool { fileType("\(tree.admin)/index") == .typeRegular }

    /// Only for one that is unfinished. Nobody has worked in it yet, and its branch stays. It can hold very many files, so it only
    /// gets another name here and is deleted in the background.
    func removeUnfinished(_ tree: Tree) throws {
        guard isUnfinished(tree) else { return }
        do {
            try FileManager.default.moveItem(atPath: tree.folder, toPath: "\(root)/.jellyworks/\(Self.goingMark)\(UUID().uuidString)")
            try FileManager.default.removeItem(atPath: tree.admin)
        } catch { throw WorkshopError(message: "\(tree.folder) is not complete and could not be removed: \(error.localizedDescription)", needsUser: true) }
    }

    private static let goingMark = "removing-"

    /// Also what is left of the last time, if the app was closed too early.
    func deleteInBackground() {
        let folder = "\(root)/.jellyworks", names = ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).filter { $0.hasPrefix(Self.goingMark) }
        guard !names.isEmpty else { return }
        Task.detached(priority: .utility) { for name in names { try? FileManager.default.removeItem(atPath: "\(folder)/\(name)") } }
    }

    /// When the whole project was moved, a worktree and its repository still know each other by their old places. That is put
    /// right only if both sides name each other, in the same old place, and nothing is there any more.
    func mendLink(at folder: String) async throws {
        let name = URL(fileURLWithPath: folder).lastPathComponent, path = "\(worktreeFolder)/\(name)"
        guard let link = read("\(path)/.git"), link.hasPrefix("gitdir: /") else { return }
        let named = String(link.dropFirst(8)), id = URL(fileURLWithPath: named).lastPathComponent, admin = "\(common)/worktrees/\(id)"
        guard named.hasSuffix("/worktrees/\(id)"), !["", ".", ".."].contains(id), fileType(admin) == .typeDirectory, let back = read("\(admin)/gitdir"), back.hasPrefix("/") else { return }
        if named == admin, back == "\(path)/.git" { return }
        let end = "/.jellyworks/worktrees/\(name)/.git"
        guard back.hasSuffix(end), named == admin || fileType(named) == nil, back == "\(path)/.git" || fileType(back) == nil else { return }
        let old = back.dropLast(end.count)
        guard named == admin || !common.hasPrefix(root + "/") || named == old + admin.dropFirst(root.count) else { return }
        let output = try await git(["worktree", "repair", path])
        guard output.succeeded else { throw GitWords.error(output, doing: "Finding the ticket's folder after the move") }
    }

    /// `.jellyworks` could have come with the repository as a link to somewhere else.
    func checkFolders() throws {
        for folder in ["\(root)/.jellyworks", worktreeFolder] {
            guard let type = fileType(folder) else { continue }
            guard type == .typeDirectory else {
                throw WorkshopError(message: "\(folder) is not a normal folder, so Jellyworks does not work in it. Move it away and try again.")
            }
        }
    }

    private func read(_ path: String) -> String? {
        guard fileType(path) == .typeRegular else { return nil }
        return (try? String(contentsOfFile: path, encoding: .utf8))?.trimmingCharacters(in: .newlines)
    }

    private func resolve(_ path: String, from folder: String) -> String {
        let full = URL(fileURLWithPath: path, relativeTo: URL(fileURLWithPath: folder, isDirectory: true)).standardizedFileURL.path
        // The last part may be a file that is checked for being a link itself, so only its folder is followed.
        let url = URL(fileURLWithPath: full)
        return "\(realPath(url.deletingLastPathComponent().path))/\(url.lastPathComponent)"
    }

    func inside(_ tree: Tree, _ arguments: [String], seconds: Double = 120, keep: Command.Keep = .first(32 << 20),
                environment extra: [String: String] = [:]) async throws -> Command.Output {
        try await fenced(["--git-dir=\(tree.admin)", "--work-tree=\(tree.folder)"] + arguments, in: tree.folder, opening: [tree.admin], seconds: seconds, keep: keep,
                         environment: extra.merging(["GIT_COMMON_DIR": common]) { $1 })
    }

    /// Any git call that may start a filter or merge program that the project brought along. Such a program is found through the
    /// worktree, so an agent can have written it. Everything in the repository's own folder is closed for it except the store of
    /// objects, what large file tools keep next to that, and `opening`.
    func fenced(_ arguments: [String], in folder: String, opening: [String] = [], seconds: Double = 120, keep: Command.Keep = .first(32 << 20),
                environment extra: [String: String] = [:]) async throws -> Command.Output {
        let scratch = try Scratch()
        defer { scratch.remove() }
        var environment = LoginNames.without(tools.environment).merging(extra) { $1 }
        environment["TMPDIR"] = scratch.path
        let fence = ProcessFence(writable: [folder, scratch.path], protected: Array(Set(["\(folder)/.git", common])),
                                 reopened: ["objects", "lfs", "annex"].map { "\(common)/\($0)" } + opening,
                                 readable: [root] + (try await settingsFiles()),
                                 homes: [tools.home, NSHomeDirectory()])
        // Leftovers of a filter could go on writing after the call.
        return try await fence.wrap(Command(tool: tools.git ?? "/usr/bin/git", arguments: Self.safety + arguments, folder: folder, environment: environment,
                                            seconds: seconds, keep: keep, endsLeftovers: true)).run()
    }

    /// The user's git settings can lie anywhere in the home folder, and git stops if it may not read them.
    private func settingsFiles() async throws -> [String] {
        let output = try await git(["config", "--list", "--show-origin", "-z"])
        var files: Set<String> = []
        let parts = output.text.split(separator: "\0", omittingEmptySubsequences: false)
        for (origin, entry) in zip(parts, parts.dropFirst()) where origin.hasPrefix("file:/") {
            files.insert(String(origin.dropFirst(5)))
            let pair = entry.split(separator: "\n", maxSplits: 1)
            if pair.count == 2, ["core.excludesfile", "core.attributesfile"].contains(pair[0]) {
                files.insert(pair[1].hasPrefix("~/") ? "\(tools.home)/\(pair[1].dropFirst(2))" : String(pair[1]))
            }
        }
        return files.sorted()
    }

    /// Commits hold the attributes too, and an agent could mark a file as binary to hide it from its reviewer.
    /// So the ones from before the change count.
    func diff(_ arguments: [String], from base: String, to tip: String, keep: Command.Keep = .first(32 << 20)) async throws -> Command.Output {
        try await git(["-c", "diff.submodule=short", "diff", "--no-ext-diff", "--no-textconv", "--no-color", "--src-prefix=a/", "--dst-prefix=b/"]
            + arguments + ["--end-of-options", base, tip, "--"], keep: keep, environment: ["GIT_ATTR_SOURCE": base])
    }
}

/// A folder in the user's temporary folder that is gone afterwards. Nobody else can look into it.
nonisolated struct Scratch: Sendable {
    let path: String

    init() throws {
        var pattern = Array("\(ProcessFence.temporary)/jellyworks-XXXXXXXX".utf8CString)
        guard mkdtemp(&pattern) != nil else { throw WorkshopError(message: "There is no room for temporary files.") }
        path = pattern.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
    }

    func remove() { try? FileManager.default.removeItem(atPath: path) }
}

nonisolated extension String {
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
