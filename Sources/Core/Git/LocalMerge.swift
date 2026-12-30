import Foundation

/// Merges a ticket's branch into the base on this Mac, for projects without GitHub. The merge is worked out
/// on the side first. The base moves at the very end, in one step, or not at all.
nonisolated struct LocalMerge: Sendable {
    let repository: GitRepository
    let branch: String
    let base: String
    /// The commit the user said yes to.
    let head: String

    /// Commits of a merged branch are not in the base after a squash or rebase. This remembers that they were merged.
    static func mark(for branch: String) -> String { "refs/jellyworks/merged/\(branch.dropFirst(GitNames.prefix.count))" }

    func run(_ method: MergeMethod, server: String?) async throws {
        let ref = "refs/heads/\(base)"
        let local = try await repository.commit(ref)
        var start = local
        if start == nil, let server { start = try await repository.commit("refs/remotes/\(server)/\(base)") }
        guard let start else { throw WorkshopError(message: "The branch \(base) does not exist any more.") }
        if try await repository.isAncestor(head, of: start) { return }

        let checkout = try await cleanCheckout()
        let merged = switch method {
        case .squash: try await squash(onto: start)
        case .merge: try await mergeCommit(onto: start)
        case .rebase: try await rebase(onto: start)
        }
        // After a squash or a rebase the base can have all of it already. An empty commit would help nobody.
        if try await repository.tree(ofCommit: merged) == repository.tree(ofCommit: start) { return }
        if let checkout {
            try await update(checkout, to: merged, from: start)
        } else {
            try await repository.move(ref, to: merged, from: local, because: "merge \(branch)")
        }
        let mark = Self.mark(for: branch)
        try? await repository.move(mark, to: head, from: repository.commit(mark), because: "merged into \(base)")
    }

    // MARK: - Working it out

    private func squash(onto start: String) async throws -> String {
        let tree = try await combine(start, head)
        let messages = try await repository.text(["log", "--reverse", "--no-merges", "--format=%B%x00", "\(start)..\(head)"], doing: "Reading the commits")
            .split(separator: "\0").map { String($0).trimmed }.filter { !$0.isEmpty }
        let first = messages.first ?? "Merge \(branch)"
        let rest = messages.dropFirst().compactMap { $0.split(separator: "\n").first.map { "* \($0)" } }
        return try await repository.write(tree: tree, parents: [start], message: rest.isEmpty ? first : "\(first)\n\n\(rest.joined(separator: "\n"))")
    }

    private func mergeCommit(onto start: String) async throws -> String {
        let tree = try await combine(start, head)
        return try await repository.write(tree: tree, parents: [start, head], message: "Merge branch '\(branch)' into \(base)")
    }

    /// Puts the branch's commits on top of the base one by one, each with its own author and words.
    private func rebase(onto start: String) async throws -> String {
        if try await repository.isAncestor(start, of: head) { return head }
        let merges = try await repository.text(["rev-list", "--merges", "\(start)..\(head)"], doing: "Reading the commits")
        guard merges.isEmpty else { throw WorkshopError(message: "This branch has merge commits in it, so it cannot be rebased. Choose squash or merge.") }
        let commits = try await repository.text(["rev-list", "--reverse", "--topo-order", "\(start)..\(head)"], doing: "Reading the commits").split(separator: "\n").map(String.init)
        var tip = start
        for commit in commits {
            guard let parent = try await repository.commit("\(commit)^") else { throw WorkshopError(message: "This branch has a history of its own, so it cannot be rebased.") }
            let tree = try await combine(tip, commit, from: parent)
            // Already in the base word for word.
            if try await tree == repository.tree(ofCommit: tip) { continue }
            let fields = try await repository.text(["show", "-s", "--no-show-signature", "--format=%an%x00%ae%x00%aI%x00%B", commit], doing: "Reading a commit")
                .split(separator: "\0", maxSplits: 3, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 4 else { throw WorkshopError(message: "A commit of this branch could not be read.") }
            tip = try await repository.write(tree: tree, parents: [tip], message: fields[3].trimmed,
                                             environment: ["GIT_AUTHOR_NAME": fields[0], "GIT_AUTHOR_EMAIL": fields[1], "GIT_AUTHOR_DATE": fields[2]])
        }
        return tip
    }

    /// The files after merging two commits. Nothing is checked out for it.
    private func combine(_ ours: String, _ theirs: String, from parent: String? = nil) async throws -> String {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let output = try await repository.fenced(["--git-dir=\(repository.common)", "merge-tree", "--write-tree", "--name-only", "--no-messages", "-z"]
            + (parent.map { ["--merge-base=\($0)"] } ?? []) + [ours, theirs], in: scratch.path, environment: ["GIT_ATTR_SOURCE": ours])
        let parts = output.text.split(separator: "\0").map(String.init)
        if output.succeeded, let tree = parts.first { return tree }
        guard output.code == 1, !output.timedOut else { throw GitWords.error(output, doing: "Merging") }
        let files = parts.dropFirst()
        let names = files.prefix(5).joined(separator: ", ") + (files.count > 5 ? " and \(files.count - 5) more" : "")
        throw WorkshopError(message: "\(branch) conflicts with \(base) in \(names). Nothing was merged. Bring the ticket up to date first.")
    }

    // MARK: - The checkout that has the base

    /// The folder where the base is checked out, or nil if it is nowhere. Throws if anything there is not committed.
    private func cleanCheckout() async throws -> String? {
        // A ticket's worktree on the base is an agent's doing. Its files get their own branch back with the next commit.
        let folders = try await repository.worktrees().filter { !$0.folder.hasPrefix("\(repository.worktreeFolder)/") }
        for folder in folders where fileType(folder.folder) != nil {
            try await refuseUnfinished(in: folder.folder)
        }
        guard let folder = folders.first(where: { $0.branch == "refs/heads/\(base)" && fileType($0.folder) != nil })?.folder else { return nil }
        let status = try await inCheckout(folder, ["status", "--porcelain", "-z", "--untracked-files=normal"])
        guard status.succeeded else { throw GitWords.error(status, doing: "Looking for unsaved changes") }
        let changed = status.text.split(separator: "\0").map { $0.dropFirst(3) }
        guard changed.isEmpty else {
            throw WorkshopError(message: "\(base) is checked out in \(folder) with changes that are not committed (\(changed.prefix(3).joined(separator: ", "))\(changed.count > 3 ? " and more" : "")). Commit or stash them, then merge again.")
        }
        return folder
    }

    /// Git moves the branch itself at the end of a rebase, so it is not touched in the middle of one.
    private func refuseUnfinished(in folder: String) async throws {
        let output = try await inCheckout(folder, ["rev-parse", "--path-format=absolute", "--git-dir"])
        guard output.succeeded else { return }
        let admin = output.text.trimmed
        for kind in ["rebase-merge", "rebase-apply"] {
            let name = (try? String(contentsOfFile: "\(admin)/\(kind)/head-name", encoding: .utf8))?.trimmed
            if name == "refs/heads/\(base)" { throw WorkshopError(message: "A rebase of \(base) is not finished in \(folder). Finish it, then merge again.") }
        }
        let head = try await inCheckout(folder, ["symbolic-ref", "--quiet", "HEAD"]).text.trimmed
        guard head == "refs/heads/\(base)" else { return }
        for mark in ["MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD"] where fileType("\(admin)/\(mark)") != nil {
            throw WorkshopError(message: "A merge is not finished in \(folder). Finish it, then merge again.")
        }
    }

    /// Only ever forward, and git itself refuses if a file in the way would be lost.
    private func update(_ folder: String, to merged: String, from start: String) async throws {
        let output = try await inCheckout(folder, opening: baseFiles(of: folder), ["merge", "--ff-only", "--no-verify-signatures", "--no-overwrite-ignore", "--no-stat", "--quiet", merged], seconds: 300)
        guard output.succeeded, try await repository.commit("refs/heads/\(base)") == merged else { throw GitWords.error(output, doing: "Updating \(base)") }
    }

    /// The one time that git itself has to move the base inside the fence, after the user's yes. Only what it needs for that is open.
    private func baseFiles(of folder: String) async throws -> [String] {
        let output = try await inCheckout(folder, ["rev-parse", "--path-format=absolute", "--git-dir"])
        guard output.succeeded else { throw GitWords.error(output, doing: "Updating \(base)") }
        let admin = realPath(output.text.trimmed), common = repository.common
        // Git may not make the folders of a name with a slash in there
        for parent in ["refs/heads", "logs/refs/heads"] {
            let place = URL(fileURLWithPath: "\(common)/\(parent)/\(base)").deletingLastPathComponent().path
            if fileType("\(common)/reftable") == nil { try? FileManager.default.createDirectory(atPath: place, withIntermediateDirectories: true) }
        }
        let own = admin == common ? ["index", "index.lock", "HEAD.lock", "ORIG_HEAD", "ORIG_HEAD.lock", "logs/HEAD"].map { "\(common)/\($0)" } : [admin]
        return own + ["refs/heads/\(base)", "refs/heads/\(base).lock", "logs/refs/heads/\(base)", "reftable"].map { "\(common)/\($0)" }
    }

    private func inCheckout(_ folder: String, opening: [String] = [], _ arguments: [String], seconds: Double = 120) async throws -> Command.Output {
        try await repository.fenced(["-C", folder] + arguments, in: realPath(folder), opening: opening, seconds: seconds)
    }
}
