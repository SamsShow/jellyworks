import Foundation

/// What a folder the user picked turned out to be.
nonisolated enum FolderFinding: Sendable {
    case repository(Project)
    /// Not a repository itself, but these folders in it are.
    case repositories([URL])
    /// No git here yet. It can be set up with `FolderInspector.setUp`.
    case plain(PlainFolder)
    /// Words for the user.
    case problem(String)
}

/// `Project` can only be compared on the main actor.
extension FolderFinding: @MainActor Equatable {}

nonisolated struct PlainFolder: Equatable, Sendable {
    var folder: URL
    /// How many files the first commit would take. What .gitignore names is left out.
    var files: Int
    /// Files that look like keys or passwords, as paths inside the folder.
    var secrets: [String]
    /// Folders that tools fill by themselves, such as node_modules, the largest first. They are among `files`.
    var heavy: [HeavyFolder] = []

    func secrets(withoutHeavy: Bool) -> [String] {
        withoutHeavy ? secrets.filter { path in !heavy.contains { path.hasPrefix($0.path + "/") } } : secrets
    }

    /// How many files the first commit takes.
    func committed(withoutSecrets: Bool, withoutHeavy: Bool) -> Int {
        files - (withoutHeavy ? heavy.reduce(0) { $0 + $1.files } : 0) - (withoutSecrets ? secrets(withoutHeavy: withoutHeavy).count : 0)
    }

    /// For `FolderInspector.setUp`.
    func leftOut(secrets withoutSecrets: Bool, heavy withoutHeavy: Bool) -> [String] {
        (withoutHeavy ? heavy.map { $0.path + "/" } : []) + (withoutSecrets ? secrets(withoutHeavy: withoutHeavy) : [])
    }
}

nonisolated struct HeavyFolder: Equatable, Sendable {
    var path: String
    var files: Int
}

