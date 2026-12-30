import Foundation

/// Runs a program so that it cannot do harm with files an agent wrote: a project's tests, and git calls that
/// can start a project's own filters. It has no network, writes only where it is told, cannot read logins,
/// and cannot ask another app to do something for it.
///
/// `sandbox-exec` is what the Claude CLI and other tools use for this too. In a profile the last rule wins.
nonisolated struct ProcessFence: Sendable {
    /// Folders it may write in.
    var writable: [String]
    /// Files and folders inside those that it may not touch.
    var protected: [String] = []
    /// Places inside the protected ones that are open all the same.
    var reopened: [String] = []
    /// Folders it may write in but neither remove, rename nor replace.
    var kept: [String] = []
    /// Readable even if it is in a place where logins are kept.
    var readable: [String] = []
    /// Folders whose files with keys stay closed although the rest can be read, see `KeyFiles`. What is writable is open.
    var guarded: [String] = []
    /// Tests start servers. Only this Mac can be reached.
    var allowsLocalhost = false
    /// New files in the shared temporary folders are fine. What is already there belongs to somebody else.
    var allowsSharedTemporary = false
    var homes: [String]

    static let tool = "/usr/bin/sandbox-exec"

    func wrap(_ command: Command) -> Command {
        var fenced = command
        fenced.tool = Self.tool
        fenced.arguments = ["-p", profile, command.tool] + command.arguments
        return fenced
    }

    var profile: String {
        var rules = [
            "(version 1)", "(allow default)",
            "(deny network*)",
            "(deny file-write*)",
            #"(allow file-write* (literal "/dev/null") (literal "/dev/zero") (literal "/dev/tty") (literal "/dev/dtracehelper") (literal "/dev/ptmx") (regex #"^/dev/(fd/|ttys|pty)"))"#,
            // Apps and services that would act outside the fence are out of reach: opening files and links,
            // Apple events, launchd jobs, preferences, the keychain and the clipboard.
            "(deny mach-lookup)",
            "(allow mach-lookup \(Self.services.map { "(global-name \(quote($0)))" }.joined(separator: " ")))",
            "(deny appleevent-send)", "(deny lsopen)", "(deny job-creation)",
            "(deny signal)", "(allow signal (target same-sandbox))",
            "(deny process-info*)", "(allow process-info* (target same-sandbox))",
        ]
        for home in Set(homes.map(realPath)) where home != "/" {
            let pattern = NSRegularExpression.escapedPattern(for: home)
            rules.append("(deny file-read-data (regex \(quote("^\(pattern)/\\."))) (subpath \(quote("\(home)/Library"))))")
            rules.append("(allow file-read-data \(paths(Self.toolFolders.map { "\(home)/\($0)" })))")
            rules.append("(deny file-read-data \(paths(Self.logins.map { "\(home)/\($0)" })))")
        }
        if allowsSharedTemporary {
            let shared = [Self.temporary, "/private/tmp"]
            rules.append("(allow file-write* \(paths(shared)))")
            let taken = shared.flatMap { folder in
                ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { "\(folder)/\($0)" }
            }
            if !taken.isEmpty { rules.append("(deny file-write* \(paths(taken)))") }
            // The app's own files for other calls, and the list of where the developer tools are.
            let pattern = NSRegularExpression.escapedPattern(for: Self.temporary)
            rules.append("(deny file-write* (regex \(quote("^\(pattern)/(jellyworks-|xcrun_db)"))))")
            // And the folders of other runs, also of those that begin later
            rules.append("(deny file-write* (regex \(quote("^/private/tmp/jw-[0-9]+-"))))")
        }
        let inside = writable.map(realPath)
        if !(inside + readable).isEmpty { rules.append("(allow file-read-data \(paths(inside + readable.map(realPath))))") }
        for folder in guarded.map(realPath) {
            let start = "^\(NSRegularExpression.escapedPattern(for: folder))/"
            rules += KeyFiles.patterns.map { "(deny file-read-data (regex \(quote("\(start)(.*/)?\($0)$"))))" }
            rules.append("(allow file-read-data (regex \(quote("\(start)(.*/)?(\(KeyFiles.samples)|node_modules/.*)$"))))")
        }
        if !guarded.isEmpty, !inside.isEmpty { rules.append("(allow file-read-data \(paths(inside)))") }
        if !inside.isEmpty { rules.append("(allow file-write* \(paths(inside)))") }
        if !protected.isEmpty { rules.append("(deny file-write* \(paths(protected)))") }
        if !reopened.isEmpty { rules.append("(allow file-write* \(paths(reopened)))") }
        rules += kept.map { "(deny file-write-unlink (literal \(quote($0))))" }
        if allowsLocalhost {
            rules.append(#"(allow network-bind network-inbound (local ip "localhost:*"))"#)
            rules.append(#"(allow network-outbound (remote ip "localhost:*"))"#)
            for folder in inside {
                rules.append("(allow network-bind network-inbound (local unix-socket (subpath \(quote(folder)))))")
                rules.append("(allow network-outbound (remote unix-socket (subpath \(quote(folder)))))")
            }
        }
        return rules.joined(separator: "\n")
    }

    /// The user's own temporary folder, not the one an environment variable names.
    static let temporary = realPath(NSTemporaryDirectory())

    private func paths(_ list: [String]) -> String { list.map { "(subpath \(quote($0)))" }.joined(separator: " ") }

    private func quote(_ text: String) -> String {
        "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    /// User names, logging and notifications. None of these acts for the caller.
    private static let services = [
        "com.apple.system.opendirectoryd.libinfo", "com.apple.system.opendirectoryd.membership", "com.apple.system.notification_center",
        "com.apple.system.logger", "com.apple.logd", "com.apple.diagnosticd", "com.apple.bsd.dirhelper",
    ]

    /// Hidden folders of the home folder and its Library are closed, because that is where logins and wallets
    /// live. These are the ones tools need to run.
    private static let toolFolders = [
        ".asdf", ".avm", ".bun", ".cache", ".cargo", ".cocoapods", ".config/git", ".config/mise", ".deno", ".dotnet", ".fnm", ".foundry",
        ".gem", ".gitconfig", ".goenv", ".gradle", ".jenv", ".juliaup", ".local", ".m2", ".mise", ".nargo", ".nix-profile", ".nodenv",
        ".npm", ".npm-global", ".nuget", ".nvm", ".opam", ".pnpm-state", ".pnpm-store", ".profile", ".pub-cache", ".pyenv", ".rbenv",
        ".rustup", ".rvm", ".sdkman", ".svm", ".swiftly", ".swiftpm", ".tool-versions", ".volta", ".yarn", ".zlogin", ".zprofile", ".zshenv",
        "Library/Android", "Library/Application Support/fnm", "Library/Application Support/mise", "Library/Application Support/svm", "Library/Caches", "Library/Developer",
        "Library/Frameworks", "Library/Java", "Library/Python", "Library/org.swift.swiftpm", "Library/pnpm",
    ]
    /// Logins that sit inside those.
    private static let logins = [
        ".cargo/credentials", ".cargo/credentials.toml", ".config/git/credentials", ".foundry/keystores", ".gem/credentials",
        ".gradle/gradle.properties", ".local/share/keyrings", ".local/share/opencode", ".local/state", ".m2/settings.xml",
        ".m2/settings-security.xml", ".nuget/NuGet", ".pub-cache/credentials.json",
    ]
}

/// Which environment variables a project's own commands do not get to see.
nonisolated enum LoginNames {
    /// Patterns the shell understands too, because the user's login files can set them again.
    static let patterns = [
        "*TOKEN*", "*SECRET*", "*PASSWORD*", "*PASSWD*", "*PASSPHRASE*", "*CREDENTIAL*", "*MNEMONIC*", "*APIKEY*", "*COOKIE*",
        "*_KEY", "*_KEYS", "*_KEY_*", "*_PAT", "*_AUTH", "*_AUTH_*", "*_DSN", "GH_*", "GITHUB_*", "AWS_*", "ANTHROPIC*", "OPENAI*", "CLAUDE*",
    ]

    static func without(_ environment: [String: String]) -> [String: String] {
        environment.filter { name, value in
            !patterns.contains { fnmatch($0, name.uppercased(), 0) == 0 } && fnmatch("*://*:*@*", value, 0) != 0
        }
    }

    /// Takes them out again after the login files ran, then runs the first argument.
    static let shellPrelude = """
        for name in ${(k)parameters[(R)*export*]}; do
          case ${(U)name} in \(patterns.joined(separator: "|"))) unset $name ;; *) [[ ${(P)name} == *://*:*@* ]] && unset $name ;; esac
        done
        """
}
