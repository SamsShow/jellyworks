import Foundation

/// The fence around one run: the CLI's settings, and the environment it starts with.
///
/// The shell runs in the CLI's own sandbox. Because these settings come in through `--settings` and say
/// `allowUnsandboxedCommands: false`, the CLI ignores whatever a repository's settings try to open.
nonisolated struct ClaudeFence: Sendable {
    /// Reviewers get less.
    var isReview: Bool
    /// The top folder of the main checkout.
    var root: String
    var worktree: String
    /// The agent's own temporary folder.
    var temporary: String
    /// Downloads of package managers. Only agents use it, so nothing an agent puts there runs anywhere else.
    var packages: String
    /// An empty folder the agent cannot write in.
    var empty: String
    /// Memory folders whose notes may be read.
    var notes: [String] = []
    /// A single file from the app, for example the change to review.
    var handout: String?
    /// Files with keys next to the code in the main checkout, see `KeyFiles`.
    var keyFiles: [String] = []
    /// Where the repository's remotes are.
    var remoteHosts: [String] = []
    /// Lets commands talk to servers on this Mac, their own and the user's. The sandbox cannot tell them apart, so without it an
    /// agent cannot start one for its tests.
    var allowsLocalServers = true
    /// See `Project.approvesCommands`. Changes nothing about the sandbox, only who is asked.
    var approvesCommands = false
    /// Plugins of the user that stay off, see `PluginServers`.
    var pluginsOff: [String] = []
    var home = NSHomeDirectory()

    /// GitHub, GitLab and Bitbucket. Only the app talks to them.
    static let gitHosts = [
        "github.com", "*.github.com", "githubusercontent.com", "*.githubusercontent.com", "ghcr.io", "*.ghe.com",
        "gitlab.com", "*.gitlab.com", "bitbucket.org", "*.bitbucket.org",
    ]
    static let registries = [
        "registry.npmjs.org", "registry.yarnpkg.com", "repo.yarnpkg.com", "npm.jsr.io", "jsr.io", "nodejs.org",
        "pypi.org", "files.pythonhosted.org", "crates.io", "index.crates.io", "static.crates.io", "proxy.golang.org", "sum.golang.org",
        "rubygems.org", "index.rubygems.org", "repo.maven.apache.org", "repo1.maven.org", "plugins.gradle.org", "services.gradle.org",
        "cdn.cocoapods.org", "api.nuget.org", "repo.packagist.org", "packagist.org", "hex.pm", "repo.hex.pm", "pub.dev",
    ]

    /// Where logins, keys and wallets live in the home folder.
    static let logins = [
        ".ssh", ".gnupg", ".netrc", ".git-credentials", ".config/git/credentials", ".config/gh", ".config/glab-cli", ".config/hub", ".local/share/gh",
        ".npmrc", ".yarnrc", ".yarnrc.yml", ".bunfig.toml", ".pypirc", ".config/pip", ".gem/credentials", ".cargo/credentials", ".cargo/credentials.toml",
        ".m2/settings.xml", ".m2/settings-security.xml", ".gradle/gradle.properties", ".nuget/NuGet", ".pub-cache/credentials.json", ".composer/auth.json",
        ".aws", ".azure", ".config/gcloud", ".kube", ".docker", ".config/op", ".terraform.d", ".vault-token", ".config/doctl", ".fly", ".railway",
        ".vercel", ".netlify", ".config/netlify", ".wrangler", ".config/.wrangler", ".supabase", ".config/configstore", ".config/heroku",
        ".config/solana", ".foundry/keystores", ".ethereum", ".sui", ".near-credentials", ".aptos", ".starknet_accounts", ".brownie/accounts",
        ".claude.json", ".claude/.credentials.json", ".codex", ".gemini", ".cursor", ".config/openai", ".local/share/opencode", ".local/share/keyrings", ".password-store",
        ".zsh_history", ".bash_history", ".zsh_sessions", ".python_history", ".node_repl_history", ".psql_history",
        "Library/Keychains", "Library/Cookies", "Library/Safari", "Library/Mail", "Library/Messages", "Library/Containers", "Library/Group Containers",
        "Library/Application Support/Google", "Library/Application Support/BraveSoftware", "Library/Application Support/Arc", "Library/Application Support/Firefox",
        "Library/Application Support/Claude", "Library/Application Support/1Password", "Library/Application Support/Bitwarden",
        "Library/Application Support/com.vercel.cli", "Library/Application Support/Slack", "Library/Application Support/Jellyworks",
        "Library/Preferences/.wrangler", "Library/Preferences/netlify",
    ]

    /// Commands that would act outside the fence. The sandbox stops them too. A rule says so in plain words.
    private static let commands = [
        "git push", "git -C * push", "git -c * push", "git remote add", "git remote set-url", "gh", "hub", "glab", "security", "osascript", "open", "launchctl",
    ]

    /// Closed also when there is no such file yet.
    var unreadable: [String] {
        let usual = [".env", ".env.local", ".dev.vars"].map { "\(root)/\($0)" }
        return Self.logins.map { "\(home)/\($0)" } + usual + keyFiles.filter { !usual.contains($0) }.map(Self.plain)
    }

    /// Signs with a meaning in rules, as in app/[id]/.env, become a "?", which stands for any one sign.
    private static func plain(_ path: String) -> String { String(path.map { canGuard("/\($0)") ? $0 : "?" }) }

    /// The main repository's git folder holds the hooks and settings the user's own git runs. The worktree's
    /// `.git` is a small file that says where that folder is, and must not point anywhere else.
    var unwritable: [String] {
        ["\(root)/.git", "\(worktree)/.git", "\(worktree)/.claude", "\(home)/.claude"] + (isReview ? [worktree] : [])
    }

    /// Only a few characters have a meaning in rules. A folder with one of those could end up outside of them.
    static func canGuard(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.contains { "*?[]{}()\\!\"'`$,".contains($0) || $0.isNewline } && !path.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    var settings: String {
        func rules(_ tool: String, _ paths: [String]) -> [String] { paths.flatMap { ["\(tool)(/\($0))", "\(tool)(/\($0)/**)"] } }
        let sandbox: [String: Any] = [
            "enabled": true, "failIfUnavailable": true, "autoAllowBashIfSandboxed": true, "allowUnsandboxedCommands": false,
            "allowAppleEvents": false, "enableWeakerNetworkIsolation": false, "enableWeakerNestedSandbox": false,
            "network": [
                "allowedDomains": Self.registries, "deniedDomains": Self.gitHosts + remoteHosts.flatMap { [$0, "*.\($0)"] },
                "strictAllowlist": isReview, "allowAllUnixSockets": false, "allowLocalBinding": allowsLocalServers,
            ],
            "filesystem": ["disabled": false, "allowWrite": [packages], "denyWrite": unwritable, "denyRead": unreadable],
            "credentials": ["envVars": Self.apiKeys.map { ["name": $0, "mode": "deny"] }],
        ]
        let permissions: [String: Any] = [
            "allow": notes.map { "Read(/\($0)/**)" } + (handout.map { ["Read(/\($0))"] } ?? []),
            "deny": Self.commands.flatMap { ["Bash(\($0))", "Bash(\($0) *)"] } + rules("Edit", unwritable) + rules("Read", unreadable),
            "blockWritesOutsideWorkingDirectories": true, "disableAutoMode": "disable", "disableBypassPermissionsMode": "disable",
        ]
        // The CLI runs hooks outside its sandbox with all of the user's rights. Many of them start programs of the project,
        // for example a formatter from node_modules, and an agent can put anything there. So no hook runs, whoever it is from.
        var all: [String: Any] = ["sandbox": sandbox, "permissions": permissions, "disableAllHooks": true]
        if !pluginsOff.isEmpty { all["enabledPlugins"] = Dictionary(uniqueKeysWithValues: Set(pluginsOff).map { ($0, false) }) }
        let data = try! JSONSerialization.data(withJSONObject: all, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    /// The CLI has these. Commands do not see them.
    private static let apiKeys = ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_CUSTOM_HEADERS", "GH_TOKEN", "GITHUB_TOKEN", "GITLAB_TOKEN", "NPM_TOKEN", "NODE_AUTH_TOKEN",
                                  // Lets one Claude session talk to another
                                  "CLAUDE_CODE_MESSAGING_TOKEN"]

    /// The CLI itself runs outside the sandbox and looks at pull requests now and then. It gets no GitHub login either: gh
    /// looks in an empty folder, and git has no stored password and no ssh.
    func environment(from inherited: [String: String], cli: String) -> [String: String] {
        var result = LoginNames.without(inherited)
        for (name, value) in inherited where name.hasPrefix("ANTHROPIC_") { result[name] = value }
        for name in result.keys where name.hasPrefix("CLAUDE") || name.hasPrefix("GIT_") || name == "SSH_AUTH_SOCK" { result[name] = nil }
        let folders = [(cli as NSString).deletingLastPathComponent, "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (inherited["PATH"] ?? "").split(separator: ":").map(String.init) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen: Set<String> = []
        result["PATH"] = folders.filter { $0.hasPrefix("/") && seen.insert($0).inserted }.joined(separator: ":")
        result["HOME"] = home
        result["CLAUDE_CODE_TMPDIR"] = temporary
        result.merge([
            "GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0", "GIT_SSH_COMMAND": "/usr/bin/false", "GIT_ASKPASS": "/usr/bin/false", "GH_CONFIG_DIR": empty,
            "GIT_CONFIG_COUNT": "1", "GIT_CONFIG_KEY_0": "credential.helper", "GIT_CONFIG_VALUE_0": "",
            // Some of these files hold logins, so the agent cannot read them and the tools must not trip over that.
            "NPM_CONFIG_USERCONFIG": "/dev/null",
            "npm_config_cache": "\(packages)/npm", "npm_config_store_dir": "\(packages)/pnpm", "YARN_CACHE_FOLDER": "\(packages)/yarn",
            "YARN_GLOBAL_FOLDER": "\(packages)/yarn-berry", "BUN_INSTALL_CACHE_DIR": "\(packages)/bun", "PIP_CACHE_DIR": "\(packages)/pip",
            "UV_CACHE_DIR": "\(packages)/uv", "CARGO_HOME": "\(packages)/cargo", "GOMODCACHE": "\(packages)/go-mod", "GOCACHE": "\(packages)/go-build",
            "COREPACK_HOME": "\(packages)/corepack", "XDG_CACHE_HOME": "\(packages)/other",
        ]) { $1 }
        return result
    }

    /// The hosts of a repository's remotes, read from its git settings.
    static func remoteHosts(root: String) -> [String] {
        guard let config = try? String(contentsOfFile: "\(RemoteLogin.gitFolder(of: root))/config", encoding: .utf8) else { return [] }
        let hosts = config.matches(of: /(?m)^\s*(?:push)?url\s*=\s*(\S+)/).compactMap { GitNames.address(String($0.1))?.host }
        return Set(hosts).filter { $0.wholeMatch(of: /[a-z0-9.\-]+/) != nil }.sorted()
    }
}

/// What the CLI says about its own sandbox before the agent gets a word. The user's settings can hold holes that
/// `--settings` cannot take back, because lists from both are put together.
nonisolated struct SandboxReport: Equatable, Sendable {
    var isOn = false
    var canLeave = true
    /// It names the commands that run outside, also when there are none. Without that nobody knows.
    var isComplete = false
    var outside: [String] = []
    var writable: [String] = []
    var sockets = false

    init(_ answer: [String: Any]) {
        isOn = answer["enabled"] as? Bool ?? false
        canLeave = answer["unsandboxed_fallback"] as? Bool ?? true
        outside = answer["excluded_commands"] as? [String] ?? []
        isComplete = answer["excluded_commands"] is [String]
        let open = answer["restrictions"] as? [String: Any] ?? [:]
        writable = open["fs_allow_write"] as? [String] ?? []
        sockets = open["allow_all_unix_sockets"] as? Bool ?? false || !(open["unix_sockets"] as? [String] ?? []).isEmpty
    }

    /// nil when the fence is closed. Otherwise words for the user, and the agent does not start.
    func problem(expecting packages: String) -> String? {
        if !isOn || canLeave { return "Claude's sandbox is not on, so the agent was not started." }
        let settings = "Agents need a closed sandbox, so this one was not started. Change it in ~/.claude/settings.json."
        if let first = outside.first { return "Your Claude settings let \(Visible.line(first, limit: 60)) run outside the sandbox. \(settings)" }
        if let first = writable.first(where: { $0 != packages }) { return "Your Claude settings let commands write to \(Visible.line(first, limit: 120)). \(settings)" }
        if sockets { return "Your Claude settings let commands talk to other programs. \(settings)" }
        return nil
    }
}
