import Foundation

/// The user's own gh, always told exactly which repository. It runs in an empty folder, so nothing in a
/// worktree can change what it does.
nonisolated struct GitHubCLI: Sendable {
    let tools: GitTools
    /// "owner/name".
    let repository: String

    /// A pull request as gh describes it.
    struct Answer: Decodable, Sendable {
        struct Check: Decodable, Sendable {
            var status: String?
            var conclusion: String?
            var state: String?
        }
        struct AutoMerge: Decodable, Sendable { var enabledAt: String? }
        var number: Int
        var url: URL
        var state: String
        var isDraft: Bool?
        var reviewDecision: String?
        var mergeable: String?
        var headRefOid: String
        var headRefName: String
        var baseRefName: String
        var isCrossRepository: Bool?
        var statusCheckRollup: [Check]?
        var autoMergeRequest: AutoMerge?
        var title: String?
        var body: String?
    }

    private static let fields = "number,url,state,isDraft,reviewDecision,mergeable,headRefOid,headRefName,baseRefName,isCrossRepository,statusCheckRollup,autoMergeRequest,title,body"

    // MARK: - Signed in

    /// nil when gh is there and signed in for this repository's host. Otherwise words for the user.
    static func problem(for gitHub: String, tools: GitTools) async -> String? {
        guard let gh = tools.gh else { return GitWords.install }
        let host = GitNames.host(of: gitHub)
        do {
            let output = try await run(gh, ["auth", "status", "--active", "--hostname", host], tools: tools, seconds: 20)
            if output.succeeded { return nil }
            // What gh prints here holds a part of the token, so none of it is shown.
            let text = output.errors + output.text
            if output.timedOut || text.localizedCaseInsensitiveContains("timeout") || text.localizedCaseInsensitiveContains("error connecting") {
                return "GitHub could not be reached. Check your connection."
            }
            // Without a connection gh says that the token is invalid, too.
            if text.contains("Failed to log in") {
                return "\(host) did not accept your login, or could not be reached. Check your connection. If that is fine, run \"gh auth login\" in Terminal."
            }
            return host == "github.com" ? GitWords.signIn
                : "GitHub CLI is not signed in to \(host). Run \"gh auth login --hostname \(host)\" in Terminal, then try again."
        } catch {
            return (error as? WorkshopError)?.message ?? "GitHub CLI could not be started."
        }
    }

    // MARK: - Pull requests

    func pullRequest(_ number: Int) async throws -> Answer {
        try decode(Answer.self, await call(["pr", "view", String(number), "--repo", repository, "--json", Self.fields], doing: "Asking GitHub about the pull request"))
    }

    /// The open pull request of a branch in this repository. One from a fork can have a branch of the same name.
    func openPullRequest(branch: String) async throws -> Answer? {
        let text = try await call(["pr", "list", "--repo", repository, "--head", branch, "--state", "open", "--limit", "50", "--json", Self.fields],
                                  doing: "Looking for the pull request")
        return try decode([Answer].self, text).first { $0.headRefName == branch && $0.isCrossRepository != true }
    }

    /// true if GitHub has a pull request of this branch that ends with this commit, open or not. It keeps those commits.
    func knows(commit: String, of branch: String) async throws -> Bool {
        let text = try await call(["pr", "list", "--repo", repository, "--head", branch, "--state", "all", "--limit", "50", "--json", Self.fields],
                                  doing: "Looking for the pull request")
        return try decode([Answer].self, text).contains { $0.headRefOid == commit && $0.isCrossRepository != true }
    }

    /// Returns its number.
    func create(branch: String, base: String, title: String, body: String) async throws -> Int {
        let text = try await withFile(body) { file in
            try await call(["pr", "create", "--repo", repository, "--base", base, "--head", branch, "--title", title, "--body-file", file],
                           doing: "Opening the pull request")
        }
        guard let number = text.matches(of: /\/pull\/(\d+)/).last.flatMap({ Int($0.1) }) else {
            throw WorkshopError(message: "GitHub did not say which pull request it opened. Look on GitHub, then try again.")
        }
        return number
    }

    func describe(_ number: Int, title: String, body: String) async throws {
        try await withFile(body) { file in
            _ = try await call(["pr", "edit", String(number), "--repo", repository, "--title", title, "--body-file", file], doing: "Updating the pull request")
        }
    }

    // MARK: - What a push could do

    private var path: String { "repos/\(repository.split(separator: "/").suffix(2).joined(separator: "/"))" }

    /// Whether GitHub keeps direct pushes away from a branch, by a rule or by a protected branch. A protected branch alone may only
    /// forbid forced pushes. What it asks for exactly is told to administrators only, so for others the word of GitHub has to do.
    func protects(_ branch: String) async throws -> Bool {
        let name = branch.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? branch
        if try await ask("\(path)/rules/branches/\(name)", "any(.[]; .type == \"pull_request\" or .type == \"update\")") == "true" { return true }
        guard try await ask("\(path)/branches/\(name)", ".protected") == "true" else { return false }
        let keepsPushesAway = ".required_pull_request_reviews != null or .restrictions != null or .lock_branch.enabled == true"
        return try await ask("\(path)/branches/\(name)/protection", keepsPushesAway) != "false"
    }

    /// The usual rights of workflows in this repository. Only its administrators may ask, so for others the answer is no.
    func workflowsOnlyRead() async throws -> Bool { try await ask("\(path)/actions/permissions/workflow", ".default_workflow_permissions") == "read" }

    /// nil when GitHub does not know it or does not tell this user. Anything else that goes wrong is an error, or a bad connection
    /// would pass for an answer.
    private func ask(_ path: String, _ filter: String) async throws -> String? {
        let output = try await run(["api", "--hostname", GitNames.host(of: repository), path, "--jq", filter])
        if output.succeeded { return output.text.trimmed }
        if ["HTTP 403", "HTTP 404"].contains(where: (output.errors + output.text).contains) { return nil }
        throw GitWords.error(output, doing: "Asking GitHub how the base is protected")
    }

    // MARK: - Merging

    /// With a merge queue `gh pr merge` turns on merging later by itself, so commits nobody looked at could follow.
    func hasMergeQueue(_ number: Int) async throws -> Bool {
        let parts = repository.split(separator: "/").suffix(2).map(String.init)
        let query = "query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name){pullRequest(number:$number){isMergeQueueEnabled}}}"
        let output = try await run(["api", "graphql", "--hostname", GitNames.host(of: repository), "-f", "query=\(query)", "-f", "owner=\(parts[0])",
                                    "-f", "name=\(parts[1])", "-F", "number=\(number)", "--jq", ".data.repository.pullRequest.isMergeQueueEnabled"])
        if output.succeeded, ["true", "false"].contains(output.text.trimmed) { return output.text.trimmed == "true" }
        // An old GitHub server has no merge queues and does not know the word.
        if (output.errors + output.text).contains("doesn't exist on type") { return false }
        throw GitWords.error(output, doing: "Asking GitHub how this branch is merged")
    }

    /// The only call that merges on GitHub. It is reached from `GitWorkshop.merge` alone.
    func merge(_ number: Int, method: MergeMethod, head: String) async throws -> Command.Output {
        let way = switch method {
        case .squash: "--squash"
        case .merge: "--merge"
        case .rebase: "--rebase"
        }
        return try await run(["pr", "merge", String(number), "--repo", repository, way, "--match-head-commit", head])
    }

    func neverMergeLater(_ number: Int) async throws {
        _ = try await run(["pr", "merge", String(number), "--repo", repository, "--disable-auto"])
    }

    // MARK: - Calls

    private func call(_ arguments: [String], doing what: String) async throws -> String {
        let output = try await run(arguments)
        guard output.succeeded else { throw GitWords.error(output, doing: what) }
        return output.text
    }

    private func run(_ arguments: [String]) async throws -> Command.Output {
        guard let gh = tools.gh else { throw WorkshopError(message: GitWords.install, needsUser: true) }
        return try await Self.run(gh, arguments, tools: tools, seconds: 60)
    }

    private static func run(_ gh: String, _ arguments: [String], tools: GitTools, seconds: Double) async throws -> Command.Output {
        let scratch = try Scratch()
        defer { scratch.remove() }
        // gh may call git by itself. The same rules hold there.
        let safe = ["GIT_CONFIG_COUNT": "2", "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/dev/null",
                    "GIT_CONFIG_KEY_1": "core.fsmonitor", "GIT_CONFIG_VALUE_1": "false", "GIT_CEILING_DIRECTORIES": scratch.path]
        return try await Command(tool: gh, arguments: arguments, folder: scratch.path, environment: tools.environment.merging(safe) { $1 }, seconds: seconds).run()
    }

    private func withFile<T>(_ text: String, _ work: (String) async throws -> T) async throws -> T {
        let scratch = try Scratch()
        defer { scratch.remove() }
        let file = "\(scratch.path)/body.md"
        do { try text.write(toFile: file, atomically: false, encoding: .utf8) } catch { throw WorkshopError(message: "The text of the pull request could not be written.") }
        return try await work(file)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ text: String) throws -> T {
        do { return try JSONDecoder().decode(type, from: Data(text.utf8)) } catch {
            throw WorkshopError(message: "GitHub answered in a way Jellyworks does not understand. Update GitHub CLI and try again.")
        }
    }
}

