import Foundation

extension Factory {
    /// What somebody should know before saying yes to merging this.
    func warnings(for request: MergeRequest) -> [String] {
        guard let ticket = ticket(request.ticketID) else { return [] }
        var words: [String] = []
        if case .refused(let why)? = need(of: ticket) { words.append("It was not merged the last time. \(why)") }
        if let pull = request.pullRequest {
            switch pull.checks {
            case .failed: words.append("The checks on GitHub failed.")
            case .running: words.append("The checks on GitHub are still running.")
            case .none, .passed: break
            }
            if pull.isMergeable == false { words.append("It conflicts with \(request.base), so GitHub will refuse it.") }
            if pull.decision == "CHANGES_REQUESTED" { words.append("Somebody on GitHub asked for changes.") }
            if pull.decision == "REVIEW_REQUIRED" { words.append("GitHub wants a review by a person first.") }
            if pull.isDraft { words.append("It is still a draft on GitHub.") }
            if request.head != flow(ticket).head { words.append("It has commits that nobody here reviewed.") }
        }
        if isCheckSkipped(ticket), let command = project.checkCommand { words.append("You let it go on without \(command).") }
        return words
    }
}
