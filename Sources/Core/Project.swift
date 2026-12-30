import Foundation

// What the engine, the git side, the Claude side and the screens agree on. No UI, no work here.

/// A folder the user picked. Every project has its own board.
struct Project: Codable, Equatable, Identifiable, Sendable {
    /// Made from the path, so the same folder always opens the same board.
    var id: String
    var name: String
    /// The top folder of the main checkout.
    var root: URL
    /// Work starts from here and pull requests go here, for example "main".
    var baseBranch: String
    /// nil for a repository without a remote.
    var remote: String?
    /// "owner/name" when the remote is on GitHub.
    var gitHub: String?
    /// Run before a review, for example "pnpm test". nil runs nothing.
    var checkCommand: String?
    /// Where the remote is, if that is not GitHub, for example "gitlab.com".
    var otherHost: String?
    /// Run once in every new copy of the project before an agent gets it, for example "pnpm install". nil runs nothing.
    var setupCommand: String?
    /// false closes this Mac's own servers for agents. They cannot start one for their tests then. nil means open.
    var allowsLocalServers: Bool?
    /// true says yes to workers' commands without asking the user. They run in the sandbox either way. New sites and pushing
    /// are not part of it, and merging never is. The editing tools still ask about files that can start programs, a command does not. nil means that commands which are hard to read ask.
    var approvesCommands: Bool?
}

/// A ticket's own copy of the project.
struct Workplace: Codable, Equatable, Sendable {
    var folder: URL
    var branch: String
    /// The commit the branch started from. Diffs are measured against it.
    var baseCommit: String
}

struct DiffSize: Codable, Equatable, Sendable {
    var files = 0
    var additions = 0
    var deletions = 0
}

/// What came of bringing a ticket's branch up to date with its base.
struct UpToDate: Equatable, Sendable {
    /// The same place, measured against the newest commit of the base from now on.
    var place: Workplace
    /// Files that conflict. The worker puts them right by editing, and the next `commit` concludes the merge.
    var conflicts: [String]
    /// The branch's newest commit. nil when nothing is left that the base does not have, or while files conflict.
    var head: String?
    /// There is more in it now than the reviewed commit and the base: files that were lying around, or commits from GitHub.
    var needsReview = false
    /// The conflict is with commits that somebody pushed to the ticket's own branch, not with the base.
    var isWithGitHub = false
}

struct CheckResult: Equatable, Sendable {
    var passed: Bool
    /// The last lines of the output, for the worker and the ticket panel.
    var tail: String
    /// Files that changed while the check ran, by its doing or somebody else's. Nobody can tell which, so they were taken
    /// out of the ticket's folder and kept in git.
    var setAside: SetAside?
}

struct SetAside: Equatable, Sendable {
    var files: [String]
    /// The full name to find them by, for example "refs/jellyworks/leftovers/jw-12".
    var ref: String
    /// Files that git cannot take, because nobody may read them or because they are a repository of their own. They are still there.
    var stuck: [String] = []
}

struct PullRequest: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable { case open, merged, closed }
    enum Checks: String, Codable, Sendable { case none, running, passed, failed }
    var number: Int
    var url: URL
    var state: State = .open
    var checks: Checks = .none
    var isDraft = false
    /// Where the review on GitHub stands: "APPROVED", "CHANGES_REQUESTED", "REVIEW_REQUIRED" while a rule still wants one, or nil.
    var decision: String?
    /// false when it conflicts with the base. nil while GitHub works it out.
    var isMergeable: Bool?
    /// The newest commit of the branch on GitHub.
    var head: String
}

enum MergeMethod: String, Codable, CaseIterable, Sendable { case squash, merge, rebase }

/// Exactly what the user is asked about in the merge dialog.
struct MergeRequest: Equatable, Sendable {
    var ticketID: String
    /// nil merges the ticket's branch into the base on this Mac, for projects without GitHub.
    var pullRequest: PullRequest?
    var branch: String
    var base: String
    /// The commit the user looked at. A branch that moved on needs a new question.
    var head: String
    var size: DiffSize
}

/// Proof that the user said yes to one merge request. Nothing merges without one.
///
/// Only `MergeDesk.userSaidYes` makes it, only the button in the merge dialog may call that, and a
/// test reads the sources to keep it that way. It works once.
struct MergePermit: ~Copyable {
    let request: MergeRequest
    let method: MergeMethod
    fileprivate init(_ request: MergeRequest, _ method: MergeMethod) {
        self.request = request
        self.method = method
    }
}

