import Foundation

/// The app's hands in git and on GitHub. Agents never get to it.
///
/// What it never does: push the base or any branch that is not a ticket's, push with force, change the main
/// checkout's branch, or merge without a permit.
final class GitWorkshop: Workshop {
    private let tools: () -> GitTools
    private let checkMinutes: Double
    /// One change at a time to a repository's worktrees and its base.
    private var lines: [String: Task<Void, Never>] = [:]
    /// The commit each branch had when the app last looked at it. What was reviewed is what gets pushed.
    private var known: [String: String] = [:]
    /// When a server could not be reached, so ten tickets do not wait for it ten times.
    var unreachable: [String: Date] = [:]
    /// Wait until everything is gone that a crash of the app left running.
    private let sweeps: Bool

    /// The app's own.
    convenience init() { self.init(sweeps: true) }

    init(tools: @autoclosure @escaping () -> GitTools = .find(), checkMinutes: Double = 15, sweeps: Bool = false) {
        self.tools = tools
        self.checkMinutes = checkMinutes
        self.sweeps = sweeps
    }

    private func open(_ project: Project) async throws -> GitRepository {
        if sweeps { await RunFolder.sweepOnce() }
        return try await .open(project.root.path, with: tools())
    }

    /// `<root>/.jellyworks/worktrees/<name>` says which project a worktree belongs to.
    func open(_ place: Workplace) async throws -> (GitRepository, GitRepository.Tree) {
        let folder = realPath(place.folder.path)
        guard let end = folder.range(of: "/.jellyworks/worktrees/", options: .backwards)?.lowerBound else {
            throw WorkshopError(message: "This folder is not one of the project's worktrees: \(folder)")
        }
        if sweeps { await RunFolder.sweepOnce() }
        let repository = try await GitRepository.open(String(folder[..<end]), with: tools())
        guard GitNames.isTicketBranch(place.branch) else { throw WorkshopError(message: "\(place.branch) is not a ticket's branch.") }
        try await repository.mendLink(at: place.folder.path)
        guard let tree = try repository.tree(at: place.folder.path) else {
            throw WorkshopError(message: "The ticket's folder is gone or is no worktree any more: \(folder)")
        }
        return (repository, tree)
    }

    private func key(_ repository: GitRepository, _ branch: String) -> String { "\(repository.common)\n\(branch)" }

    func tip(of branch: String, in repository: GitRepository) async throws -> String {
        guard let tip = try await repository.commit("refs/heads/\(branch)") else { throw WorkshopError(message: "The branch \(branch) is gone.") }
        return tip
    }