/// Looks at folders before they become projects. Looking changes nothing.
nonisolated enum FolderInspector {
    static func inspect(_ picked: URL, tools: GitTools = .find()) async -> FolderFinding {
        do { return try await look(at: realPath(picked.path), tools) } catch {
            return .problem((error as? WorkshopError)?.message ?? "This folder could not be opened.")
        }
    }

    private static func look(at picked: String, _ tools: GitTools) async throws -> FolderFinding {
        guard tools.git != nil else { return .problem(GitWords.noGit) }
        guard fileType(picked) == .typeDirectory else { return .problem("This is not a folder.") }
        let names: [String]
        do { names = try FileManager.default.contentsOfDirectory(atPath: picked) } catch {
            return .problem("Jellyworks may not read this folder. Allow it in System Settings, Privacy and Security, Files and Folders.")
        }
        // Somebody picked the .git folder itself, or something in it.
        if let end = "\(picked)/".range(of: "/.git/")?.lowerBound, end != picked.startIndex { return try await look(at: String(picked[..<end]), tools) }

        let home = realPath(tools.home)
        if let root = try await mainCheckout(of: picked, tools) {
            // A repository of settings files in the home folder would take in every folder there is.
            if root != home, !home.hasPrefix(root == "/" ? "/" : "\(root)/") { return try await repository(root, tools) }
            if root == picked { return .problem("This is your home folder. Pick the folder of one project.") }
        }

        let inside = names.filter { fileType("\(picked)/\($0)") == .typeDirectory && fileType("\(picked)/\($0)/.git") != nil }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        if !inside.isEmpty { return .repositories(inside.map { URL(fileURLWithPath: "\(picked)/\($0)", isDirectory: true) }) }
        // Such as ~/work with a folder for each customer. To make one repository of all that would be a mess.
        if !names.contains(where: ownFiles.contains) {
            let deeper = repositories(below: picked)
            if !deeper.isEmpty { return .repositories(deeper.map { URL(fileURLWithPath: $0, isDirectory: true) }) }
        }

        let tooWide = [home] + ["Desktop", "Documents", "Downloads", "Library", "Movies", "Music", "Pictures"].map { "\(home)/\($0)" }
        guard !tooWide.contains(picked), !home.hasPrefix(picked == "/" ? "/" : "\(picked)/"), picked.split(separator: "/").count > 1 else {
            return .problem("This folder holds more than one project. Pick the folder of one project.")
        }
        let (files, _) = try await firstCommit(of: picked, tools)
        return .plain(PlainFolder(folder: URL(fileURLWithPath: picked, isDirectory: true), files: files.count, secrets: files.filter(KeyFiles.contains), heavy: heavy(in: files)))
    }

    /// Whoever has one of these at the top is a project, whatever else is in it.
    private static let ownFiles: Set = [".gitignore", "package.json", "Cargo.toml", "go.mod", "pyproject.toml", "requirements.txt", "setup.py", "Package.swift", "Makefile", "CMakeLists.txt",
                                        "Gemfile", "pom.xml", "build.gradle", "build.gradle.kts", "composer.json", "deno.json", "index.html", "Dockerfile"]

    /// Up to three folders down. Looks at a limited number of folders, because a disk can be full of them.
    private static func repositories(below top: String) -> [String] {
        var open = [(top, 0)], next = 0, found: [String] = []
        while next < open.count, next < 1500 {
            let (folder, depth) = open[next]
            next += 1
            for name in ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).sorted(by: { $0.localizedStandardCompare($1) == .orderedAscending }) {
                let path = "\(folder)/\(name)"
                guard !name.hasPrefix("."), !KeyFiles.machineMade.contains(name), fileType(path) == .typeDirectory else { continue }
                if fileType("\(path)/.git") != nil { found.append(path) } else if depth < 2 { open.append((path, depth + 1)) }
            }
        }
        return found
    }

    private static func heavy(in files: [String]) -> [HeavyFolder] {
        let names = KeyFiles.machineMade.union(["build", "dist", "out", "coverage", ".cache", ".parcel-cache", ".nuxt", ".svelte-kit", ".tox", ".mypy_cache", ".pytest_cache"])
        var counts: [String: Int] = [:]
        for file in files {
            let parts = file.split(separator: "/")
            if let end = parts.dropLast().firstIndex(where: { names.contains(String($0)) }) { counts[parts[...end].joined(separator: "/"), default: 0] += 1 }
        }
        return counts.map { HeavyFolder(path: $0.key, files: $0.value) }.sorted { ($1.files, $0.path) < ($0.files, $1.path) }
    }

    // MARK: - Repositories

    /// The top folder of the main checkout, or nil if the folder is in no repository.
    private static func mainCheckout(of folder: String, _ tools: GitTools) async throws -> String? {
        let output = try await git(["rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir", "--is-bare-repository"], folder, tools)
        guard output.succeeded else {
            if output.errors.contains("not a git repository") { return nil }
            if output.errors.contains("dubious ownership") { throw WorkshopError(message: "This repository belongs to another user of this Mac, so git does not open it.") }
            throw GitWords.error(output, doing: "Opening the repository")
        }
        let lines = output.text.split(separator: "\n").map(String.init)
        guard lines.count == 3, lines[2] == "false" else {
            throw WorkshopError(message: "This repository has no files checked out. Pick a folder where it is checked out.")
        }
        let top = try await git(["rev-parse", "--path-format=absolute", "--show-toplevel"], folder, tools)
        guard top.succeeded else { throw GitWords.error(top, doing: "Opening the repository") }
        let here = realPath(top.text.trimmed)
        if realPath(lines[0]) == realPath(lines[1]) { return here }

        // A linked worktree. The first one in the list is the main checkout, unless the repository has none.
        let list = try await git(["worktree", "list", "--porcelain", "-z"], folder, tools).text.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        let first = list.prefix { !$0.isEmpty }
        guard let main = first.first?.dropFirst("worktree ".count), !first.contains("bare"), fileType(String(main)) == .typeDirectory else { return here }
        return realPath(String(main))
    }

    private static func repository(_ root: String, _ tools: GitTools) async throws -> FolderFinding {
        let repository = try await GitRepository.open(root, with: tools)
        let name = URL(fileURLWithPath: root).lastPathComponent
        let any = try await repository.git(["rev-list", "--all", "--max-count=1"])
        guard !any.text.trimmed.isEmpty else { return .problem("\(name) has no commits yet. Make a first commit, then open it again.") }

        let remote = try await self.remote(of: repository)
        var gitHub: String?, host: String?
        if let remote {
            let address = try await repository.git(["remote", "get-url", remote])
            if address.succeeded {
                gitHub = await self.gitHub(of: address.text.trimmed, tools: tools)
                if gitHub == nil { host = GitNames.address(address.text.trimmed)?.host }
            }
        }
        guard let base = try await baseBranch(of: repository, remote) else {
            return .problem("\(name) has no branch to start from. Check out a branch, then open it again.")
        }
        var project = Project(id: GitNames.projectID(name: name, path: root), name: name, root: URL(fileURLWithPath: root, isDirectory: true),
                                   baseBranch: base, remote: remote, gitHub: gitHub, checkCommand: CheckSuggestion.find(in: root))
        project.otherHost = host
        return .repository(project)
    }

    /// "origin", or the one the current branch follows, or the only one there is.
    private static func remote(of repository: GitRepository) async throws -> String? {
        let names = try await repository.text(["remote"], doing: "Finding the remote").split(separator: "\n").map(String.init).filter { !$0.hasPrefix("-") }
        if names.contains("origin") { return "origin" }
        if let branch = try await currentBranch(of: repository), let followed = try await repository.setting("branch.\(branch).remote"), names.contains(followed) { return followed }
        return names.first
    }

    private static func currentBranch(of repository: GitRepository) async throws -> String? {
        let head = try await repository.git(["symbolic-ref", "--quiet", "--short", "HEAD"])
        return head.succeeded ? head.text.trimmed : nil
    }

    private static func baseBranch(of repository: GitRepository, _ remote: String?) async throws -> String? {
        if let remote {
            let head = try await repository.git(["symbolic-ref", "--quiet", "refs/remotes/\(remote)/HEAD"])
            let prefix = "refs/remotes/\(remote)/"
            if head.succeeded, head.text.hasPrefix(prefix), try await repository.commit(head.text.trimmed) != nil { return String(head.text.trimmed.dropFirst(prefix.count)) }
            // Only a clone writes that down. The server knows too.
            let asked = try? await repository.network(["ls-remote", "--symref", remote, "HEAD"], seconds: 10)
            if let asked, asked.succeeded, let match = asked.text.firstMatch(of: /ref: refs\/heads\/(\S+)\s+HEAD/) { return String(match.1) }
        }
        for name in ["main", "master", "develop", "trunk"] {
            if let remote, try await repository.commit("refs/remotes/\(remote)/\(name)") != nil { return name }
            if try await repository.commit("refs/heads/\(name)") != nil { return name }
        }
        if let current = try await currentBranch(of: repository), !GitNames.isTicketBranch(current), try await repository.commit("refs/heads/\(current)") != nil { return current }
        return try await branches(of: repository, remote: remote, gitHub: nil).first
    }

    /// The branches a project can start from, with the chosen one first and then the newest.
    static func baseBranches(of project: Project, tools: GitTools = .find()) async throws -> [String] {
        let found = try await branches(of: .open(project.root.path, with: tools), remote: project.remote, gitHub: project.gitHub)
        return (found.contains(project.baseBranch) ? [project.baseBranch] : []) + found.filter { $0 != project.baseBranch }
    }

    /// Pull requests can only go to a branch on the server, so with GitHub only those count.
    private static func branches(of repository: GitRepository, remote: String?, gitHub: String?) async throws -> [String] {
        let places = (remote.map { ["refs/remotes/\($0)/"] } ?? []) + (gitHub == nil ? ["refs/heads/"] : [])
        let list = try await repository.text(["for-each-ref", "--sort=-committerdate", "--format=%(refname)"] + places, doing: "Listing the branches")
        var seen: Set<String> = []
        return list.split(separator: "\n").compactMap { ref in
            guard let place = places.first(where: { ref.hasPrefix($0) }) else { return nil }
            let name = String(ref.dropFirst(place.count))
            return name != "HEAD" && !name.hasPrefix(GitNames.prefix) && seen.insert(name).inserted ? name : nil
        }
    }

    // MARK: - GitHub

    /// "owner/name" for a remote's address. A name for GitHub from the user's ssh settings is looked up there.
    static func gitHub(of address: String, tools: GitTools) async -> String? {
        guard let (host, path) = GitNames.address(address) else { return nil }
        if let found = GitNames.gitHub(host: host, path: path) { return found }
        guard !address.contains("://") || address.hasPrefix("ssh://"), !host.hasPrefix("-") else { return nil }
        let output = try? await Command(tool: "/usr/bin/ssh", arguments: ["-G", host], folder: "/", environment: tools.environment, seconds: 5).run()
        guard let line = output?.text.split(separator: "\n").first(where: { $0.hasPrefix("hostname ") }) else { return nil }
        return GitNames.gitHub(host: line.dropFirst("hostname ".count).lowercased(), path: path)
    }

    /// Words for the user if gh is missing or not signed in for this project. nil if all is well or it is not needed.
    static func gitHubProblem(for project: Project, tools: GitTools = .find()) async -> String? {
        guard let gitHub = project.gitHub else { return nil }
        return await GitHubCLI.problem(for: gitHub, tools: tools)
    }

    // MARK: - Setting git up

    /// Makes a repository in a plain folder, with everything in it as the first commit. `leavingOut` names files that
    /// stay on this Mac only, for example the ones that look like secrets.
    static func setUp(_ plain: PlainFolder, leavingOut: [String] = [], tools: GitTools = .find()) async throws -> Project {
        let folder = realPath(plain.folder.path), own = "\(folder)/.git"
        // Only ever for a folder that was found to be plain just now.
        guard case .plain(let now) = await inspect(plain.folder, tools: tools), fileType(own) == nil else {
            throw WorkshopError(message: "This folder has changed. Pick it again.")
        }
        let (_, nested) = try await firstCommit(of: folder, tools)
        do {
            let made = try await git(["init", "--quiet"], folder, tools)
            guard made.succeeded else { throw GitWords.error(made, doing: "Setting up git") }
            // A leading slash and escaped signs, so each line means this one file.
            let lines = (leavingOut + nested).map { "/" + $0.replacing(/[\\*?\[\]!# ]/) { "\\\($0.0)" } }
            try exclude([".jellyworks/"] + lines, in: own)
            let added = try await git(["-c", "advice.addEmbeddedRepo=false", "add", "--all", "--", "."], folder, tools, seconds: 600)
            guard added.succeeded else { throw GitWords.error(added, doing: "Collecting the files") }
            let repository = try await GitRepository.open(folder, with: tools)
            let tree = try await git(["write-tree"], folder, tools)
            guard tree.succeeded else { throw GitWords.error(tree, doing: "Making the first commit") }
            let commit = try await repository.write(tree: tree.text.trimmed, parents: [], message: "First commit")
            guard let branch = try await currentBranch(of: repository) else { throw WorkshopError(message: "Git did not make a branch.") }
            try await repository.move("refs/heads/\(branch)", to: commit, from: nil, because: "first commit")
        } catch {
            // The .git folder is the one made just above. The user's files were only read.
            try? FileManager.default.removeItem(atPath: own)
            throw error
        }
        guard case .repository(let project) = await inspect(now.folder, tools: tools) else { throw WorkshopError(message: "Git was set up, but the folder could not be opened. Pick it again.") }
        return project
    }

    /// Keeps names out of git on this Mac only, without touching the project's own .gitignore.
    static func exclude(_ lines: [String], in common: String) throws {
        let file = "\(common)/info/exclude"
        do {
            try FileManager.default.createDirectory(atPath: "\(common)/info", withIntermediateDirectories: true)
            guard [nil, .typeRegular].contains(fileType(file)), fileType("\(common)/info") == .typeDirectory else { throw CocoaError(.fileWriteUnknown) }
            var text = fileType(file) == nil ? "" : try String(contentsOfFile: file, encoding: .utf8)
            let there = Set(text.split(separator: "\n").map(String.init))
            let missing = lines.filter { !there.contains($0) }
            if missing.isEmpty { return }
            if !text.isEmpty, !text.hasSuffix("\n") { text += "\n" }
            try (text + missing.joined(separator: "\n") + "\n").write(toFile: file, atomically: true, encoding: .utf8)
        } catch {
            throw WorkshopError(message: "\(file) could not be changed, so Jellyworks cannot keep its folder out of git.")
        }
    }

    /// The files git would take, and folders deeper down that are repositories themselves. Those are left out, or git
    /// would store them as empty links.
    private static func firstCommit(of folder: String, _ tools: GitTools) async throws -> (files: [String], nested: [String]) {
        let scratch = try Scratch()
        defer { scratch.remove() }
        // A pretend repository elsewhere, so looking leaves nothing in the folder.
        let made = try await git(["init", "--quiet", "--bare", "\(scratch.path)/git"], scratch.path, tools)
        guard made.succeeded else { throw GitWords.error(made, doing: "Looking at the folder") }
        let output = try await git(["--git-dir=\(scratch.path)/git", "--work-tree=\(folder)", "-c", "core.bare=false", "ls-files", "--others", "--exclude-standard", "-z"], folder, tools)
        guard output.succeeded else { throw GitWords.error(output, doing: "Looking at the folder") }
        let all = output.text.split(separator: "\0").map(String.init)
        return (all.filter { !$0.hasSuffix("/") }, all.filter { $0.hasSuffix("/") })
    }

    private static func git(_ arguments: [String], _ folder: String, _ tools: GitTools, seconds: Double = 60) async throws -> Command.Output {
        guard let git = tools.git else { throw WorkshopError(message: GitWords.noGit) }
        return try await Command(tool: git, arguments: GitRepository.safety + arguments, folder: folder, environment: tools.environment, seconds: seconds).run()
    }
}
