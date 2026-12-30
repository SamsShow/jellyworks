import Foundation

/// The numbers the floor runs on, and the words that come back often. Times are in seconds.
enum Rules {
    /// How long an agent takes to reach a card before anything happens to it.
    static let fetch = 1.6
    /// How long an agent stays with a card after moving it, so the carry can finish.
    static let carry = 1.6
    /// The lead's pause between two hand outs, so the crew does not leave all at once.
    static let assignPause = 0.9
    /// The lead starts nothing new while this many tickets wait for a reviewer.
    static let reviewQueue = 3
    /// The breaks after the first and the second failure in a row. After the third the user is asked.
    static let breaks = [60.0, 300.0]
    /// After this many rounds of changes, or failed checks in a row, the user is asked.
    static let rounds = 3
    /// The diff is measured at most this often while an agent works.
    static let measure = 2.0
    /// How often GitHub is asked about open pull requests, with the window on screen and without.
    static let poll = 60.0
    static let pollHidden = 300.0
    /// When the plan's limit does not say until when it lasts.
    static let unknownLimit = 30 * 60.0
    /// How much of a change a reviewer is given to read, in characters.
    static let diffLimit = 60_000

    static let activityLimit = 400
    /// Older merged tickets leave the board but stay in the database.
    static let mergedLimit = 200
    static let compactRange = 0.3...0.95

    static let compactingLine = "Compacting the conversation"
    static let reviewLine = "Waiting for a review"
    static let noReviewerLine = "Nobody here reviews"
    static let copyLine = "Getting its own copy of the project"
    static let savingLine = "Saving the work"
    static let mergedLine = "Merged"
    static let pausedLine = "Paused"
    static let troubleLine = "Waits until Claude works again"
    static let nothingLine = "Finished without changes"

    /// What a worker is told when the newest base does not fit its change.
    static func conflictNotes(_ base: String, _ files: [String], withGitHub: Bool = false) -> String {
        let what = withGitHub ? "Somebody pushed commits to this ticket's branch on GitHub, and they conflict with your change. They are merged into your branch now, and these files conflict:"
            : "\(base) has moved on and conflicts with your change. The newest \(base) is merged into your branch now, and these files conflict:"
        let others = withGitHub ? "Those commits were made for this ticket, so keep what they do. Look with git log MERGE_HEAD who made them and why."
            : "Other changes from \(base) that you see are not yours, leave them as they are."
        return """
        \(what)
        \(files.map { "- \($0)" }.joined(separator: "\n"))
        Edit them so that both sides work together, and take out every conflict marker. A file without markers was deleted, renamed or replaced \
        on one side. Look with git status and git log what happened to it, then decide what is right: keep it, change it or delete it. \(others) \
        Do not merge, rebase or commit yourself. The app does that when you are done.
        """
    }

    // What a worker is told when nobody else has notes for it.
    static let carryOn = "Carry on with this ticket."
    static let carryOnAfterQuit = "The app was closed while you worked on this. Look at where you were and carry on."
    static let movedBack = "The user moved this ticket back to Working. Look at the change again and improve it."
}

extension AgentRole {
    var idleLine: String {
        switch self {
        case .lead: "Running the floor"
        case .worker: "Next ticket"
        case .reviewer: "Next review"
        }
    }
}

extension AgentCLI {
    var name: String {
        switch self {
        case .claude: "Claude"
        case .codex: "Codex"
        case .cursor: "Cursor"
        }
    }
}

extension TicketStatus {
    var laneName: String {
        switch self {
        case .todo: "To do"
        case .working: "Working"
        case .review: "In review"
        case .merged: "Merged"
        }
    }
}

extension Brain {
    /// For example "Opus, high thinking".
    var spoken: String {
        let model = model.rawValue.capitalized
        return switch thinking {
        case .auto: model
        case .xhigh: "\(model), extra high thinking"
        default: "\(model), \(thinking.rawValue) thinking"
        }
    }
}

extension Int {
    /// 152400 becomes "152k".
    var inThousands: String { "\(Int((Double(self) / 1000).rounded()))k" }

    /// "1 file", "2 files"
    func of(_ thing: String) -> String { "\(self) \(thing)\(self == 1 ? "" : "s")" }
}

extension String {
    /// The first line, with a full stop at the end.
    var firstSentence: String {
        let line = prefix { !$0.isNewline }.trimmingCharacters(in: .whitespaces)
        return line.last.map { ".!?".contains($0) } == true ? line : line + "."
    }
}

extension Error {
    /// In words for the user.
    var words: String { (self as? WorkshopError)?.message ?? localizedDescription }
    /// Only the user can put it right, so it is not tried again before that.
    var needsUser: Bool { (self as? WorkshopError)?.needsUser ?? false }
}

extension Ticket {
    /// Rests at a stage without a run: no question, no progress, no half finished compacting.
    func settle(_ stage: Stage?, _ line: String?) {
        self.stage = stage
        statusLine = line
        question = nil
        progress = 0
        context?.isCompacting = false
    }

    /// Back on the list, with the work so far still on its branch.
    func shelve(for agentID: String?) {
        settle(nil, nil)
        self.agentID = agentID
        reviewerID = nil
    }

    /// A clean slate, as if nobody had touched it.
    func startOver() {
        settle(nil, nil)
        agentID = nil
        reviewerID = nil
        additions = 0
        deletions = 0
        place = nil
        pullRequest = nil
        summary = nil
        sessionID = nil
        context = nil
        mergedAt = nil
    }

    /// "jw-128", or "jw-128-2" when it was merged before and opened again.
    func folderName(_ generation: Int) -> String { key.lowercased() + (generation > 1 ? "-\(generation)" : "") }

    /// For example "jellyworks/jw-128-fix-scroll-jump-on".
    func branchName(_ generation: Int) -> String {
        let words = title.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        return "jellyworks/" + ([folderName(generation)] + words.prefix(4).map { String($0.prefix(24)) }).joined(separator: "-")
    }
}