    func inLine<T: Sendable>(_ repository: GitRepository, _ work: @escaping () async throws -> T) async throws -> T {
        let before = lines[repository.common]
        let task = Task {
            await before?.value
            try Task.checkCancellation()
            return try await work()
        }
        lines[repository.common] = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    /// For work that must not stop half way. It goes on when nobody waits for it any more.
    func toTheEnd<T: Sendable>(_ work: @escaping () async throws -> T) async throws -> T { try await Task { try await work() }.value }

    // MARK: - A place to work

    /// Can be broken off while it waits for the server.
    func prepare(_ project: Project, branch: String, folderName: String) async throws -> Workplace {
        let repository = try await open(project), branch = GitNames.branch(branch), name = GitNames.slug(folderName)
        let place = try await inLine(repository) {
            try repository.checkFolders()
            await self.fetch(project, repository, branch: branch)
            try Task.checkCancellation()
            return try await self.toTheEnd { try await self.makePlace(project, repository, branch, name) }
        }
        try await getReady(project, place, repository)
        return place
    }

    private func makePlace(_ project: Project, _ repository: GitRepository, _ branch: String, _ name: String) async throws -> Workplace {
        let base = try await newestBase(of: project, repository)
        let folder = "\(repository.worktreeFolder)/\(name)"
        let existing = try await repository.commit("refs/heads/\(branch)")
        await CheckFolder.forgetOld(in: repository)
        try await repository.mendLink(at: folder)
        if let half = try repository.tree(at: folder) { try repository.removeUnfinished(half) }
        repository.deleteInBackground()

        if try repository.tree(at: folder) == nil {
            if fileType(folder) != nil {
                let content = try? FileManager.default.contentsOfDirectory(atPath: folder)
                guard content == [] else {
                    throw WorkshopError(message: "\(folder) is in the way and is not a worktree of this project. Move it away, then try again.")
                }
            }
            try FolderInspector.exclude([".jellyworks/"], in: repository.common)
            try FileManager.default.createDirectory(atPath: repository.worktreeFolder, withIntermediateDirectories: true)
            if let taken = try await repository.worktrees().first(where: { $0.branch == "refs/heads/\(branch)" && $0.folder != folder && fileType($0.folder) != nil }) {
                throw WorkshopError(message: "\(branch) is checked out in \(taken.folder). Switch that folder to another branch, then try again.")
            }
            // -f only lets git take over the entry of a worktree whose folder was deleted. Twice, because it can still be marked as half made.
            let output = if existing == nil {
                // The user's own commit, so filters such as Git LFS may use the network as in the terminal.
                try await repository.git(["worktree", "add", "-f", "-f", "--quiet", "--no-track", "-b", branch, folder, base], seconds: 900)
            } else {
                try await checkOutAgain(branch, in: folder, repository)
            }
            guard output.succeeded else { throw GitWords.error(output, doing: "Making the ticket's folder") }
            guard let tree = try repository.tree(at: folder) else { throw WorkshopError(message: "The ticket's folder could not be made.") }
            // Everything in it comes from the base, so the project's own setup may run in there like in the main checkout
            var isPlain = true
            if let existing { isPlain = try await repository.isAncestor(existing, of: base) }
            if hasSetup(project), isPlain {
                FileManager.default.createFile(atPath: "\(tree.admin)/\(Self.newMark)", contents: nil)
            }
        } else if existing == nil {
            throw WorkshopError(message: "\(folder) already belongs to another branch. Move it away, then try again.")
        } else if let other = try await repository.worktrees().first(where: { $0.folder == folder })?.branch,
                  other.hasPrefix("refs/heads/\(GitNames.prefix)"), other != "refs/heads/\(branch)" {
            throw WorkshopError(message: "\(folder) belongs to \(other.dropFirst(11)). Move it away, then try again.")
        }

        // A branch that carries on keeps the commit it started from, also when the base has moved.
        var start = base
        if existing != nil, let tree = try repository.tree(at: folder) {
            guard repository.hasIndex(tree) else { throw Self.incomplete(tree) }
            try await CheckFolder(repository: repository, tree: tree, branch: branch).putBack()
            try await takeOver(project, repository, tree, branch)
            // In the middle of being brought up to date, its files already have what is in the newer base
            let incoming = OpenMerge(repository: repository, tree: tree).incoming
            start = try await self.start([try await tip(of: branch, in: repository), incoming].compactMap(\.self), base, repository)
        }
        return Workplace(folder: URL(fileURLWithPath: folder, isDirectory: true), branch: branch, baseCommit: start)
    }

    /// The branch has files in it that an agent wrote, so they are written inside the fence. Making the entry for the folder needs
    /// more rights and runs nothing. Until both are done it carries git's own mark for a half made one, see `isUnfinished`.
    private func checkOutAgain(_ branch: String, in folder: String, _ repository: GitRepository) async throws -> Command.Output {
        let made = try await repository.git(["worktree", "add", "-f", "-f", "--quiet", "--no-checkout", "--lock", "--reason", "initializing", folder, branch], seconds: 120)
        guard made.succeeded, let tree = try repository.tree(at: folder) else { return made }
        let filled = try await repository.inside(tree, ["read-tree", "--reset", "-u", "HEAD"], seconds: 900)
        if filled.succeeded { try? FileManager.default.removeItem(atPath: "\(tree.admin)/locked") }
        return filled
    }

    private static func incomplete(_ tree: GitRepository.Tree) -> WorkshopError {
        WorkshopError(message: "\(tree.folder) is not complete: git's list of its files is missing. Save what you need from it, move it away, then try again.", needsUser: true)
    }

    /// The newest commit of the base that is in all of these.
    func start(_ commits: [String], _ base: String, _ repository: GitRepository) async throws -> String {
        var newest: String?
        for commit in commits {
            let shared = try await repository.git(["merge-base", base, commit])
            guard shared.succeeded else { continue }
            let found = shared.text.trimmed
            if let known = newest, try await !repository.isAncestor(known, of: found) { continue }
            newest = found
        }
        return newest ?? base
    }

    /// Somebody added commits to the ticket's branch on GitHub, for example a formatter. The next agent goes on from there. If
    /// that does not fit without a merge, it is left for `bringUpToDate`.
    private func takeOver(_ project: Project, _ repository: GitRepository, _ tree: GitRepository.Tree, _ branch: String) async throws {
        guard let there = try await onServer(project, branch, repository), OpenMerge(repository: repository, tree: tree).incoming == nil else { return }
        let here = try await tip(of: branch, in: repository)
        guard there != here, try await repository.isAncestor(here, of: there), try await leftovers(tree, repository).isEmpty,
              try await repository.inside(tree, ["symbolic-ref", "--quiet", "HEAD"]).text.trimmed == "refs/heads/\(branch)" else { return }
        // Git refuses if anything in the folder would be lost. The branch follows when the files are there.
        _ = try await repository.inside(tree, ["update-index", "-q", "--refresh"], seconds: 600)
        let output = try await repository.inside(tree, ["read-tree", "-m", "-u", here, there], seconds: 600)
        guard output.succeeded else { return }
        try await repository.move("refs/heads/\(branch)", to: there, from: here, because: "commits from GitHub")
        known[key(repository, branch)] = there
    }

    /// The newest commit of the ticket's branch on GitHub, as of the last fetch or push.
    func onServer(_ project: Project, _ branch: String, _ repository: GitRepository) async throws -> String? {
        guard project.gitHub != nil, let remote = project.remote else { return nil }
        return try await repository.commit("refs/remotes/\(remote)/\(branch)")
    }

    // MARK: - The project's own setup

    /// Marks a new copy that the setup command has not finished in. It is gone before any agent gets there.
    private static let newMark = "jellyworks-new"

    private func hasSetup(_ project: Project) -> Bool { project.setupCommand?.trimmed.isEmpty == false }

    /// Runs with the user's rights and logins, as when the user types it in the main checkout, because packages can come from a
    /// private place. That is fine only because no agent has changed anything in there yet.
    private func getReady(_ project: Project, _ place: Workplace, _ repository: GitRepository) async throws {
        guard let tree = try repository.tree(at: place.folder.path), fileType("\(tree.admin)/\(Self.newMark)") != nil else { return }
        if let line = project.setupCommand?.trimmed, !line.isEmpty {
            // Says which process belongs to it, so that the next start can end it after a crash
            let files = try RunFolder()
            defer { files.remove() }
            let path = await repository.tools.shellPath() ?? repository.tools.environment["PATH"] ?? "/usr/bin:/bin"
            let output = try await Command(tool: "/bin/zsh", arguments: ["-lc", "PATH=\"$2\"\neval \"$1\"", "zsh", line, path], folder: tree.folder, environment: repository.tools.environment,
                                           seconds: checkMinutes * 60, keep: .last(256 << 10), joinsErrors: true, endsLeftovers: true, onStart: { files.note($0) }).run()
            guard output.succeeded else {
                let why = output.timedOut ? "It took more than \(Int(checkMinutes.rounded(.up))) minutes." : GitWords.tail(output.text, lines: 12, characters: 1200)
                throw WorkshopError(message: "\(line) did not work in the new copy of the project. \(why)", needsUser: true)
            }
            // An installer likes to write its lock file in its own way. That is nobody's change, so it does not belong into a pull
            // request, and it would hide that an agent did nothing. New files stay.
            let clean = try await repository.inside(tree, ["read-tree", "--reset", "-u", "HEAD"], seconds: 600)
            guard clean.succeeded else { throw GitWords.error(clean, doing: "Tidying up after \(line)") }
        }
        try? FileManager.default.removeItem(atPath: "\(tree.admin)/\(Self.newMark)")
    }

    // MARK: - The base

    /// Offline is fine: work then starts from the base as it was last seen. With `branch` the ticket's own branch comes too.
    func fetch(_ project: Project, _ repository: GitRepository, branch: String) async {
        guard let remote = project.remote, !remote.hasPrefix("-") else { return }
        if let last = unreachable[repository.common], -last.timeIntervalSinceNow < 60 { return }
        // With the star it is no mistake that the branch is not there yet
        let own = project.gitHub == nil ? [] : ["+refs/heads/\(branch)*:refs/remotes/\(remote)/\(branch)*"]
        let output = try? await repository.network(["fetch", "--quiet", "--no-tags", "--no-prune", "--no-write-fetch-head", "--no-recurse-submodules", remote,
                                                    "+refs/heads/\(project.baseBranch):refs/remotes/\(remote)/\(project.baseBranch)"] + own, seconds: 90)
        // Broken off says nothing about the server
        if output == nil, Task.isCancelled { return }
        unreachable[repository.common] = output?.succeeded == true ? nil : Date()
    }

    /// Pull requests go to the server's base. Without GitHub tickets are merged on this Mac, so the local base
    /// counts, unless the server's is simply newer.
    func newestBase(of project: Project, _ repository: GitRepository) async throws -> String {
        let local = try await repository.commit("refs/heads/\(project.baseBranch)")
        var server: String?
        if let remote = project.remote { server = try await repository.commit("refs/remotes/\(remote)/\(project.baseBranch)") }
        if let server {
            guard project.gitHub == nil, let local, try await !repository.isAncestor(local, of: server) else { return server }
            return local
        }
        if let local { return local }
        let any = try await repository.git(["rev-list", "--all", "--max-count=1"])
        throw WorkshopError(message: any.text.trimmed.isEmpty ? GitWords.noCommits
            : "The branch \(project.baseBranch) does not exist. Choose another base branch in the project's settings.")
    }

    // MARK: - What changed

    /// Counts everything in the worktree, committed or not. Safe while an agent works there: it uses a copy of the index.
    func size(of place: Workplace) async throws -> DiffSize {
        let (repository, tree) = try await open(place)
        let scratch = try Scratch()
        defer { scratch.remove() }
        // In git's own folder, because the fence lets git write there anyway.
        let index = "\(tree.admin)/jellyworks-\(URL(fileURLWithPath: scratch.path).lastPathComponent)"
        defer {
            try? FileManager.default.removeItem(atPath: index)
            try? FileManager.default.removeItem(atPath: "\(index).lock")
        }
        try? FileManager.default.copyItem(atPath: "\(tree.admin)/index", toPath: index)
        let extra = ["GIT_INDEX_FILE": index]
        // New files are only named, not stored, so counting leaves nothing behind.
        _ = try await repository.inside(tree, ["add", "--intent-to-add", "--ignore-errors"] + CheckFolder(repository: repository, tree: tree, branch: place.branch).all, environment: extra)
        let output = try await repository.inside(tree, ["diff", "--no-ext-diff", "--no-textconv", "--ignore-submodules=dirty", "--numstat", "-z", "--end-of-options", place.baseCommit, "--"], environment: extra)
        guard output.succeeded else { throw GitWords.error(output, doing: "Counting the changes") }
        return Self.count(output.text)
    }

    /// "12\t3\tname" for each file. A renamed file has an empty name, followed by the old and the new one.
    static func count(_ numstat: String) -> DiffSize {
        var size = DiffSize()
        for part in numstat.split(separator: "\0") {
            let fields = part.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, fields[0] == "-" || Int(fields[0]) != nil, fields[1] == "-" || Int(fields[1]) != nil else { continue }
            size.files += 1
            size.additions += Int(fields[0]) ?? 0
            size.deletions += Int(fields[1]) ?? 0
        }
        return size
    }

    /// The commits of the branch, so exactly what will be pushed. Call `commit` first.
    func diff(of place: Workplace, limit: Int) async throws -> String {
        let (repository, _) = try await open(place)
        let head = try await tip(of: place.branch, in: repository)
        // One character has at most four bytes, so this always holds enough to fill the limit.
        let output = try await repository.diff(["--stat=160", "--patch"], from: place.baseCommit, to: head, keep: .first(max(0, limit) * 4 + 4))
        guard output.succeeded else { throw GitWords.error(output, doing: "Reading the change") }
        if !output.wasCut, output.text.count <= limit { return output.text }
        let note = "\n\n[Cut off here. The list at the top names every file. Read the rest in the worktree.]"
        return limit > note.count ? output.text.prefix(limit - note.count) + note : String(output.text.prefix(max(0, limit)))
    }

    func commit(_ place: Workplace, message: String, settled: Bool) async throws -> String? {
        let (repository, tree) = try await open(place)
        guard repository.hasIndex(tree), !repository.isUnfinished(tree) else { throw Self.incomplete(tree) }
        try await CheckFolder(repository: repository, tree: tree, branch: place.branch).putBack()
        return try await commit(place, repository, tree, message: message, settled: settled)
    }

    /// Without `adding` only what git merged itself gets in, and not what somebody may have written to the folder meanwhile.
    func commit(_ place: Workplace, _ repository: GitRepository, _ tree: GitRepository.Tree, message: String, adding: Bool = true, settled: Bool = true) async throws -> String? {
        let old = try await tip(of: place.branch, in: repository)
        let merge = OpenMerge(repository: repository, tree: tree), incoming = merge.incoming
        if incoming != nil, adding {
            // Before anything is added, because git takes an added file for a solved one
            let left = settled ? try await merge.unresolved() : try await merge.unmerged()
            guard left.isEmpty else { throw UnresolvedConflicts(files: left) }
        }
        if adding { try await add(CheckFolder(repository: repository, tree: tree, branch: place.branch)) }

        let staged = try await repository.inside(tree, ["diff", "--cached", "--no-ext-diff", "--no-renames", "--raw", "-z", "--end-of-options", incoming ?? old, "--"])
        guard staged.succeeded else { throw GitWords.error(staged, doing: "Reading the changes") }
        // ":000000 160000 ..." is a folder that became a repository of its own. Git would only store its number.
        let parts = staged.text.split(separator: "\0")
        if let nested = zip(parts, parts.dropFirst()).first(where: { $0.0.hasPrefix(":") && !$0.0.hasPrefix(":160000 ") && $0.0.dropFirst(8).hasPrefix("160000 ") }) {
            _ = try await repository.inside(tree, ["rm", "--cached", "--quiet", "-f", "--", String(nested.1)])
            throw WorkshopError(message: "\(nested.1) is a git repository of its own, so its files cannot be committed. Remove the .git folder in it.")
        }

        let written = try await repository.inside(tree, ["write-tree"])
        guard written.succeeded else { throw GitWords.error(written, doing: "Making the commit") }
        let files = written.text.trimmed
        var head = old, parents = [old]
        // Not if the app was closed right after the merge got its commit
        if let incoming, try await !repository.isAncestor(incoming, of: old) { parents.append(incoming) }
        let before = try await repository.tree(ofCommit: old)
        if parents.count > 1 || files != before {
            let words = parents.count > 1 ? merge.message : message.trimmed.isEmpty ? "Work on \(place.branch.dropFirst(GitNames.prefix.count))" : message.trimmed
            head = try await repository.write(tree: files, parents: parents, message: words)
            try await repository.move("refs/heads/\(place.branch)", to: head, from: old, because: "commit")
        }
        // An agent may have switched the worktree to another branch. Its files are what counts, and they are saved now.
        _ = try await repository.inside(tree, ["symbolic-ref", "HEAD", "refs/heads/\(place.branch)"])
        if incoming != nil { try await merge.forget() }
        known[key(repository, place.branch)] = head
        return try await files == repository.tree(ofCommit: place.baseCommit) ? nil : head
    }

    /// An agent that was ended in the middle of a git call leaves its lock behind.
    private func add(_ folder: CheckFolder) async throws {
        let lock = "\(folder.tree.admin)/index.lock"
        for _ in 0..<10 where fileType(lock) != nil {
            let changed = (try? FileManager.default.attributesOfItem(atPath: lock))?[.modificationDate] as? Date
            if let changed, -changed.timeIntervalSinceNow > 3 { try? FileManager.default.removeItem(atPath: lock) } else { try await Task.sleep(for: .milliseconds(500)) }
        }
        let output = try await folder.repository.inside(folder.tree, ["-c", "advice.addEmbeddedRepo=false", "add", "--all"] + folder.all, seconds: 600)
        guard output.succeeded else { throw GitWords.error(output, doing: "Collecting the changes") }
    }

    // MARK: - The project's own check

    func check(_ project: Project, _ place: Workplace) async throws -> CheckResult { try await check(project, place, showing: nil) }

    func checkWithoutChange(_ project: Project, _ place: Workplace) async throws -> CheckResult? {
        let (repository, _) = try await open(place)
        let changed = try await repository.git(["diff", "--name-only", "-z", "--no-renames", "--no-ext-diff", "--end-of-options", place.baseCommit, "refs/heads/\(place.branch)", "--"])
        guard changed.succeeded else { throw GitWords.error(changed, doing: "Reading the change") }
        // What the agent installed for them stays installed, so the old files would fail with the new packages
        if changed.text.split(separator: "\0").contains(where: { PackageFiles.contains(String($0)) }) { return nil }
        return try await check(project, place, showing: place.baseCommit)
    }

    private func check(_ project: Project, _ place: Workplace, showing commit: String?) async throws -> CheckResult {
        guard let line = project.checkCommand?.trimmed, !line.isEmpty else { return CheckResult(passed: true, tail: "") }
        let (repository, tree) = try await open(place)
        guard repository.root == realPath(project.root.path) else { throw WorkshopError(message: "This ticket belongs to another project.") }
        if let problem = RemoteLogin.problem(in: repository.common) { throw problem }
        let folder = CheckFolder(repository: repository, tree: tree, branch: place.branch)
        try await toTheEnd {
            try await folder.putBack()
            try await folder.begin(showing: commit)
        }
        // Whatever happens to the check, the folder is put in order, also when nobody waits for it any more
        let run: Result<Command.Output, any Error>
        do { run = .success(try await runCheck(line, repository, tree, allowsLocalServers: project.allowsLocalServers != false)) } catch { run = .failure(error) }
        try await toTheEnd { try await folder.putBack() }
        let output = try run.get()

        var tail = GitWords.tail(output.text)
        if output.timedOut { tail += "\nStopped after \(Int(checkMinutes.rounded(.up))) minutes." }
        if !output.succeeded, tail.isEmpty { tail = "\(line) ended with code \(output.code) and said nothing." }
        return CheckResult(passed: output.succeeded, tail: tail.trimmed, setAside: folder.takeAside())
    }

    private func runCheck(_ line: String, _ repository: GitRepository, _ tree: GitRepository.Tree, allowsLocalServers: Bool) async throws -> Command.Output {
        // Says which process belongs to it, so that the next start can end it after a crash
        let files = try RunFolder()
        defer { files.remove() }
        // Shared by the project's own checks only. The usual caches feed the user's other projects.
        let cache = "\(repository.root)/.jellyworks/cache"
        do { try FileManager.default.createDirectory(atPath: cache, withIntermediateDirectories: true) } catch {
            throw WorkshopError(message: "\(cache) could not be made.")
        }
        guard fileType(cache) == .typeDirectory else { throw WorkshopError(message: "\(cache) is not a normal folder. Move it away and try again.") }
        let fence = ProcessFence(writable: [tree.folder, cache, files.temporary], protected: ["\(tree.folder)/.git"], kept: [files.temporary], readable: [repository.root], guarded: [repository.root],
                                 allowsLocalhost: allowsLocalServers, allowsSharedTemporary: true, homes: [repository.tools.home, NSHomeDirectory()])
        var environment = LoginNames.without(repository.tools.environment).filter { !$0.key.hasPrefix("GIT_") }
        environment.merge([
            "TMPDIR": files.temporary + "/", "CI": "1", "CARGO_NET_OFFLINE": "true", "GOCACHE": "\(cache)/go", "UV_CACHE_DIR": "\(cache)/uv",
            "CLANG_MODULE_CACHE_PATH": "\(cache)/clang", "SWIFTPM_MODULECACHE_OVERRIDE": "\(cache)/clang", "npm_config_userconfig": "/dev/null",
            "npm_config_update_notifier": "false", "GIT_TERMINAL_PROMPT": "0",
        ]) { $1 }
        // Tools the main checkout has installed are found from here too. pnpm would only look in the worktree.
        let path = await repository.tools.shellPath() ?? repository.tools.environment["PATH"] ?? "/usr/bin:/bin"
        let script = "\(LoginNames.shellPrelude)\nPATH=\"$3:$2/node_modules/.bin\"\neval \"$1\""
        return try await fence.wrap(Command(tool: "/bin/zsh", arguments: ["-lc", script, "zsh", line, repository.root, path], folder: tree.folder,
                                            environment: environment, seconds: checkMinutes * 60, keep: .last(256 << 10), joinsErrors: true, endsLeftovers: true,
                                            ownFolder: files.path, onStart: { files.note($0) })).run()
    }

    /// Files in the worktree that are not committed and not ignored, apart from what a check left there and git cannot take.
    private func leftovers(_ tree: GitRepository.Tree, _ repository: GitRepository) async throws -> [String] {
        let output = try await repository.inside(tree, ["status", "--porcelain", "-z", "--no-renames", "--untracked-files=all"])
        guard output.succeeded else { throw GitWords.error(output, doing: "Looking for unsaved changes") }
        let stuck = Set(CheckFolder(repository: repository, tree: tree, branch: "").stuck)
        return output.text.split(separator: "\0").map { String($0.dropFirst(3)) }.filter { name in
            // Git names a folder in which nothing is known as a whole
            !stuck.contains(name.hasSuffix("/") ? String(name.dropLast()) : name)
        }
    }

    // MARK: - Pull requests

    func publish(_ project: Project, _ place: Workplace, title: String, body: String, reviewed: String?, allowing: String?, knowsOpenBase: Bool) async throws -> PullRequest {
        guard let gitHub = project.gitHub, let remote = project.remote, !remote.hasPrefix("-") else {
            throw WorkshopError(message: "This project is not on GitHub, so there is no pull request to open.")
        }
        guard GitNames.isTicketBranch(place.branch), place.branch != project.baseBranch else {
            throw WorkshopError(message: "Jellyworks only pushes branches that start with \(GitNames.prefix).")
        }
        let repository = try await open(project)
        let head = try await tip(of: place.branch, in: repository)
        // The engine's word counts, because it is saved with the ticket. The workshop itself forgets everything with a quit.
        if let seen = reviewed ?? known[key(repository, place.branch)], seen != head {
            throw WorkshopError(message: "\(place.branch) changed after Jellyworks committed it, so it was not pushed. Send the ticket back to have it checked again.", needsUser: true)
        }
        guard try await repository.tree(ofCommit: head) != repository.tree(ofCommit: place.baseCommit) else {
            throw WorkshopError(message: "There is no change to open a pull request for.")
        }
        // The server would run these at once, before anybody has seen the pull request
        if let starts = try await ServerFiles.changed(from: place.baseCommit, to: head, in: repository), starts.mark != allowing { throw starts }
        let gh = GitHubCLI(tools: repository.tools, repository: gitHub)
        if !knowsOpenBase, let open = try await ServerFiles.openBase(project.baseBranch, for: head, in: repository, gh) { throw open }
        try await push(head, as: place.branch, to: remote, gitHub, repository)

        let body = GitWords.withoutOrders(body)
        let title = String((title.split(whereSeparator: \.isNewline).first.map(String.init) ?? "").trimmed.prefix(240))
        let words = title.isEmpty ? place.branch : title
        let number: Int
        if let open = try await gh.openPullRequest(branch: place.branch) {
            number = open.number
            // The commits are on GitHub already. Old words are no reason to stop the ticket.
            if open.title != words || open.body?.trimmed != body.trimmed { try? await gh.describe(number, title: words, body: body) }
        } else {
            number = try await gh.create(branch: place.branch, base: project.baseBranch, title: words, body: body)
        }
        // GitHub needs a moment to notice a push.
        var answer = try await gh.pullRequest(number)
        for _ in 0..<4 where answer.headRefOid != head {
            try await Task.sleep(for: .milliseconds(700))
            answer = try await gh.pullRequest(number)
        }
        var pullRequest = answer.pullRequest
        if pullRequest.head != head {
            // The push went through, so this is what the branch has. The checks it named were of the old commit.
            pullRequest.head = head
            pullRequest.checks = .none
        }
        return pullRequest
    }

    private func push(_ head: String, as branch: String, to remote: String, _ gitHub: String, _ repository: GitRepository) async throws {
        // One remote can push to several places, or to another one than it fetches from.
        let addresses = try await repository.text(["remote", "get-url", "--push", "--all", remote], doing: "Finding the remote").split(separator: "\n").map(String.init)
        for address in addresses {
            guard await FolderInspector.gitHub(of: address, tools: repository.tools)?.lowercased() == gitHub.lowercased() else {
                throw WorkshopError(message: "The remote \(remote) pushes to \(GitWords.hidingLogins(address)), not to \(gitHub). Nothing was pushed.")
            }
        }
        guard !addresses.isEmpty else { throw WorkshopError(message: "The remote \(remote) has no address.") }

        let ref = "refs/heads/\(branch)"
        let listed = try await repository.network(["ls-remote", remote, ref], seconds: 60)
        guard listed.succeeded else { throw GitWords.error(listed, doing: "Asking GitHub about the branch") }
        let there = listed.text.split(separator: "\n").first { $0.hasSuffix("\t\(ref)") }?.split(separator: "\t").first.map(String.init)
        if there == head { return }
        if let there, try await !repository.isAncestor(there, of: head) { throw MissingCommits(branch: branch) }
        try await pushLargeFiles(branch, to: remote, repository)
        // The commit is named itself, so what was reviewed is what arrives, whatever happens to the branch now.
        // Without a "+" and without --force the server only ever moves a branch forward.
        let output = try await repository.network(["push", "--porcelain", "--no-follow-tags", "--no-signed", "--recurse-submodules=no", "--no-verify", remote, "\(head):\(ref)"], seconds: 600)
        guard output.succeeded else {
            let refused = output.errors.split(separator: "\n").filter { $0.hasPrefix("remote: ") }.joined(separator: "\n")
            if output.text.contains("[remote rejected]"), !refused.isEmpty { throw WorkshopError(message: "GitHub refused the push: \(GitWords.short(refused))") }
            throw GitWords.error(output, doing: "Pushing \(branch)")
        }
    }

    /// Git LFS sends its files from a hook, and hooks are off. It reads its settings from the main checkout here,
    /// not from a file in the worktree, which could name another server.
    private func pushLargeFiles(_ branch: String, to remote: String, _ repository: GitRepository) async throws {
        guard try await repository.setting("filter.lfs.clean") != nil, fileType("\(repository.common)/lfs") != nil else { return }
        let output = try await repository.network(["lfs", "push", remote, "refs/heads/\(branch)"], seconds: 1800)
        guard output.succeeded else { throw GitWords.error(output, doing: "Sending large files") }
    }

    func refresh(_ project: Project, _ pullRequest: PullRequest) async throws -> PullRequest {
        guard let gitHub = project.gitHub else { throw WorkshopError(message: "This project is not on GitHub.") }
        return try await GitHubCLI(tools: tools(), repository: gitHub).pullRequest(pullRequest.number).pullRequest
    }

    // MARK: - Merging

    /// The only way anything is merged. The permit is used up by it.
    func merge(_ project: Project, with permit: consuming MergePermit) async throws {
        let request = permit.request, method = permit.method
        guard GitNames.isTicketBranch(request.branch), request.base == project.baseBranch, request.branch != request.base else {
            throw WorkshopError(message: "This is not a ticket's branch, so Jellyworks does not merge it.")
        }
        if let pullRequest = request.pullRequest {
            guard let gitHub = project.gitHub else { throw WorkshopError(message: "This project is not on GitHub.") }
            guard pullRequest.head == request.head else { throw Self.movedOn(request.branch) }
            try await merge(pullRequest.number, request, method, GitHubCLI(tools: tools(), repository: gitHub))
        } else {
            guard project.gitHub == nil else { throw WorkshopError(message: "This project is on GitHub, so it is merged through its pull request.") }
            let repository = try await open(project)
            try await inLine(repository) {
                guard try await self.tip(of: request.branch, in: repository) == request.head else { throw Self.movedOn(request.branch) }
                try await LocalMerge(repository: repository, branch: request.branch, base: request.base, head: request.head).run(method, server: project.remote)
            }
        }
    }

    private static func movedOn(_ branch: String) -> WorkshopError {
        WorkshopError(message: "\(branch) has changed since you looked at it. Look at it again, then merge.")
    }

    private func merge(_ number: Int, _ request: MergeRequest, _ method: MergeMethod, _ gh: GitHubCLI) async throws {
        let now = try await gh.pullRequest(number)
        guard now.headRefName == request.branch, now.isCrossRepository != true else { throw WorkshopError(message: "Pull request \(number) is for another branch. Nothing was merged.") }
        guard now.baseRefName == request.base else {
            throw WorkshopError(message: "Pull request \(number) now goes into \(now.baseRefName), not \(request.base). Nothing was merged.")
        }
        guard now.headRefOid == request.head else { throw Self.movedOn(request.branch) }
        if now.state == "MERGED" { return }
        guard now.state == "OPEN" else { throw WorkshopError(message: "Pull request \(number) was closed on GitHub. Nothing was merged.") }
        guard now.isDraft != true else { throw WorkshopError(message: "Pull request \(number) is still a draft. Mark it as ready on GitHub first.") }
        guard now.mergeable != "CONFLICTING" else { throw WorkshopError(message: "Pull request \(number) conflicts with \(request.base). Bring it up to date first.") }
        guard try await !gh.hasMergeQueue(number) else {
            throw WorkshopError(message: "\(request.base) uses a merge queue. Add pull request \(number) to the queue on GitHub. Jellyworks notices when it is merged.")
        }

        let output = try await gh.merge(number, method: method, head: request.head)
        // The answer can get lost on the way, so GitHub is asked what is true now.
        let after = try await gh.pullRequest(number)
        if after.state == "MERGED" { return }
        if after.autoMergeRequest != nil { try await gh.neverMergeLater(number) }
        if (output.errors + output.text).localizedCaseInsensitiveContains("head branch was modified") || after.headRefOid != request.head { throw Self.movedOn(request.branch) }
        guard output.succeeded else { throw GitWords.error(output, doing: "Merging pull request \(number)") }
        throw WorkshopError(message: "GitHub did not merge pull request \(number). Look at it on GitHub.")
    }

    // MARK: - Tidying up

    func discard(_ project: Project, _ place: Workplace) async throws {
        guard GitNames.isTicketBranch(place.branch) else { throw WorkshopError(message: "\(place.branch) is not a ticket's branch.") }
        let repository = try await open(project)
        try await inLine(repository) { try await self.discard(project, place, repository) }
    }

    private func discard(_ project: Project, _ place: Workplace, _ repository: GitRepository) async throws {
        let ref = "refs/heads/\(place.branch)"
        let head = try await repository.commit(ref)
        var isSafe = true
        try await repository.mendLink(at: place.folder.path)
        // If that does not work, whatever is lying around shows up below, and the folder stays
        if let tree = try repository.tree(at: place.folder.path) { try? await CheckFolder(repository: repository, tree: tree, branch: place.branch).putBack() }
        if let tree = try repository.tree(at: place.folder.path) {
            // Broken off while it was being set up. Nobody has worked in it, so what lies there is half installed packages.
            let isNew = fileType("\(tree.admin)/\(Self.newMark)") != nil
            let unsaved = isNew ? [] : try await leftovers(tree, repository)
            guard unsaved.isEmpty else {
                throw WorkshopError(message: "\(tree.folder) has changes that are not committed (\(unsaved.prefix(3).joined(separator: ", "))\(unsaved.count > 3 ? " and more" : "")), so it was kept.")
            }
            // The worktree can be on another commit than its branch if an agent switched it.
            let here = try await repository.inside(tree, ["rev-parse", "--verify", "--quiet", "HEAD^{commit}"]).text.trimmed
            for commit in Set([head, here.isEmpty ? nil : here].compactMap { $0 }) {
                guard try await isSafeElsewhere(commit, project, place, repository) else {
                    throw WorkshopError(message: "\(place.branch) has commits that are not pushed and not merged, so its folder was kept.")
                }
            }
            // Everything was looked at above. Without --force git would look again, by the worktree's own rules.
            let output = try await repository.git(["worktree", "remove", "--force", tree.folder], seconds: 300)
            guard output.succeeded else { throw GitWords.error(output, doing: "Removing \(tree.folder)") }
        } else {
            guard fileType(place.folder.path) == nil else { throw WorkshopError(message: "\(place.folder.path) is not a worktree of this project, so it was kept.") }
            // Somebody deleted the folder. Its entry goes, and the branch only if nothing is lost with it.
            if try await repository.worktrees().contains(where: { $0.folder == place.folder.path }) {
                _ = try await repository.git(["worktree", "remove", "--force", place.folder.path])
            }
            if let head { isSafe = try await isSafeElsewhere(head, project, place, repository) }
        }
        known[key(repository, place.branch)] = nil
        guard isSafe, let head, try await !repository.worktrees().contains(where: { $0.branch == ref }) else { return }
        _ = try await repository.git(["update-ref", "--no-deref", "-d", ref, head])
        let mark = LocalMerge.mark(for: place.branch)
        if let marked = try await repository.commit(mark) { _ = try await repository.git(["update-ref", "--no-deref", "-d", mark, marked]) }
    }

    /// Pushed, merged, or nothing new in the first place.
    private func isSafeElsewhere(_ commit: String, _ project: Project, _ place: Workplace, _ repository: GitRepository) async throws -> Bool {
        if try await repository.isAncestor(commit, of: place.baseCommit) { return true }
        if try await repository.isAncestor(commit, of: "refs/heads/\(project.baseBranch)") { return true }
        if try await repository.commit(LocalMerge.mark(for: place.branch)) == commit { return true }
        let pushed = try await repository.git(["for-each-ref", "--count=1", "--format=%(refname)", "--contains", commit, "refs/remotes/"])
        if pushed.succeeded, !pushed.text.trimmed.isEmpty { return true }
        // After a squash GitHub often deletes the branch. The pull request still keeps its commits.
        guard let gitHub = project.gitHub else { return false }
        return (try? await GitHubCLI(tools: repository.tools, repository: gitHub).knows(commit: commit, of: place.branch)) ?? false
    }
}
