import Foundation

/// A workshop that only pretends: no git, no GitHub, no commands. Tests hold it, break it and count what it
/// was asked to do. It is not part of the app.
final class ScriptedWorkshop: Workshop {
    enum Kind: String, CaseIterable { case prepare, size, diff, commit, check, base, publish, update, refresh, merge, discard }

    /// How often each thing has begun.
    private(set) var counts: [Kind: Int] = [:]
    /// What was merged by a permit. Must stay empty unless somebody said yes.
    private(set) var merged: [MergeRequest] = []
    /// How often a new pull request was opened, by branch. Never more than one while the first is open.
    private(set) var opened: [String: Int] = [:]
    /// Two things at once in the same worktree would break it.
    private(set) var overlaps: [String] = []
    private(set) var titles: [String: String] = [:]
    private(set) var bodies: [String: String] = [:]
    private(set) var messages: [String] = []
    private(set) var discarded: Set<String> = []

    /// By branch.
    private var sizes: [String: DiffSize] = [:]
    private var heads: [String: String] = [:]
    private var unsaved: Set<String> = []
    private var bases: [String: String] = [:]
    /// Files with conflict markers in them.
    private var marked: [String: [String]] = [:]
    /// Files of an open merge that nobody has committed yet, with markers or without.
    private(set) var unmerged: [String: [String]] = [:]
    private(set) var requests: [String: PullRequest] = [:]
    private var busy: Set<String> = []
    private var nextRequest = 41
    private var nextCommit = 1

    /// The next answers of the check command. After these it passes.
    var checks: [CheckResult] = []
    /// The next answers of the check without the change. After these it passes too.
    var baseChecks: [CheckResult] = []
    /// By branch: files in the change that start something on the server.
    var starting: [String: StartsOnServer] = [:]
    /// GitHub does not protect the base, and these workflows run on every push.
    var openBase: OpenBase?
    /// The change is about packages, so a check without it says nothing.
    var changesPackages = false
    /// Branches that somebody else has pushed to, and nobody here has fetched that yet.
    var strangers: Set<String> = []
    /// The files that conflict the next times a branch is brought up to date. After these nothing does.
    var conflicts: [[String]] = []
    /// How often the next work on a branch leaves the conflict markers where they are.
    var sloppiness = 0
    /// The next calls of a kind that fail, and how.
    var failures: [Kind: [String]] = [:]
    /// Calls of these kinds wait until `release`.
    var holding: Set<Kind> = []
    private var waiting: [(id: Int, kind: Kind, resume: CheckedContinuation<Void, any Error>)] = []
    private var nextWait = 0
    /// GitHub answers with what it knew when it was asked, however long the answer takes.
    var answersLate = false
    /// For pictures and traces: somebody on GitHub merges a pull request once it has been asked about this often.
    var colleagueMergesAfter: Int?
    private var asked: [Int: Int] = [:]
    /// Random failures, for long simulations. Called for every call.
    var isUnlucky: (Kind) -> Bool = { _ in false }

    var held: Int { waiting.count }
    func count(_ kind: Kind) -> Int { counts[kind, default: 0] }

    // MARK: - What an agent, a colleague or the test does

    func work(on branch: String, to size: DiffSize) {
        sizes[branch] = size
        unsaved.insert(branch)
        if marked[branch] != nil, sloppiness > 0 { sloppiness -= 1 } else { marked[branch] = nil }
    }

    /// As if this was there before the app started.
    func remember(_ ticket: Ticket, head: String?) {
        guard let branch = ticket.place?.branch else { return }
        sizes[branch] = DiffSize(files: ticket.additions > 0 ? 3 : 0, additions: ticket.additions, deletions: ticket.deletions)
        heads[branch] = head
        requests[branch] = ticket.pullRequest
        nextRequest = max(nextRequest, (ticket.pullRequest?.number ?? 0) + 1)
    }

    func onGitHub(_ branch: String, _ change: (inout PullRequest) -> Void) {
        if var request = requests[branch] {
            change(&request)
            requests[branch] = request
        }
    }

    func release(_ kind: Kind) {
        let ready = waiting.filter { $0.kind == kind }
        waiting.removeAll { $0.kind == kind }
        for one in ready { one.resume.resume() }
    }

    // MARK: - Workshop

    func prepare(_ project: Project, branch: String, folderName: String) async throws -> Workplace {
        try await begin(.prepare, branch) {
            discarded.remove(branch)
            return Workplace(folder: project.root.appending(path: ".jellyworks/worktrees/\(folderName)"), branch: branch, baseCommit: bases[branch] ?? "base")
        }
    }

    func size(of place: Workplace) async throws -> DiffSize {
        try await begin(.size, place.branch) { sizes[place.branch] ?? DiffSize() }
    }

    func diff(of place: Workplace, limit: Int) async throws -> String {
        try await begin(.diff, place.branch) { "diff of \(heads[place.branch] ?? "nothing")" }
    }

    func commit(_ place: Workplace, message: String, settled: Bool) async throws -> String? {
        try await begin(.commit, place.branch) {
            if !settled, let files = unmerged[place.branch] { throw UnresolvedConflicts(files: files) }
            if let files = marked[place.branch] { throw UnresolvedConflicts(files: files) }
            unmerged[place.branch] = nil
            guard (sizes[place.branch] ?? DiffSize()) != DiffSize() else { return nil }
            if unsaved.remove(place.branch) != nil || heads[place.branch] == nil {
                messages.append(message)
                heads[place.branch] = "commit-\(nextCommit)"
                nextCommit += 1
            }
            return heads[place.branch]
        }
    }

