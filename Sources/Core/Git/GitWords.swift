import Foundation

/// Turns what git and gh print into words for the user.
nonisolated enum GitWords {
    static func error(_ output: Command.Output, doing what: String) -> WorkshopError {
        let text = output.errors.isEmpty ? output.text : output.errors
        if output.timedOut { return WorkshopError(message: "\(what) took too long and was stopped.") }
        for (signs, words, needsUser) in known where signs.contains(where: { text.localizedCaseInsensitiveContains($0) }) {
            return WorkshopError(message: "\(what) did not work. \(words)", needsUser: needsUser)
        }
        let detail = short(text)
        return WorkshopError(message: detail.isEmpty ? "\(what) did not work." : "\(what) did not work: \(detail)")
    }

    static let signIn = "GitHub CLI is not signed in. Run \"gh auth login\" in Terminal, then try again."
    static let install = "GitHub CLI is not installed. Install it with \"brew install gh\", then run \"gh auth login\"."
    static let noGit = "Git is not installed. Run \"xcode-select --install\" in Terminal, then try again."
    static let noCommits = "This repository has no commits yet. Make a first commit, then try again."
    static let offline = "The server could not be reached. Check your connection."

    /// With `true` nothing gets better by trying again, so the user hears of it at once.
    private static let known: [([String], String, Bool)] = [
        (["Please tell me who you are", "empty ident name", "no email was given", "auto-detect email", "no name was given", "auto-detection is disabled"],
         "Git does not know your name and email yet. Set them with \"git config --global user.name\" and \"git config --global user.email\".", true),
        (["SAML", "SSO"], "The organisation wants you to sign in with SSO. Run \"gh auth refresh\" in Terminal.", true),
        // Without a connection gh can say 401 too, so that alone is tried again
        (["HTTP 401", "Bad credentials"], signIn, false),
        (["gh auth login"], signIn, true),
        (["Permission denied (publickey", "Host key verification failed"], "The server did not accept your SSH key. Try \"git fetch\" in Terminal first.", true),
        (["could not read Username", "terminal prompts disabled", "Authentication failed", "could not read Password"],
         "Git is not signed in to the server. Try \"git fetch\" in Terminal first.", true),
        (["Could not resolve host", "Could not connect to server", "Failed to connect", "error connecting to", "no such host", "Connection refused",
          "Connection timed out", "Operation timed out", "Network is unreachable", "Operation too slow", "i/o timeout", "dial tcp"], offline, false),
        (["Could not resolve to a Repository", "Repository not found", "does not appear to be a git repository"],
         "The repository was not found, or your account has no access to it.", false),
        (["No space left on device"], "The disk is full.", false),
    ]

    /// The part that says something, without git's prefixes and without passwords in addresses.
    static func short(_ text: String, limit: Int = 300) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("hint:") && !$0.hasPrefix("warning:") && !$0.hasPrefix("To ") }
        let joined = lines.map { line in
            ["fatal: ", "error: ", "remote: error: ", "remote: ", "X "].first(where: line.hasPrefix).map { String(line.dropFirst($0.count)) } ?? line
        }.joined(separator: " ")
        let clean = hidingLogins(joined)
        return clean.count > limit ? clean.prefix(limit) + "..." : clean
    }

    /// https://name:password@host becomes https://host.
    static func hidingLogins(_ text: String) -> String {
        text.replacing(/:\/\/[^\/\s@]+@/, with: "://")
    }

    /// Lines that a chat bot on GitHub could take for an order, such as "/approve", "bors r+" or "@mergifyio queue", as code. The app
    /// posts an agent's words with the user's login, and some bots merge when somebody with rights writes that. It also keeps the
    /// text from calling people. Harmless to do twice.
    static func withoutOrders(_ text: String) -> String {
        var isCode = false
        return text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            let start = line.trimmingPrefix(while: \.isWhitespace)
            if start.hasPrefix("```") || start.hasPrefix("~~~") { isCode.toggle(); return String(line) }
            // Bots do not care about code blocks, so orders count in there as well
            if start.contains(/(?i)^([-*+>]\s+)*(\/[a-z][a-z0-9_-]*(\s|$)|@?(bors|homu)\s+\S|@(mergify|mergifyio|dependabot|renovate)\b)/) {
                let words = start.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "`", with: "'")
                return "`\(words)`"
            }
            return isCode ? String(line) : hidingNames(line)
        }.joined(separator: "\n")
    }

    /// "@name" outside of code marks becomes `@name`. A package such as @types/node and an address stay as they are.
    private static func hidingNames(_ line: Substring) -> String {
        guard line.contains("@") else { return String(line) }
        return line.split(separator: "`", omittingEmptySubsequences: false).enumerated().map { index, part in
            index.isMultiple(of: 2) ? String(part).replacing(/(^|[^\w.@\/])(@[A-Za-z0-9][A-Za-z0-9-]*)(?![\w\/@-]|\.\w)/) { "\($0.1)`\($0.2)`" } : String(part)
        }.joined(separator: "`")
    }

    /// The end of a program's output as plain lines, for a worker and for the ticket panel.
    static func tail(_ text: String, lines: Int = 80, characters: Int = 8000) -> String {
        let plain = text.replacing(/\u{1B}(\[[0-9;?]*[ -\/]*[@-~]|\][^\u{07}\u{1B}]*(\u{07}|\u{1B}\\)|[@-Z\\-_])/, with: "")
            .replacingOccurrences(of: "\r\n", with: "\n")
        let rows = plain.split(separator: "\n", omittingEmptySubsequences: false).map { row in
            // A progress line that rewrote itself: only the last version counts.
            String(row.split(separator: "\r").last ?? "")
        }
        let last = rows.suffix(lines).joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return hidingLogins(String(last.suffix(characters)))
    }
}
