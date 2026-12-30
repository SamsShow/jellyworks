import Foundation
import Observation

/// Why a ticket waits for the user. Open questions are not in here, they are on the ticket itself.
enum Need: Codable, Equatable, Sendable {
    /// Reviewed and ready. Only the user can merge it.
    case merge
    /// The agent finished without changing anything. These are its words.
    case noChange(String)
    /// The reviewers keep asking for changes. These are the last ones.
    case rounds(String)
    /// The project's check command keeps failing. This is the end of its output.
    case checkFails(String)
    /// The check fails without the change too, so no agent can put it right. This is the end of that output.
    case checkIsBroken(String)
    /// These files start something on the server as soon as they are pushed. Only the user can let them go out.
    case startsOnServer([String])
    /// The user said yes to merging, but it did not happen. This is why.
    case refused(String)
    /// The pull request conflicts with the base branch.
    case conflict
    /// Somebody closed the pull request on GitHub.
    case closed
    /// The user stopped the review.
    case stopped
    /// Something went wrong several times in a row.
    case failed(String)
}

extension Need {
    var isRefusal: Bool { if case .refused = self { true } else { false } }
}

/// What the app itself does with a ticket between two agents.
enum Step: String, Codable, Sendable {
    /// Merge the newest base into the ticket's branch.
    case update
    case commit, check
    /// The check failed. Run it without the change, to see whose fault that is.
    case compare
    case publish
}

/// Where a ticket is in its life, beyond what the card shows. Saved with it, so a quit loses nothing.
struct FlowState: Codable, Equatable, Sendable {
    var need: Need?
    /// Begun, or about to begin. Doing one twice is harmless, so it is simply done again after a restart.
    var step: Step?
    /// For the next build. Kept until that build is finished.
    var notes: String?
    /// What the user told the agent at work, until the agent has read it. If its run ends before that, the next one hears it.
    var untold: [String] = []
    /// Chosen when work first starts, so a new title later does not mean a second branch.
    var branch: String?
    /// What the ticket said when an agent last read it.
    var briefed: String?
    /// The newest commit the app made, which is what the reviewer reads.
    var head: String?
    var files = 0
    /// How often reviewers asked for changes since the user last had a say.
    var rounds = 0
    /// These two count failures in a row.
    var checkFailures = 0
    var failures = 0
    /// The end of the output of a check that failed, until it is known whose fault that is.
    var failedCheck: String?
    /// The base commit and the command for which the check is known to pass without the change.
    var soundBase: String?
    /// The user said to go on without this check command.
    var skippedCheck: String?
    /// The mark of the files the user is asked about, see `StartsOnServer`, and of those the user let go out.
    var askedMark: String?
    var allowedMark: String?
    /// The user is asked about the project and not about this change: GitHub does not protect the base, see `OpenBase`.
    var asksAboutBase: Bool?
    /// Files of an open merge that conflict, from the moment it is known until they are committed. Whoever builds next is told, also
    /// when the user took the ticket away meanwhile.
    var openConflicts: [String]?
    /// They conflict with commits from GitHub on the ticket's own branch, not with the base.
    var conflictsWithGitHub: Bool?
    /// A worker was told about them and has finished since.
    var hasSettled: Bool?
    /// How many conversations there were, and the tokens they used, without those that came from the cache.
    var runs = 0
    var tokens = 0
    /// A reviewer or the user said that the change is good. After an update it is then only checked again, not reviewed.
    var isApproved = false
    /// Brought up to date since GitHub last said that it can be merged. A conflict it still reports may be
    /// old news, so the app does not start over by itself.
    var hasUpdated = false
    /// It is merged for real. The lead still has to carry the card over.
    var isMerged = false
    /// Goes up when a merged ticket is opened again, so it gets a new branch and a new folder.
    var generation = 1

    /// The user had a look, so everything gets a fresh number of tries.
    mutating func startCounting() {
        (rounds, checkFailures, failures) = (0, 0, 0)
        need = nil
    }

    mutating func forgetConflicts() { (openConflicts, conflictsWithGitHub, hasSettled) = (nil, nil, nil) }
}

@Observable final class Flow {
    var state: FlowState
    init(_ state: FlowState = FlowState()) { self.state = state }
}