enum MergeDesk {
    static func userSaidYes(to request: MergeRequest, method: MergeMethod) -> MergePermit {
        MergePermit(request, method)
    }
}

/// Everything that touches git, GitHub or the project's own commands. Agents never get to it: the
/// engine calls it. It pushes only ticket branches, never the base, and never with force.
protocol Workshop: AnyObject {
    /// Makes the ticket's worktree, or finds the one it already has with its work still in it.
    func prepare(_ project: Project, branch: String, folderName: String) async throws -> Workplace
    func size(of place: Workplace) async throws -> DiffSize
    /// The change as text for a reviewer, cut off at `limit` characters.
    func diff(of place: Workplace, limit: Int) async throws -> String
    /// Commits whatever the agent left. Returns the newest commit, or nil if there is no change at all.
    /// Throws `UnresolvedConflicts` while files of an open merge still have conflict markers. A file that one side deleted has none,
    /// so before a worker was told about the conflicts and has finished, which is what `settled` says, every one of them is open.
    func commit(_ place: Workplace, message: String, settled: Bool) async throws -> String?
    /// Runs the project's check command, fenced in like an agent.
    func check(_ project: Project, _ place: Workplace) async throws -> CheckResult
    /// The same check in the same folder, but with the files as they were before the ticket. Tells whose fault a failure is. nil
    /// when it could not tell, because the change is about packages and the ones that are installed stay installed.
    func checkWithoutChange(_ project: Project, _ place: Workplace) async throws -> CheckResult?
    /// Pushes the branch and opens its pull request, or updates the one that is there. Throws `StartsOnServer` before anything
    /// is pushed if the change has files in it that the server runs by itself, unless `allowing` is the mark of exactly those.
    /// Throws `MissingCommits` if somebody pushed to the branch, and `OpenBase` if something the push starts could move the base,
    /// unless the user knows that. `reviewed` is the commit the engine saw saved and checked. Nothing else is pushed.
    func publish(_ project: Project, _ place: Workplace, title: String, body: String, reviewed: String?, allowing: String?, knowsOpenBase: Bool) async throws -> PullRequest
    /// Merges what others pushed to the ticket's branch and the newest base into it, in the worktree. Never the other way round.
    /// Doing it twice is harmless. `reviewed` is the commit that was approved, if any.
    func bringUpToDate(_ project: Project, _ place: Workplace, reviewed: String?) async throws -> UpToDate
    func refresh(_ project: Project, _ pullRequest: PullRequest) async throws -> PullRequest
    /// Merges what the permit names. Throws if the branch has moved since the user looked.
    func merge(_ project: Project, with permit: consuming MergePermit) async throws
    /// Removes a worktree whose work is safe elsewhere. Throws rather than lose anything.
    func discard(_ project: Project, _ place: Workplace) async throws
}

/// The worker has not put every conflict right yet, so nothing was committed.
struct UnresolvedConflicts: Error, Equatable, LocalizedError {
    var files: [String]
    var errorDescription: String? { "There are still conflict markers in \(files.joined(separator: ", "))." }
}

/// The change has files in it that GitHub or another server runs as soon as they are pushed, with rights of their own. That could
/// merge something, so only the user can let them go out.
struct StartsOnServer: Error, Equatable, LocalizedError {
    var files: [String]
    /// Stands for these files with exactly this content.
    var mark: String
    var errorDescription: String? { "It changes what runs on the server by itself: \(files.joined(separator: ", "))." }
}

/// The project has workflows that GitHub runs on a pushed branch, with the scripts of that branch. They may be able to write, and
/// nothing on GitHub protects the base from them. The user decides about that once for the project.
struct OpenBase: Error, Equatable, LocalizedError {
    var base: String
    var workflows: [String]
    var errorDescription: String? { "\(base) is not protected on GitHub, and workflows that run on every push could change it." }
}

/// The server has commits of this branch that are not here, so nothing was pushed.
struct MissingCommits: Error, Equatable, LocalizedError {
    var branch: String
    var errorDescription: String? { "\(branch) has commits on GitHub that this Mac does not have. Nothing was pushed, so they are not lost." }
}

/// An error with words for the user.
struct WorkshopError: Error, Equatable, LocalizedError {
    var message: String
    /// Trying again would not help, because only the user can put it right.
    var needsUser = false
    var errorDescription: String? { message }
}