extension GitHubCLI.Answer {
    nonisolated var pullRequest: PullRequest {
        let state: PullRequest.State = switch self.state {
        case "MERGED": .merged
        case "CLOSED": .closed
        default: .open
        }
        let mergeable: Bool? = switch self.mergeable {
        case "MERGEABLE": true
        case "CONFLICTING": false
        default: nil
        }
        let decision = ["APPROVED", "CHANGES_REQUESTED", "REVIEW_REQUIRED"].contains(reviewDecision) ? reviewDecision : nil
        return PullRequest(number: number, url: url, state: state, checks: checks, isDraft: isDraft ?? false, decision: decision,
                           isMergeable: mergeable, head: headRefOid)
    }

    /// One failure counts for all. Otherwise one that is not done yet does.
    private nonisolated var checks: PullRequest.Checks {
        let results = (statusCheckRollup ?? []).map { check -> PullRequest.Checks in
            if let state = check.state, !state.isEmpty {
                return switch state {
                case "SUCCESS": .passed
                case "PENDING", "EXPECTED": .running
                default: .failed
                }
            }
            guard check.status == "COMPLETED" else { return .running }
            return ["SUCCESS", "NEUTRAL", "SKIPPED"].contains(check.conclusion) ? .passed : .failed
        }
        if results.isEmpty { return .none }
        if results.contains(.failed) { return .failed }
        return results.contains(.running) ? .running : .passed
    }
}