    func check(_ project: Project, _ place: Workplace) async throws -> CheckResult {
        try await begin(.check, place.branch) { checks.isEmpty ? CheckResult(passed: true, tail: "") : checks.removeFirst() }
    }

    func checkWithoutChange(_ project: Project, _ place: Workplace) async throws -> CheckResult? {
        try await begin(.base, place.branch) { changesPackages ? nil : baseChecks.isEmpty ? CheckResult(passed: true, tail: "") : baseChecks.removeFirst() }
    }

    func publish(_ project: Project, _ place: Workplace, title: String, body: String, reviewed: String?, allowing: String?, knowsOpenBase: Bool) async throws -> PullRequest {
        try await begin(.publish, place.branch) {
            guard let head = heads[place.branch] else { throw WorkshopError(message: "There is nothing to push.") }
            guard reviewed == nil || reviewed == head else { throw WorkshopError(message: "The branch changed after it was reviewed.") }
            if let files = starting[place.branch], files.mark != allowing { throw files }
            if let openBase, !knowsOpenBase { throw openBase }
            if strangers.contains(place.branch) { throw MissingCommits(branch: place.branch) }
            (titles[place.branch], bodies[place.branch]) = (title, body)
            if var known = requests[place.branch], known.state == .open {
                // GitHub has to work it out again for a new commit
                if known.head != head { known.isMergeable = nil }
                known.head = head
                requests[place.branch] = known
                return known
            }
            let request = PullRequest(number: nextRequest, url: URL(string: "https://example.test/pull/\(nextRequest)")!, head: head)
            nextRequest += 1
            opened[place.branch, default: 0] += 1
            requests[place.branch] = request
            return request
        }
    }

    func bringUpToDate(_ project: Project, _ place: Workplace, reviewed: String?) async throws -> UpToDate {
        try await begin(.update, place.branch) {
            var updated = place
            let isStranger = strangers.remove(place.branch) != nil, isNew = isStranger || unsaved.contains(place.branch)
            if marked[place.branch] == nil {
                bases[place.branch] = "base-\(count(.update))"
                let files = conflicts.isEmpty ? [] : conflicts.removeFirst()
                if files.isEmpty {
                    heads[place.branch] = "commit-\(nextCommit)"
                    nextCommit += 1
                    unsaved.remove(place.branch)
                } else {
                    (marked[place.branch], unmerged[place.branch]) = (files, files)
                }
            }
            updated.baseCommit = bases[place.branch]!
            let files = marked[place.branch] ?? [], isEmpty = (sizes[place.branch] ?? DiffSize()) == DiffSize()
            return UpToDate(place: updated, conflicts: files, head: files.isEmpty && !isEmpty ? heads[place.branch] : nil, needsReview: isNew && reviewed != nil,
                            isWithGitHub: isStranger && !files.isEmpty)
        }
    }

    func refresh(_ project: Project, _ pullRequest: PullRequest) async throws -> PullRequest {
        let known = requests.values.first { $0.number == pullRequest.number }
        return try await begin(.refresh, nil) {
            if answersLate, let known { return known }
            guard let (branch, now) = requests.first(where: { $0.value.number == pullRequest.number }) else { return pullRequest }
            asked[now.number, default: 0] += 1
            if let limit = colleagueMergesAfter, asked[now.number]! >= limit { onGitHub(branch) { $0.state = .merged } }
            return requests[branch]!
        }
    }

    func merge(_ project: Project, with permit: consuming MergePermit) async throws {
        let request = permit.request
        try await begin(.merge, request.branch) {
            guard request.head == (requests[request.branch]?.head ?? heads[request.branch]) else {
                throw WorkshopError(message: "The branch has moved on since you looked.")
            }
            merged.append(request)
            onGitHub(request.branch) { $0.state = .merged }
        }
    }

    func discard(_ project: Project, _ place: Workplace) async throws {
        try await begin(.discard, place.branch) {
            let isSafe = merged.contains { $0.branch == place.branch }
                || requests[place.branch].map { $0.state == .merged || $0.head == heads[place.branch] } == true && !unsaved.contains(place.branch)
                || (sizes[place.branch] ?? DiffSize()) == DiffSize()
            guard isSafe else { throw WorkshopError(message: "It has work that is nowhere else.") }
            discarded.insert(place.branch)
        }
    }

    private func begin<T>(_ kind: Kind, _ branch: String?, _ work: () throws -> T) async throws -> T {
        counts[kind, default: 0] += 1
        if let branch, !busy.insert(branch).inserted { overlaps.append("\(kind.rawValue) on \(branch)") }
        defer { if let branch { busy.remove(branch) } }
        if holding.contains(kind) { try await wait(kind) } else { await Task.yield() }
        if let reason = failures[kind]?.first {
            failures[kind]!.removeFirst()
            throw WorkshopError(message: reason)
        }
        if isUnlucky(kind) { throw WorkshopError(message: "Bad luck with \(kind.rawValue).") }
        return try work()
    }

    /// Like the real one, a check, a diff or a size ends early when it is cancelled.
    private func wait(_ kind: Kind) async throws {
        let id = nextWait
        nextWait += 1
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { waiting.append((id, kind, $0)) }
        } onCancel: {
            // The engine lives on the main actor, and so does everybody who cancels
            MainActor.assumeIsolated {
                guard let index = waiting.firstIndex(where: { $0.id == id }) else { return }
                waiting.remove(at: index).resume.resume(throwing: CancellationError())
            }
        }
    }
}
