import Foundation

extension GitWorkshop {
    /// Can be broken off while it waits for the server.
    func bringUpToDate(_ project: Project, _ place: Workplace, reviewed: String?) async throws -> UpToDate {
        let (repository, tree) = try await open(place)
        guard repository.root == realPath(project.root.path) else { throw WorkshopError(message: "This ticket belongs to another project.") }
        let merge = OpenMerge(repository: repository, tree: tree)
        // An earlier try got this far, and nobody has put anything right since. Every file that conflicts still does, also the
        // ones without markers in them, so nothing may be committed before the worker has seen them.
        if let incoming = merge.incoming {
            let left = try await merge.unmerged()
            if !left.isEmpty { return try await conflicting(left, incoming, project, place, repository) }
        }
        // What is lying around is saved, not lost. If the ticket was approved, that is seen below.
        _ = try await toTheEnd {
            merge.incoming == nil ? try await self.commit(place, message: "", settled: true) : try await self.commit(place, repository, tree, message: "", adding: false)
        }

        let base = try await inLine(repository) {
            await self.fetch(project, repository, branch: place.branch)
            try Task.checkCancellation()
            // GitHub compares with its own base, so an old one would not help
            if project.gitHub != nil, self.unreachable[repository.common] != nil {
                throw WorkshopError(message: "The newest \(project.baseBranch) could not be fetched. \(GitWords.offline)")
            }
            return try await self.newestBase(of: project, repository)
        }
        try Task.checkCancellation()
        return try await toTheEnd {
            // The server took its time, and the user has the folder open. What was saved there meanwhile belongs to the ticket too.
            _ = try await self.commit(place, message: "", settled: true)
            // First what others pushed to the ticket's branch, because without it nothing can be pushed any more
            let there = try await self.onServer(project, place.branch, repository)
            for (commit, words) in [(there, "Merge the commits from GitHub into \(place.branch)"), (base, "Merge branch '\(project.baseBranch)' into \(place.branch)")] {
                let head = try await self.tip(of: place.branch, in: repository)
                guard let commit, try await !repository.isAncestor(commit, of: head) else { continue }
                let conflicts = try await merge.begin(commit, message: words, head: head, folder: CheckFolder(repository: repository, tree: tree, branch: place.branch))
                if !conflicts.isEmpty { return try await self.conflicting(conflicts, commit, project, place, repository) }
                _ = try await self.commit(place, repository, tree, message: "", adding: false)
            }
            let head = try await self.tip(of: place.branch, in: repository)
            var updated = place
            updated.baseCommit = base
            let isEmpty = try await repository.tree(ofCommit: head) == repository.tree(ofCommit: base)
            let needsReview = if let reviewed { try await !self.isOnlyBase(from: reviewed, to: head, base, repository) } else { false }
            return UpToDate(place: updated, conflicts: [], head: isEmpty ? nil : head, needsReview: needsReview)
        }
    }

    private func conflicting(_ files: [String], _ incoming: String, _ project: Project, _ place: Workplace, _ repository: GitRepository) async throws -> UpToDate {
        var updated = place
        let base = try await newestBase(of: project, repository), head = try await tip(of: place.branch, in: repository)
        updated.baseCommit = try await start([head, incoming], base, repository)
        return try await UpToDate(place: updated, conflicts: files, isWithGitHub: !repository.isAncestor(incoming, of: base))
    }

    /// Whether everything since the reviewed commit is a merge of the base with exactly the result that git comes to by itself.
    /// Worked out from the commits alone, so it also holds after a quit in the middle.
    private func isOnlyBase(from reviewed: String, to head: String, _ base: String, _ repository: GitRepository) async throws -> Bool {
        var commit = head
        for _ in 0..<50 {
            if commit == reviewed { return true }
            let parents = try await repository.text(["rev-list", "--parents", "--max-count=1", "--end-of-options", commit], doing: "Reading a commit").split(separator: " ").dropFirst().map(String.init)
            guard parents.count == 2, try await repository.isAncestor(parents[1], of: base) else { return false }
            let scratch = try Scratch()
            defer { scratch.remove() }
            let merged = try await repository.fenced(["--git-dir=\(repository.common)", "merge-tree", "--write-tree", "--no-messages", parents[0], parents[1]], in: scratch.path,
                                                     environment: ["GIT_ATTR_SOURCE": parents[1]])
            guard merged.succeeded, try await merged.text.trimmed == repository.tree(ofCommit: commit) else { return false }
            commit = parents[0]
        }
        return false
    }
}
