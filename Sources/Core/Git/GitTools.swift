import Foundation
import Synchronization

/// Where git and gh are, and the surroundings they run in. Tests put a pretend gh and home folder here.
nonisolated struct GitTools: Sendable {
    /// nil when it is not installed.
    var git: String?
    var gh: String?
    var environment: [String: String]

    init(git: String?, gh: String?, environment: [String: String]) {
        self.git = git
        self.gh = gh
        self.environment = Self.quiet(environment)
    }

    /// Looks again every time, so installing gh while the app is open is enough.
    static func find(in inherited: [String: String] = ProcessInfo.processInfo.environment) -> GitTools {
        let home = inherited["HOME"] ?? NSHomeDirectory()
        // An app opened from the Dock has a short PATH. Only full paths: a "." would run what lies in the folder.
        var seen: Set<String> = []
        let folders = (["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
            + (inherited["PATH"]?.split(separator: ":").map(String.init) ?? []) + ["/usr/bin", "/bin", "/usr/sbin", "/sbin"])
            .filter { $0.hasPrefix("/") && seen.insert($0).inserted }
        func first(_ paths: [String]) -> String? { paths.first(where: FileManager.default.isExecutableFile) }

        // /usr/bin/git is a stand in that asks to install the developer tools when they are missing, and it
        // finds the real one through a file in the temporary folder. So the real one is called directly.
        let developer = (try? FileManager.default.destinationOfSymbolicLink(atPath: "/var/db/xcode_select_link"))
        let git = first(folders.filter { $0 != "/usr/bin" }.map { "\($0)/git" }
            + [developer, "/Library/Developer/CommandLineTools", "/Applications/Xcode.app/Contents/Developer"]
            .compactMap { $0 }.map { "\($0)/usr/bin/git" })
        return GitTools(git: git, gh: first(folders.map { "\($0)/gh" }),
                        environment: inherited.merging(["PATH": folders.joined(separator: ":"), "HOME": home]) { $1 })
    }

    var home: String { environment["HOME"] ?? NSHomeDirectory() }

    /// The PATH of the user's own Terminal. Many set it in .zshrc, which only a shell they type in reads, so an
    /// app opened from the Dock would find another node or pnpm than they do. Asked once.
    func shellPath() async -> String? {
        if let known = Self.shellPaths.withLock({ $0[home] }) { return known }
        let output = try? await Command(tool: "/bin/zsh", arguments: ["-lic", "print -r -- \"<path>$PATH</path>\""], folder: home, environment: environment, seconds: 8).run()
        guard let match = output?.text.matches(of: /<path>(.*)<\/path>/).last else { return nil }
        var seen: Set<String> = []
        let path = match.1.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") && seen.insert($0).inserted }.joined(separator: ":")
        guard !path.isEmpty else { return nil }
        Self.shellPaths.withLock { $0[home] = path }
        return path
    }

    /// By home folder.
    private static let shellPaths = Mutex<[String: String]>([:])

    /// Nothing may ask a question, open an editor or a pager, or carry on from another git call.
    private static func quiet(_ environment: [String: String]) -> [String: String] {
        var result = environment.filter { name, _ in
            name == "GIT_SSH_COMMAND"
                || !["GIT_", "CLAUDE", "DYLD_", "GH_REPO", "GH_HOST", "GH_DEBUG", "GH_FORCE_TTY", "SSH_ASKPASS"].contains(where: name.hasPrefix)
        }
        result.merge([
            "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "GCM_INTERACTIVE": "never", "SSH_ASKPASS_REQUIRE": "never",
            "GIT_EDITOR": "/usr/bin/true", "GIT_SEQUENCE_EDITOR": "/usr/bin/true", "GIT_PAGER": "cat", "PAGER": "cat",
            "GIT_OPTIONAL_LOCKS": "0", "GIT_MERGE_AUTOEDIT": "no", "GIT_LFS_SKIP_DOWNLOAD_ERRORS": "1",
            "GH_PROMPT_DISABLED": "1", "GH_NO_UPDATE_NOTIFIER": "1", "GH_NO_EXTENSION_UPDATE_NOTIFIER": "1", "GH_PAGER": "cat",
            "NO_COLOR": "1", "LC_ALL": "en_US.UTF-8",
        ]) { $1 }
        return result
    }
}

/// The real path, with links followed and upper and lower case as on the disk. The path itself if there is nothing.
nonisolated func realPath(_ path: String) -> String {
    guard let found = realpath(path, nil) else { return path }
    defer { free(found) }
    return String(cString: found)
}

/// The real path of something that may not be there yet: every folder and link that is there is followed. Foundation
/// writes /private/tmp in two ways, depending on whether the file exists, so it is no help here.
nonisolated func futurePath(_ path: String, links: Int = 0) -> String {
    if let found = realpath(path, nil) {
        defer { free(found) }
        return String(cString: found)
    }
    let name = (path as NSString).lastPathComponent, parent = (path as NSString).deletingLastPathComponent
    guard path.hasPrefix("/"), parent != path else { return path }
    let folder = futurePath(parent, links: links)
    if name == "." { return folder }
    if name == ".." { return (folder as NSString).deletingLastPathComponent }
    let place = (folder as NSString).appendingPathComponent(name)
    // Writing to a link that leads to nothing makes a file where it leads
    guard links < 32, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: place) else { return place }
    return futurePath(target.hasPrefix("/") ? target : "\(folder)/\(target)", links: links + 1)
}

/// What is at the path itself, without following a link. nil if there is nothing.
nonisolated func fileType(_ path: String) -> FileAttributeType? {
    (try? FileManager.default.attributesOfItem(atPath: path))?[.type] as? FileAttributeType
}
