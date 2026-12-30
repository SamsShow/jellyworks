import Foundation

/// Takes care of the files in a ticket's folder around a check. The check runs right there, because that is where installed
/// packages and build caches are. Afterwards the folder is as it was before, and whatever changed meanwhile is kept in git:
/// it can come from the check, but also from the user, who had the folder open.
///
/// What has to be put back is written down before anything begins, so a crash or a quit in between is made good later.
nonisolated struct CheckFolder: Sendable {
    let repository: GitRepository
    let tree: GitRepository.Tree
    let branch: String

    /// In git's own folder for the worktree, where neither agents nor checks can write.
    private var plan: String { "\(tree.admin)/jellyworks-check" }
    private var asideList: String { "\(tree.admin)/jellyworks-aside" }
    private var stuckList: String { "\(tree.admin)/jellyworks-stuck" }
    var ref: String { "refs/jellyworks/leftovers/\(branch.dropFirst(GitNames.prefix.count))" }

    private struct Plan: Codable {
        /// The files to go back to, as git's name for all of them.
        var before: String
        /// What was there when the check began. The same, unless it runs without the change.
        var shown: String
        /// Files that show up only because older rules do not ignore them. They stay where they are.
        var exposed: [String] = []
        /// How often putting it back did not work.
        var tries: Int?
    }

    private struct Aside: Codable {
        var files: Set<String> = []
        var stuck: Set<String> = []
    }

    /// Call before a check. With `commit` the folder shows the files of that commit until `putBack`.
    func begin(showing commit: String? = nil) async throws {
        try await withIndex { index in
            let before = try await take(index).files
            guard let commit else { return try write(Plan(before: before, shown: before)) }
            let other = try await repository.tree(ofCommit: commit)
            try write(Plan(before: before, shown: other))
            try await show(other, index)
            let shown = try await take(index).files
            let exposed = try await names(["--diff-filter=A", other, shown])
            try write(Plan(before: before, shown: shown, exposed: exposed))
        }
    }

    /// Call after a check, however it ended, and before anything else happens in the folder. Harmless when there is nothing to do.
    /// Every step on the ticket begins with it, so it must not fail for ever: after a few times the folder goes back without a copy
    /// of what changed.
    func putBack() async throws {
        guard let data = FileManager.default.contents(atPath: plan) else { return }
        guard var plan = try? JSONDecoder().decode(Plan.self, from: data) else { return try remove(self.plan) }
        let isLastTry = plan.tries ?? 0 >= 2
        plan.tries = (plan.tries ?? 0) + 1
        try write(plan)
        try await withIndex { index in
            var now: (files: String, isWhole: Bool)?
            do {
                now = try await take(index)
                if let files = now?.files, files != plan.shown { try note(aside: await setAside(files, since: plan.shown)) }
            } catch where isLastTry { now = nil }
            if now?.files != plan.before {
                for start in stride(from: 0, to: plan.exposed.count, by: 500) {
                    try await run(["update-index", "--force-remove", "--"] + plan.exposed[start..<min(start + 500, plan.exposed.count)], index)
                }
                // If even that does not work, a folder that shows the change can stay as it is. A reviewer reads what is in it.
                do { try await show(plan.before, index) } catch where isLastTry && plan.before == plan.shown {}
            }
            if now?.files != plan.before || now?.isWhole != true { try await lookForStuck(index) }
        }
        try remove(self.plan)
    }

    /// Puts the folder back to a commit after a merge that went wrong in the middle. Returns whether something was in there that is
    /// kept in git now.
    func reset(to commit: String) async throws -> Bool {
        let files = try await repository.tree(ofCommit: commit)
        var hasKept = false
        try await withIndex { index in
            let now = try await take(index).files
            guard now != files else { return }
            _ = try await setAside(now, since: files, message: "Was in the ticket's folder when a merge was taken back")
            hasKept = true
            try await show(files, index)
        }
        let output = try await repository.inside(tree, ["read-tree", "--reset", files], seconds: 600)
        guard output.succeeded else { throw GitWords.error(output, doing: "Looking after the ticket's folder") }
        return hasKept
    }

    /// What was set aside since the last time somebody asked. It survives a quit, so the user always hears of it.
    func takeAside() -> SetAside? {
        let aside = readAside()
        try? FileManager.default.removeItem(atPath: asideList)
        guard !aside.files.isEmpty || !aside.stuck.isEmpty else { return nil }
        return SetAside(files: aside.files.subtracting(aside.stuck).sorted(), ref: ref, stuck: aside.stuck.sorted())
    }

    private func readAside() -> Aside { FileManager.default.contents(atPath: asideList).flatMap { try? JSONDecoder().decode(Aside.self, from: $0) } ?? Aside() }

    private func note(aside files: [String] = [], stuck: [String] = []) throws {
        var aside = readAside()
        aside.files.formUnion(files)
        aside.stuck.formUnion(stuck)
        try JSONEncoder().encode(aside).write(to: URL(fileURLWithPath: asideList), options: .atomic)
    }

    /// One commit for each time, each on top of the one before, so nothing is lost by the next. It is the app's own, so it needs
    /// neither the user's name nor a signature. Returns the names of the files.
    private func setAside(_ now: String, since shown: String, message: String = "Changed in the ticket's folder while a check ran") async throws -> [String] {
        let files = try await names([shown, now])
        let earlier = try await repository.commit(ref), head = try await repository.commit("refs/heads/\(branch)")
        let author = ["AUTHOR", "COMMITTER"].flatMap { [("GIT_\($0)_NAME", "Jellyworks"), ("GIT_\($0)_EMAIL", "jellyworks@localhost")] }
        let commit = try await repository.git(["commit-tree", "--no-gpg-sign"] + [earlier ?? head].compactMap(\.self).flatMap { ["-p", $0] } + ["-m", message, now],
                                              environment: Dictionary(uniqueKeysWithValues: author))
        guard commit.succeeded else { throw GitWords.error(commit, doing: "Keeping what changed") }
        try await repository.move(ref, to: commit.text.trimmed, from: earlier, because: "set aside")
        return files
    }

    /// Removes what was set aside for tickets whose branch is gone, some weeks later. Nothing else would, and it can be a lot.
    static func forgetOld(in repository: GitRepository, olderThan days: Double = 28) async {
        let folder = "refs/jellyworks/leftovers/"
        guard let found = try? await repository.git(["for-each-ref", "--format=%(refname) %(objectname) %(committerdate:unix)", folder]), found.succeeded else { return }
        for line in found.text.split(separator: "\n") {
            let parts = line.split(separator: " ").map(String.init)
            guard parts.count == 3, let date = Double(parts[2]), Date().timeIntervalSince1970 - date > days * 86400 else { continue }
            // Only a clear no counts, not a question that went wrong
            guard let branch = try? await repository.git(["show-ref", "--verify", "--quiet", "refs/heads/\(GitNames.prefix)\(parts[0].dropFirst(folder.count))"]), branch.code == 1 else { continue }
            _ = try? await repository.git(["update-ref", "--no-deref", "-d", parts[0], parts[1]])
        }
    }

    // MARK: - What git cannot take

    /// Files a check left behind that git cannot save: nobody may read them, or they are a repository of their own. They stay
    /// where they are, and the ticket goes on without them. The list only counts while that is still so.
    var stuck: [String] {
        let known = FileManager.default.contents(atPath: stuckList).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        return known.filter(isStuck)
    }

    /// For `git add`: everything but those.
    var all: [String] { ["--", "."] + stuck.map { ":(exclude,literal)\($0)" } }

    private func isStuck(_ name: String) -> Bool {
        let path = "\(tree.folder)/\(name)"
        guard let type = fileType(path), type != .typeSymbolicLink else { return false }
        return fileType("\(path)/.git") != nil || !FileManager.default.isReadableFile(atPath: path)
    }

    /// Everything that git knows is as it was, so what it still finds is what it could not take.
    private func lookForStuck(_ index: String) async throws {
        let left = try await run(["ls-files", "--others", "--exclude-standard", "-z"], index).split(separator: "\0")
            .map { $0.hasSuffix("/") ? String($0.dropLast()) : String($0) }.filter(isStuck)
        guard !left.isEmpty else { return }
        try JSONEncoder().encode(Set(stuck + left).sorted()).write(to: URL(fileURLWithPath: stuckList), options: .atomic)
        try note(stuck: left)
    }

    // MARK: - Git

    /// An index of its own, so that git's real one for this folder stays as it is.
    private func withIndex(_ work: (String) async throws -> Void) async throws {
        let index = "\(tree.admin)/jellyworks-\(UUID().uuidString)"
        defer { for end in ["", ".lock"] { try? FileManager.default.removeItem(atPath: index + end) } }
        try? FileManager.default.copyItem(atPath: "\(tree.admin)/index", toPath: index)
        try await work(index)
    }

    /// Everything that is in the folder now, apart from what git ignores or cannot take.
    private func take(_ index: String) async throws -> (files: String, isWhole: Bool) {
        let output = try await repository.inside(tree, ["-c", "advice.addEmbeddedRepo=false", "add", "--all", "--ignore-errors"] + all, seconds: 600, environment: ["GIT_INDEX_FILE": index])
        // 1 means that some files could not be read. The others are in.
        guard !output.timedOut, [0, 1].contains(output.code) else { throw GitWords.error(output, doing: "Looking after the ticket's folder") }
        return (try await run(["write-tree"], index).trimmed, output.code == 0)
    }

    private func show(_ files: String, _ index: String) async throws { try await run(["read-tree", "--reset", "-u", files], index) }

    private func names(_ arguments: [String]) async throws -> [String] {
        let output = try await repository.git(["diff-tree", "-r", "-z", "--name-only", "--no-renames"] + arguments)
        guard output.succeeded else { throw GitWords.error(output, doing: "Comparing the folder") }
        return output.text.split(separator: "\0").map(String.init)
    }

    @discardableResult private func run(_ arguments: [String], _ index: String) async throws -> String {
        let output = try await repository.inside(tree, arguments, seconds: 600, environment: ["GIT_INDEX_FILE": index])
        guard output.succeeded else { throw GitWords.error(output, doing: "Looking after the ticket's folder") }
        return output.text
    }

    private func write(_ new: Plan) throws { try JSONEncoder().encode(new).write(to: URL(fileURLWithPath: plan), options: .atomic) }
    private func remove(_ path: String) throws { try FileManager.default.removeItem(atPath: path) }
}
