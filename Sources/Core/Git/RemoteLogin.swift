import Foundation

/// A password or a token in the repository's own git settings, for example in the address of a remote. Agents and the project's
/// check can read those settings, because git does not work without them.
nonisolated enum RemoteLogin {
    /// Words for the user, or nil when there is none. `folder` is the repository's git folder.
    static func problem(in folder: String) -> WorkshopError? {
        let isThere = ["config", "config.worktree"].contains { name in
            (try? String(contentsOfFile: "\(folder)/\(name)", encoding: .utf8)).map(hasLogin) ?? false
        }
        guard isThere else { return nil }
        return WorkshopError(message: "There is a login in \(folder)/config, in the address of a remote or a header, and agents could read it. "
            + "Take it out with \"git remote set-url\", and let git keep it with \"git config --global credential.helper osxkeychain\". Then try again.", needsUser: true)
    }

    static func hasLogin(_ settings: String) -> Bool {
        if settings.contains(/(?i)extraheader\s*=.*authorization/) { return true }
        return settings.matches(of: /:\/\/([^\/\s"@]+)@/).contains { match in
            let parts = match.1.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            if parts.count == 2 { return !parts[1].isEmpty }
            // A token can stand in the place of the name
            return parts[0].contains(/^(gh[a-z]_|github_pat_|glpat-|ATBB)/) || parts[0].count >= 32
        }
    }

    /// The git folder of a checkout, also when it is somewhere else and `.git` is a file that says where.
    static func gitFolder(of root: String) -> String {
        let usual = "\(root)/.git"
        guard fileType(usual) == .typeRegular, let link = try? String(contentsOfFile: usual, encoding: .utf8), link.hasPrefix("gitdir: ") else { return usual }
        let place = String(link.dropFirst(8)).trimmed
        return realPath(place.hasPrefix("/") ? place : "\(root)/\(place)")
    }
}
