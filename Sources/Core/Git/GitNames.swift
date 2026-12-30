import CryptoKit
import Foundation

/// Names made from words people and agents write, so that git, gh and the file system take them as names only.
nonisolated enum GitNames {
    /// Only branches that start with this are ever made, pushed, merged or deleted.
    static let prefix = "jellyworks/"

    /// Small letters, digits and single dashes. Never empty, never starts with a dash.
    static func slug(_ text: String, limit: Int = 60) -> String {
        let latin = text.applyingTransform(StringTransform("Any-Latin; Latin-ASCII"), reverse: false) ?? text
        let words = latin.lowercased().split { !($0.isASCII && ($0.isLetter || $0.isNumber)) }
        let joined = words.joined(separator: "-").prefix(limit)
        return joined.isEmpty ? "ticket" : joined.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    /// "jellyworks/JW-12: Fix ../it" becomes "jellyworks/jw-12-fix-it".
    static func branch(_ name: String) -> String {
        prefix + slug(name.hasPrefix(prefix) ? String(name.dropFirst(prefix.count)) : name, limit: 100)
    }

    static func isTicketBranch(_ name: String) -> Bool { name.hasPrefix(prefix) && branch(name) == name }

    /// Readable, and the same every time for the same folder.
    static func projectID(name: String, path: String) -> String {
        let hash = SHA256.hash(data: Data(path.utf8)).prefix(5).map { String(format: "%02x", $0) }.joined()
        return "\(slug(name, limit: 40))-\(hash)"
    }

    /// The host and path of a remote address, in the https, ssh and short forms.
    static func address(_ remote: String) -> (host: String, path: String)? {
        let match = remote.firstMatch(of: /^(?:https?|ssh|git|git\+ssh):\/\/(?:[^\/@]*@)?([^\/:]+)(?::\d+)?\/(.+)$/)?.output
            ?? remote.firstMatch(of: /^(?:[^\/@:]+@)?([^\/:@]{2,}):(?!\/\/)\/?(.+)$/)?.output
        guard let match else { return nil }
        return (match.1.lowercased(), String(match.2))
    }

    /// "owner/name" for a repository on GitHub, with the host in front for a company's own ghe.com. nil for anything else.
    static func gitHub(host: String, path: String) -> String? {
        var parts = path.split(separator: "/").map(String.init)
        guard parts.count == 2 else { return nil }
        if parts[1].hasSuffix(".git") { parts[1].removeLast(4) }
        guard parts.allSatisfy({ $0.wholeMatch(of: /[A-Za-z0-9_.][A-Za-z0-9_.\-]*/) != nil && $0 != "." && $0 != ".." }) else { return nil }
        let name = parts.joined(separator: "/")
        if ["github.com", "www.github.com", "ssh.github.com"].contains(host) { return name }
        return host.hasSuffix(".ghe.com") ? "\(host)/\(name)" : nil
    }

    /// The host gh has to be signed in to.
    static func host(of gitHub: String) -> String {
        let parts = gitHub.split(separator: "/")
        return parts.count == 3 ? String(parts[0]) : "github.com"
    }
}
