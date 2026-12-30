import Foundation

/// Files that look like they hold keys or passwords, by their names alone. One list for everybody who has to know: the first
/// commit of a new project, the sandbox of agents, and the fence around the project's own check.
nonisolated enum KeyFiles {
    private static let names = [
        ".env", ".envrc", ".netrc", ".npmrc", ".pypirc", ".pgpass", ".htpasswd", ".git-credentials", "credentials", "credentials.json", "secrets.json",
        "secrets.yml", "secrets.yaml", "secrets.toml", "master.key", "terraform.tfstate", "token.json", "service-account.json",
        // "env." alone is no sign, because env.ts and env.js are ordinary code
        "env.local", "env.production", "env.prod", "env.staging", "env.development", "env.dev", "env.test",
        ".dev.vars", "id.json", ".yarnrc.yml", "auth.json", "kubeconfig", ".dockercfg", ".s3cfg", ".boto", ".vault_pass",
    ]
    private static let endings = ["pem", "key", "p8", "p12", "pfx", "keystore", "jks", "ppk", "kdbx", "asc", "gpg", "env", "tfvars", "tfvars.json"].map { ".\($0)" } + ["keypair.json", "wallet.json"]
    private static let beginnings = [".env.", ".env-", ".env_", ".dev.vars.", "id_rsa", "id_dsa", "id_ecdsa", "id_ed25519", "serviceaccount", "service-account", "service_account", "client_secret"]
    /// ".env.example" is a sample without secrets.
    private static let harmless = [".example", ".sample", ".template", ".dist", ".pub"]

    static func contains(_ path: String) -> Bool {
        let name = (path.split(separator: "/").last.map(String.init) ?? path).lowercased()
        if harmless.contains(where: name.hasSuffix) { return false }
        return names.contains(name) || endings.contains(where: name.hasSuffix) || beginnings.contains(where: name.hasPrefix)
    }

    // MARK: - For the sandbox

    /// The same as patterns for a file's name. The disk takes .ENV for .env, so each letter counts in both sizes. Several short
    /// ones, because macOS does not read a rule with a long text in it.
    static let patterns: [String] = {
        let all = names.map(anyCase) + endings.map { "[^/]*\(anyCase($0))" } + beginnings.map { "\(anyCase($0))[^/]*" }
        return stride(from: 0, to: all.count, by: 4).map { "(\(all[$0..<min($0 + 4, all.count)].joined(separator: "|")))" }
    }()
    static let samples = "[^/]*(\(harmless.map(anyCase).joined(separator: "|")))"

    private static func anyCase(_ text: String) -> String {
        text.map { $0.isLetter ? "[\($0.lowercased())\($0.uppercased())]" : $0.isNumber || "_-".contains($0) ? String($0) : "\\\($0)" }.joined()
    }

    // MARK: - In a project

    /// Folders that only hold what tools have put there. Certificates in packages are for tests.
    static let machineMade: Set = ["node_modules", ".git", ".jellyworks", ".build", "DerivedData", "Pods", ".venv", "venv", "target", ".next", ".turbo", ".gradle", "__pycache__"]

    /// The key files of the main checkout that a ticket's worktree does not have. One with the same content there is in git, so
    /// it is no secret from an agent. The paths are in the order of the folders, the ones near the top first.
    static func missing(from worktree: String, in root: String, limit: Int = 2000) -> [String] {
        var found: [String] = [], open = [""], next = 0
        while next < open.count, found.count < limit {
            let folder = open[next], start = folder.isEmpty ? "" : "\(folder)/"
            next += 1
            let (folders, keys) = look(in: "\(root)/\(folder)")
            open += folders.sorted().map { start + $0 }
            for path in keys.sorted().map({ start + $0 }) where !FileManager.default.contentsEqual(atPath: "\(root)/\(path)", andPath: "\(worktree)/\(path)") {
                found.append("\(root)/\(path)")
            }
        }
        return Array(found.prefix(limit))
    }

    /// The disk says what each entry is together with its name. Asking for every file by itself takes many times as long, and this
    /// runs before every agent.
    private static func look(in folder: String) -> (folders: [String], keys: [String]) {
        guard let list = opendir(folder) else { return ([], []) }
        defer { closedir(list) }
        var folders: [String] = [], keys: [String] = []
        while let entry = readdir(list) {
            var type = Int32(entry.pointee.d_type)
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: &entry.pointee.d_name) { String(decoding: $0.prefix(length), as: UTF8.self) }
            if type == DT_UNKNOWN {
                // Some network disks do not say
                type = switch fileType("\(folder)/\(name)") { case .typeDirectory: DT_DIR; case .typeRegular: DT_REG; case .typeSymbolicLink: DT_LNK; default: DT_UNKNOWN }
            }
            if type == DT_DIR {
                if name != ".", name != "..", !machineMade.contains(name) { folders.append(name) }
            } else if type == DT_REG || type == DT_LNK, contains(name) {
                keys.append(name)
            }
        }
        return (folders, keys)
    }
}
