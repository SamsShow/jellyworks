import Foundation

/// A merge of the base into a ticket's branch, open in the ticket's worktree until every conflict is put right.
/// Git's own notes about it are in its folder, which agents cannot write to, so it survives a restart.
nonisolated struct OpenMerge: Sendable {
    let repository: GitRepository
    let tree: GitRepository.Tree

    /// The commit that is being merged into the branch. nil when no merge is open.
    var incoming: String? {
        guard let line = firstLine(of: "MERGE_HEAD"), [40, 64].contains(line.count), line.allSatisfy(\.isHexDigit) else { return nil }
        return line
    }

    var message: String { firstLine(of: "MERGE_MSG") ?? "Merge the newest base" }

    private func firstLine(of name: String) -> String? {
        let path = "\(tree.admin)/\(name)"
        guard fileType(path) == .typeRegular, let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        return text.split(whereSeparator: \.isNewline).first.map { String($0).trimmed }
    }

    /// Merges without a commit, because the app makes that itself. Returns the files that conflict. Everything in the
    /// worktree has to be in `head`, so that nothing is lost when it has to go back there.
    func begin(_ commit: String, message: String, head: String, folder: CheckFolder) async throws -> [String] {
        // The attributes of the base count, so the change cannot choose how it is merged.
        let output = try await repository.inside(tree, ["-c", "rerere.enabled=false", "-c", "merge.conflictStyle=merge", "merge", "--no-commit", "--no-ff", "--no-squash",
                                                        "--no-verify-signatures", "--no-stat", "--quiet", "-m", message, commit],
                                                 seconds: 600, environment: ["GIT_ATTR_SOURCE": commit])
        if !output.timedOut, [0, 1].contains(output.code), incoming == commit { return try await unmerged() }
        var error = GitWords.error(output, doing: "Merging the base")
        // Git says no before it touches anything, for example because the user has just saved a file that would be overwritten.
        // Only a merge that has begun, or that was ended in the middle, has to be taken back.
        if incoming != nil || output.timedOut || output.code > 128 {
            for lock in ["index.lock", "HEAD.lock"] { try? FileManager.default.removeItem(atPath: "\(tree.admin)/\(lock)") }
            if try await folder.reset(to: head) { error.message += " What was in the folder is kept in git: git show \(folder.ref)" }
            if incoming != nil { try await forget() }
        }
        throw error
    }

    /// Conflicting files that still have markers in them. Only says something once a worker had its turn.
    func unresolved() async throws -> [String] { try await unmerged().filter(hasMarkers) }

    /// The merge is in a commit now, so git can forget about it. The files stay as they are.
    func forget() async throws {
        let output = try await repository.inside(tree, ["merge", "--quit"])
        guard output.succeeded else { throw GitWords.error(output, doing: "Finishing the merge") }
    }

    /// All files that conflict and are not committed yet, also those that have no markers, because one side deleted, renamed or
    /// replaced them.
    ///
    /// "100644 <commit> 2\tname", up to three times for each file.
    func unmerged() async throws -> [String] {
        let output = try await repository.inside(tree, ["ls-files", "--unmerged", "-z"])
        guard output.succeeded else { throw GitWords.error(output, doing: "Looking for conflicts") }
        var seen: Set<String> = []
        return output.text.split(separator: "\0").compactMap { $0.split(separator: "\t", maxSplits: 1).last.map(String.init) }.filter { seen.insert($0).inserted }
    }

    /// A line of "=======" alone can be an underlined title, so it does not count.
    private func hasMarkers(_ name: String) -> Bool {
        let path = "\(tree.folder)/\(name)"
        guard fileType(path) == .typeRegular, let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe) else { return false }
        return ["<<<<<<< ", ">>>>>>> "].contains { data.starts(with: Data($0.utf8)) || data.range(of: Data("\n\($0)".utf8)) != nil }
    }
}
