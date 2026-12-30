import Foundation

// Everything here happens in new folders with a home folder of their own. "github.com" is a pretend ssh that
// opens a repository next door, and gh is a script that writes down how it was called. Nothing can leave the Mac.

func gitTests(_ t: TestRun) async {
    let groups: [(String, (TestRun) async -> Void)] = [
        ("git: running programs", commandRunTests), ("git: names", gitNameTests), ("git: picking a folder", folderTests),
        ("git: setting git up", setUpTests), ("git: worktrees", worktreeTests), ("git: commits", commitTests), ("git: check command", checkTests),
        ("git: bringing up to date", catchUpTests), ("git: with the engine", togetherTests),
        ("git: pull requests", publishTests), ("git: a push that comes too late", pushRaceTests), ("git: merging on GitHub", gitHubMergeTests), ("git: merging on this Mac", localMergeTests),
        ("git: discarding", discardTests), ("git: files that fight back", tamperTests), ("git: submodules and large files", submoduleTests),
    ]
    for (name, work) in groups { await t.run(name, work) }
    rmdir(realPath(NSTemporaryDirectory()) + "/jw-git-tests")
}

// MARK: - A bench to work on

/// A home folder, a server and a clone of it.
final class GitBench {
    let folder: String
    var tools: GitTools
    lazy var shop = GitWorkshop(tools: self.tools)
    var clone: String { "\(folder)/work/shop" }
    var server: String { "\(folder)/server/acme/shop.git" }

    init(remote: String? = "git@github.com:acme/shop.git") async {
        folder = realPath(NSTemporaryDirectory()) + "/jw-git-tests/" + UUID().uuidString.prefix(8)
        tools = GitTools(git: nil, gh: nil, environment: [:])
        for name in ["home", "bin", "gh", "work", "server/acme"] { make(name) }
        write("home/.gitconfig", "[user]\n\tname = Ann Example\n\temail = ann@example.com\n[init]\n\tdefaultBranch = main\n[core]\n\tsshCommand = \(folder)/bin/ssh\n[protocol \"file\"]\n\tallow = always\n")
        script("bin/ssh", """
            [ "$1" = "-G" ] && { echo "hostname github.com"; exit 0; }
            echo "$@" >> \(folder)/ssh.log
            [ -f \(folder)/offline ] && { echo "ssh: Could not resolve hostname github.com" >&2; exit 255; }
            for last; do :; done
            case "$last" in git-receive-pack*) [ -f \(folder)/race ] && sh \(folder)/race; rm -f \(folder)/race;; esac
            cd \(folder)/server && eval "$last"
            """)
        script("bin/gh", Self.gh(folder))
        let real = GitTools.find()
        tools = GitTools(git: real.git, gh: "\(folder)/bin/gh", environment: ["HOME": "\(folder)/home", "PATH": "\(folder)/bin:/usr/bin:/bin:/usr/sbin:/sbin", "GITHUB_TOKEN": "tok-123"])
        guard let remote else {
            await git("init", "-q", clone, in: folder)
            await commit("a.txt", "one\n", "Start")
            return
        }
        await git("init", "-q", "--bare", server, in: folder)
        await git("init", "-q", clone, in: folder)
        await commit("a.txt", "one\n", "Start")
        await git("remote", "add", "origin", remote)
        await git("push", "-q", server, "main")
        await git("fetch", "-q")
        await git("remote", "set-head", "origin", "main")
    }

    var project: Project {
        Project(id: "shop", name: "shop", root: URL(fileURLWithPath: clone), baseBranch: "main", remote: "origin", gitHub: "acme/shop", checkCommand: nil)
    }
    var localProject: Project {
        var project = project
        project.remote = nil
        project.gitHub = nil
        return project
    }

    func clean() { try? FileManager.default.removeItem(atPath: folder) }

    // Files, by their path in the bench or a full one.
    private func full(_ path: String) -> String { path.hasPrefix("/") ? path : "\(folder)/\(path)" }
    func make(_ path: String) { try? FileManager.default.createDirectory(atPath: full(path), withIntermediateDirectories: true) }
    func write(_ path: String, _ text: String) {
        make(URL(fileURLWithPath: full(path)).deletingLastPathComponent().path)
        try? text.write(toFile: full(path), atomically: true, encoding: .utf8)
    }
    func script(_ path: String, _ body: String) {
        write(path, "#!/bin/sh\n\(body)\n")
        chmod(full(path), 0o755)
    }
    func read(_ path: String) -> String? { try? String(contentsOfFile: full(path), encoding: .utf8) }
    func has(_ path: String) -> Bool { fileType(full(path)) != nil }
    func remove(_ path: String) { try? FileManager.default.removeItem(atPath: full(path)) }

    @discardableResult
    func git(_ arguments: String..., in place: String? = nil) async -> String {
        let output = try? await Command(tool: tools.git ?? GitTools.find().git!, arguments: arguments, folder: place ?? clone,
                                        environment: ["HOME": "\(folder)/home", "PATH": "/usr/bin:/bin"]).run()
        if output?.succeeded != true, !["merge-base", "rev-parse"].contains(arguments.first) { print("    git \(arguments.joined(separator: " ")): \(output?.errors ?? "")") }
        return output?.text.trimmed ?? ""
    }
    func commit(_ file: String, _ text: String, _ message: String, in place: String? = nil) async {
        write("\(place ?? clone)/\(file)", text)
        await git("add", "-A", in: place)
        await git("commit", "-q", "-m", message, in: place)
    }
    /// Somebody else pushes to the server.
    func colleague(_ file: String, _ text: String, branch: String = "main") async {
        let other = "\(folder)/other-\(UUID().uuidString.prefix(4))"
        await git("clone", "-q", "-b", branch, server, other, in: folder)
        await commit(file, text, "From a colleague", in: other)
        await git("push", "-q", "origin", branch, in: other)
    }
    func onServer(_ ref: String) async -> String { await git("rev-parse", "--verify", "--quiet", ref, in: server) }
    func at(_ ref: String) async -> String { await git("rev-parse", "--verify", "--quiet", ref) }

    /// All a user would notice in the main checkout.
    func snapshot() async -> String {
        [await git("status", "--porcelain=v2", "--branch"), await git("stash", "list"), await at("HEAD"), await git("symbolic-ref", "HEAD"),
         await git("config", "--local", "--list"), read("\(clone)/a.txt") ?? "gone"].joined(separator: "\n--\n")
    }

    /// Every call of gh so far, each as one line.
    var calls: [String] { (read("gh/calls") ?? "").split(separator: "\n").map { String($0).trimmed } }

    private static func gh(_ folder: String) -> String {
        """
        S=\(folder)/gh
        line=""; for a; do line="$line $a"; done; printf '%s\\n' "$line" | tr '\\n' ' ' | sed 's/^ //' >> $S/calls; echo >> $S/calls
        say() { [ -f $S/$1 ] && cat $S/$1 || printf %s "$2"; }
        branch=$(say branch "")
        head() { say head "$(git --git-dir=\(folder)/server/acme/shop.git rev-parse --verify --quiet refs/heads/$branch)"; }
        pr() { printf '{"number":7,"url":"https://github.com/acme/shop/pull/7","state":"%s","isDraft":%s,"reviewDecision":"%s","mergeable":"%s","headRefOid":"%s","headRefName":"%s","baseRefName":"%s","isCrossRepository":%s,"statusCheckRollup":%s,"autoMergeRequest":%s,"title":"Old","body":"Old"}' \\
          "$(say state OPEN)" "$(say draft false)" "$(say decision '')" "$(say mergeable MERGEABLE)" "$(head)" "$branch" "$(say base main)" "$(say cross false)" "$(say checks '[]')" "$(say auto null)"; }
        body() { while [ $# -gt 0 ]; do [ "$1" = "--body-file" ] && cp "$2" $S/body; [ "$1" = "--head" ] && printf %s "$2" > $S/branch; shift; done; }
        [ -f $S/down ] && { echo "error connecting to api.github.com" >&2; exit 1; }
        case "$1 $2" in
          "auth status") [ -f $S/signedout ] && { echo "You are not logged into any GitHub hosts. To log in, run: gh auth login" >&2; exit 1; }; echo "Logged in, token gho_abc" ;;
          "pr list") if [ -f $S/exists ]; then echo "[$(pr)]"; else echo "[]"; fi ;;
          "pr create") body "$@"; touch $S/exists; echo "https://github.com/acme/shop/pull/7" ;;
          "pr edit") body "$@" ;;
          "pr view") pr ;;
          "api graphql") say queue false ;;
          "api --hostname") [ -f $S/nobody ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }
            case "$*" in */rules/branches/*) say rules false ;; */protection*) [ -f $S/norights ] && { echo "gh: Not Found (HTTP 404)" >&2; exit 1; }; say asks true ;; */permissions/workflow*) say rights read ;; */branches/*) say protected true ;; esac ;;
          "pr merge") case "$*" in *--disable-auto*) rm -f $S/auto; exit 0;; esac
            [ -f $S/refuse ] && { cat $S/refuse >&2; exit 1; }
            [ -f $S/later ] && { printf '{"enabledAt":"now"}' > $S/auto; exit 0; }
            case "$*" in *"--match-head-commit $(head)"*) printf MERGED > $S/state ;; *) echo "Head branch was modified. Review and try the merge again." >&2; exit 1 ;; esac ;;
          *) echo "unexpected: $*" >&2; exit 9 ;;
        esac
        """
    }
}

/// The words of the refusal, or nil if it went through.
private func refusal(_ work: () async throws -> Void) async -> String? {
    do {
        try await work()
        return nil
    } catch {
        return error.localizedDescription
    }
}

extension TestRun {
    func refuses(_ part: String, _ name: String, _ work: () async throws -> Void) async {
        let words = await refusal(work)
        check(words?.contains(part) == true, "\(name), found \(words ?? "no refusal")")
        if let words { check(!words.contains("\u{2014}") && !words.contains("fatal:"), "\(name): plain words") }
    }

    func works<T>(_ name: String, _ work: () async throws -> T) async -> T? {
        do {
            let result = try await work()
            check(true, name)
            return result
        } catch {
            check(false, "\(name): \(error)")
            return nil
        }
    }
}

// MARK: - Programs and names

func commandRunTests(_ t: TestRun) async {
    func run(_ line: String, seconds: Double = 10, keep: Command.Keep = .first(1 << 20), joins: Bool = false, ends: Bool = false) async -> Command.Output? {
        try? await Command(tool: "/bin/sh", arguments: ["-c", line, "sh", "a b; echo no"], folder: "/private/tmp", environment: ["X": "y z"],
                           seconds: seconds, keep: keep, joinsErrors: joins, endsLeftovers: ends).run()
    }
    let simple = await run("echo \"$1 $X\"; pwd; echo bad >&2; exit 3")
    t.equal(simple?.text, "a b; echo no y z\n/private/tmp\n", "arguments, environment and folder arrive as they are")
    t.equal(simple?.errors, "bad\n", "errors are kept apart")
    t.equal(simple?.code, 3, "exit code")
    t.equal(await run("echo a; echo b >&2; echo c", joins: true)?.text, "a\nb\nc\n", "or joined in order")
    t.equal(await run("cat; echo end")?.text, "end\n", "there is no input to wait for")
    t.equal(await run("(: < /dev/tty) 2>/dev/null; echo $?")?.text, "1\n", "and no terminal to ask on")

    let big = await run("dd if=/dev/zero bs=1048576 count=6 2>/dev/null | tr '\\0' x; dd if=/dev/zero bs=1048576 count=6 2>/dev/null | tr '\\0' e >&2; echo end", keep: .first(1000))
    t.equal(big?.text, String(repeating: "x", count: 1000), "a flood on both ends does not block, and only the start is kept")
    t.check(big?.wasCut == true && big?.succeeded == true, "and it says so")
    t.check(await run("seq 1 200000", keep: .last(1000))?.text.hasSuffix("199999\n200000\n") == true, "or the end")

    var start = ProcessInfo.processInfo.systemUptime
    func took() -> Double { ProcessInfo.processInfo.systemUptime - start }
    let slow = await run("echo first; sleep 30 & sleep 30", seconds: 0.4)
    t.check(slow?.timedOut == true && slow?.succeeded == false && slow?.text == "first\n" && took() < 4, "time limit")
    start = ProcessInfo.processInfo.systemUptime
    let stubborn = await run("trap '' TERM; while :; do sleep 0.1; done", seconds: 0.2)
    t.check(stubborn?.timedOut == true && took() < 5, "also for one that will not listen")
    start = ProcessInfo.processInfo.systemUptime
    t.check(await run("sleep 20 & echo gone")?.text == "gone\n" && took() < 3, "does not wait for what it left behind")

    let mark = realPath(NSTemporaryDirectory()) + "/jw-mark-\(UUID().uuidString)"
    _ = await run("(sleep 0.7; touch \(mark)) & echo", ends: true)
    try? await Task.sleep(for: .seconds(1))
    t.check(fileType(mark) == nil, "and can end what was left behind")

    start = ProcessInfo.processInfo.systemUptime
    let task = Task { try await Command(tool: "/bin/sleep", arguments: ["30"], folder: "/", environment: [:]).run() }
    try? await Task.sleep(for: .milliseconds(200))
    task.cancel()
    let cancelled = await task.result
    t.check((try? cancelled.get()) == nil && took() < 3, "can be cancelled")
    await t.refuses("Could not start nothing", "a missing program") { _ = try await Command(tool: "/nothing", arguments: [], folder: "/", environment: [:]).run() }
    await t.refuses("Could not start echo", "a missing folder") { _ = try await Command(tool: "/bin/echo", arguments: [], folder: "/nothing", environment: [:]).run() }

    let env = GitTools(git: nil, gh: nil, environment: ["GIT_DIR": "/x", "CLAUDE_CODE": "1", "HOME": "/h", "GH_REPO": "a/b", "DYLD_INSERT_LIBRARIES": "x"]).environment
    t.check(env["GIT_DIR"] == nil && env["CLAUDE_CODE"] == nil && env["GH_REPO"] == nil && env["DYLD_INSERT_LIBRARIES"] == nil && env["HOME"] == "/h", "nothing from another call leaks in")
    t.check(env["GIT_TERMINAL_PROMPT"] == "0" && env["GH_PROMPT_DISABLED"] == "1", "nobody asks questions")
    t.check(!GitTools.find(in: ["PATH": ".:bin:/usr/bin", "HOME": "/h"]).environment["PATH"]!.split(separator: ":").contains { !$0.hasPrefix("/") }, "only full paths in PATH")

    t.equal(GitWords.tail("\u{1B}[31mred\u{1B}[0m\r\n10%\r50%\rdone\nhttps://me:pw@host/x\n"), "red\ndone\nhttps://host/x", "output without colours, rewrites and passwords")
    t.equal(GitWords.tail((1...200).map(String.init).joined(separator: "\n"), lines: 2), "199\n200", "only the end")
}

func gitNameTests(_ t: TestRun) async {
    t.equal(GitNames.branch("jellyworks/JW-12: Fix ../the \"thing\"~^:?*[ now"), "jellyworks/jw-12-fix-the-thing-now", "cleaned for git")
    t.equal(GitNames.branch("--upload-pack=evil"), "jellyworks/upload-pack-evil", "never an option")
    t.equal(GitNames.branch("jellyworks/Größe für Käse"), "jellyworks/grosse-fur-kase", "other alphabets")
    t.equal(GitNames.branch("jellyworks/🍓"), "jellyworks/ticket", "never empty")
    t.check(GitNames.branch(String(repeating: "word ", count: 90)).count < 115, "never too long")
    for name in ["main", "jellyworks/", "jellyworks/a b", "jellyworks/../main", "jellyworks/a:main", "jellyworks/-x", "+jellyworks/a", "jellyworks/a.lock", "Jellyworks/a"] {
        t.check(!GitNames.isTicketBranch(name), "\(name) is no ticket branch")
    }
    t.check(GitNames.isTicketBranch("jellyworks/jw-1-fix"), "but this is one")

    let none = GitTools(git: nil, gh: nil, environment: ["HOME": "/nowhere"])
    for address in ["https://github.com/acme/shop.git", "https://github.com/acme/shop", "https://github.com/acme/shop/", "https://me:tok@github.com/acme/shop.git", "git@github.com:acme/shop.git",
                    "github.com:acme/shop", "ssh://git@github.com/acme/shop.git", "ssh://git@ssh.github.com:443/acme/shop.git", "git://github.com/acme/shop.git", "https://GitHub.com/acme/shop"] {
        t.equal(await FolderInspector.gitHub(of: address, tools: none), "acme/shop", address)
    }
    for address in ["https://gitlab.com/acme/shop.git", "git@example.com:acme/shop.git", "/srv/github.com/acme/shop", "https://github.com.evil.com/acme/shop", "https://evil.com/github.com/acme/shop", "https://github.com/acme/shop/more", "ext::sh -c x", "https://github.com/acme/--x y"] {
        t.equal(await FolderInspector.gitHub(of: address, tools: none), nil, address)
    }
    t.equal(await FolderInspector.gitHub(of: "https://acme.ghe.com/team/shop", tools: none), "acme.ghe.com/team/shop", "a company's own GitHub")
    t.equal(GitNames.host(of: "acme.ghe.com/team/shop"), "acme.ghe.com", "and its host")
    let id = GitNames.projectID(name: "My Shop", path: "/a/My Shop")
    t.check(id.hasPrefix("my-shop-") && id.count == 18 && id == GitNames.projectID(name: "My Shop", path: "/a/My Shop") && id != GitNames.projectID(name: "My Shop", path: "/b/My Shop"), "a stable id per folder")
}

// MARK: - Picking a folder

func folderTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    func inspect(_ path: String) async -> FolderFinding { await FolderInspector.inspect(URL(fileURLWithPath: path.hasPrefix("/") ? path : "\(bench.folder)/\(path)"), tools: bench.tools) }
    func problem(_ finding: FolderFinding) -> String { if case .problem(let words) = finding { words } else { "\(finding)" } }

    await bench.commit("package.json", #"{"scripts":{"test":"vitest"}}"#, "Package")
    bench.write("\(bench.clone)/pnpm-lock.yaml", "")
    guard case .repository(let project) = await inspect("work/shop") else { return t.check(false, "finds the repository") }
    t.equal(project, Project(id: GitNames.projectID(name: "shop", path: bench.clone), name: "shop", root: URL(fileURLWithPath: bench.clone, isDirectory: true),
                             baseBranch: "main", remote: "origin", gitHub: "acme/shop", checkCommand: "pnpm test"), "a repository, filled in")
    bench.make("\(bench.clone)/src/deep")
    await bench.git("worktree", "add", "-q", "-b", "side", "\(bench.folder)/side tree")
    for place in ["work/shop/src/deep", "work/shop/.git", "work/shop/.git/refs", "side tree", "WORK/Shop"] {
        t.equal(await inspect(place), .repository(project), "\(place) opens the main checkout")
    }
    await bench.git("remote", "set-url", "origin", "git@work-github:acme/shop.git")
    t.check(GitNames.address("git@work-github:acme/shop.git")?.host == "work-github", "a name from the ssh settings is a host")

    // Without a remembered HEAD the server is asked, and without a server the usual names are tried.
    await bench.git("remote", "set-url", "origin", "git@github.com:acme/shop.git")
    await bench.git("branch", "release", "main")
    await bench.git("push", "-q", bench.server, "release")
    await bench.git("symbolic-ref", "HEAD", "refs/heads/release", in: bench.server)
    await bench.git("remote", "set-head", "origin", "-d")
    if case .repository(let found) = await inspect("work/shop") { t.equal(found.baseBranch, "release", "base from the server") }
    bench.write("offline", "")
    if case .repository(let found) = await inspect("work/shop") { t.equal(found.baseBranch, "main", "base without a server") }
    bench.remove("offline")
    await bench.git("branch", "jellyworks/jw-1", "main")
    await bench.git("fetch", "-q")
    t.equal(Set(try! await FolderInspector.baseBranches(of: project, tools: bench.tools)), ["main", "release"], "branches to choose from, without the tickets' and local ones")
    t.equal(try! await FolderInspector.baseBranches(of: project, tools: bench.tools).first, "main", "the chosen one first")
    t.check(try! await FolderInspector.baseBranches(of: bench.localProject, tools: bench.tools).contains("side"), "local ones without GitHub")

    t.equal(await inspect("work"), .repositories([URL(fileURLWithPath: bench.clone, isDirectory: true)]), "a folder with repositories in it")
    t.check(problem(await inspect("server/acme/shop.git")).contains("no files checked out"), "a bare repository")
    t.check(problem(await inspect("home")).contains("more than one project"), "the home folder")
    t.check(problem(await inspect("nothing")).contains("not a folder"), "nothing there")
    await bench.git("init", "-q", "\(bench.folder)/empty", in: bench.folder)
    t.check(problem(await inspect("empty")).contains("no commits yet"), "a repository without commits")

    // Settings files in git must not swallow every folder of the home folder.
    await bench.git("init", "-q", "\(bench.folder)/home", in: bench.folder)
    await bench.commit("x", "x", "Dotfiles", in: "\(bench.folder)/home")
    bench.write("home/notes/a.txt", "a")
    if case .plain(let plain) = await inspect("home/notes") { t.equal(plain.files, 1, "a folder in a home folder that is a repository") } else { t.check(false, "a home folder in git is not the project") }
    t.check(problem(await inspect("home")).contains("home folder"), "and it cannot be opened itself")

    let alone = await GitBench(remote: nil)
    defer { alone.clean() }
    if case .repository(let found) = await FolderInspector.inspect(URL(fileURLWithPath: alone.clone), tools: alone.tools) {
        t.check(found.remote == nil && found.gitHub == nil && found.baseBranch == "main" && found.checkCommand == nil, "a repository without a remote")
    } else { t.check(false, "a repository without a remote opens") }

    // GitHub CLI
    t.equal(await FolderInspector.gitHubProblem(for: project, tools: bench.tools), nil, "gh is signed in")
    t.equal(bench.calls.last, "auth status --active --hostname github.com", "asked for the right host")
    bench.write("gh/signedout", "")
    t.equal(await FolderInspector.gitHubProblem(for: project, tools: bench.tools), GitWords.signIn, "not signed in")
    bench.write("gh/down", "")
    t.check(await FolderInspector.gitHubProblem(for: project, tools: bench.tools)?.contains("could not be reached") == true, "offline is not signed out")
    var without = bench.tools
    without.gh = nil
    t.equal(await FolderInspector.gitHubProblem(for: project, tools: without), GitWords.install, "not installed")
    t.equal(await FolderInspector.gitHubProblem(for: bench.localProject, tools: without), nil, "not needed")

    // Check commands
    let samples: [([String: String], String?)] = [
        (["package.json": #"{"scripts":{"test":"echo \"Error: no test specified\" && exit 1"}}"#], nil),
        (["package.json": #"{"scripts":{"test":"jest"}}"#], "npm test"), (["package.json": #"{"scripts":{"test":"jest"}}"#, "yarn.lock": ""], "yarn test"),
        (["package.json": #"{"scripts":{"test":"jest"}}"#, "bun.lockb": ""], "bun run test"), (["package.json": #"{"packageManager":"pnpm@9.1.0","scripts":{"test":"jest"}}"#], "pnpm test"),
        (["package.json": #"{"scripts":{"lint":"eslint ."}}"#], "npm run lint"), (["package.json": "{", "Cargo.toml": ""], "cargo test"), (["Package.swift": ""], "swift test --disable-sandbox"),
        (["go.mod": ""], "go test ./..."), (["pyproject.toml": "pytest", "uv.lock": ""], "uv run --offline pytest"), (["Makefile": "all:\ntest: all\n"], "make test"), (["readme.md": "test:"], nil),
    ]
    for (index, sample) in samples.enumerated() {
        for (name, text) in sample.0 { bench.write("sample\(index)/\(name)", text) }
        t.equal(CheckSuggestion.find(in: "\(bench.folder)/sample\(index)"), sample.1, "check command for \(sample.0.keys.sorted().joined(separator: ", "))")
    }
}

func setUpTests(_ t: TestRun) async {
    let bench = await GitBench(remote: nil)
    defer { bench.clean() }
    let place = URL(fileURLWithPath: "\(bench.folder)/plain")
    for (name, text) in [".gitignore": "node_modules\n", "index.js": "1", "node_modules/x/a.js": "1", ".env": "KEY=1", ".env.example": "KEY=", "certs/server.pem": "x", "odd *[name].txt": "x"] { bench.write("plain/\(name)", text) }
    await bench.git("init", "-q", "\(bench.folder)/plain/vendor/lib", in: bench.folder)
    guard case .plain(let plain) = await FolderInspector.inspect(place, tools: bench.tools) else { return t.check(false, "a plain folder") }
    t.equal(plain.files, 6, "counts what the first commit takes, without ignored files")
    t.equal(plain.secrets.sorted(), [".env", "certs/server.pem"], "warns about secrets")
    t.check(!bench.has("plain/.git"), "looking leaves nothing behind")

    // A broken setup leaves the folder as it was.
    let settings = bench.read("home/.gitconfig") ?? ""
    bench.write("home/.gitconfig", "")
    await t.refuses("does not know your name", "nobody to commit as") { _ = try await FolderInspector.setUp(plain, tools: bench.tools) }
    t.check(!bench.has("plain/.git") && bench.read("plain/.env") == "KEY=1", "and nothing is left of it")
    bench.write("home/.gitconfig", settings)

    guard let project = await t.works("sets git up", { try await FolderInspector.setUp(plain, leavingOut: [".env", "odd *[name].txt"], tools: bench.tools) }) else { return }
    t.check(project.baseBranch == "main" && project.remote == nil, "and opens it")
    t.equal(await bench.git("ls-files", in: place.path).split(separator: "\n").sorted(), [".env.example", ".gitignore", "certs/server.pem", "index.js"], "with the files that were not left out")
    t.equal(await bench.git("log", "--format=%an %s", in: place.path), "Ann Example First commit", "by the user")
    t.equal(await bench.git("status", "--porcelain", in: place.path), "", "and clean")
    await t.refuses("has changed", "not twice") { _ = try await FolderInspector.setUp(plain, tools: bench.tools) }
}

// MARK: - Worktrees and commits

func worktreeTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    // The user is in the middle of something.
    bench.write("\(bench.clone)/a.txt", "unsaved\n")
    bench.write("\(bench.clone)/new.txt", "new\n")
    let before = await bench.snapshot(), old = await bench.at("main")
    await bench.colleague("b.txt", "two\n")

    guard let place = await t.works("prepare", { try await shop.prepare(project, branch: "jellyworks/JW-1: Fix it", folderName: "JW-1") }) else { return }
    t.equal(place.branch, "jellyworks/jw-1-fix-it", "a clean branch name")
    t.equal(place.folder.path, "\(bench.clone)/.jellyworks/worktrees/jw-1", "in the project's own folder")
    let newest = await bench.onServer("main")
    t.check(place.baseCommit == newest && newest != old, "from the newest commit on the server")
    t.check(bench.has("\(place.folder.path)/b.txt") && bench.read("\(place.folder.path)/a.txt") == "one\n", "with its files, not the unsaved ones")
    t.equal(await bench.snapshot(), before, "the main checkout did not notice")
    t.check(bench.read("\(bench.clone)/.git/info/exclude")?.contains("\n.jellyworks/\n") == true, "kept out of git")
    t.equal(await bench.git("config", "--get-regexp", "^branch.jellyworks", in: nil), "", "the branch follows nothing, so a stray push goes nowhere")

    bench.write("\(place.folder.path)/work.txt", "half done")
    await bench.colleague("c.txt", "three\n")
    t.equal(await t.works("prepare again") { try await shop.prepare(project, branch: place.branch, folderName: "JW-1") }, place, "finds the same place with the commit it started from")
    t.equal(bench.read("\(place.folder.path)/work.txt"), "half done", "and the work in it")
    let excluded = bench.read("\(bench.clone)/.git/info/exclude")?.components(separatedBy: ".jellyworks/").count
    t.equal(excluded, 2, "excluded once")

    _ = try? await shop.commit(place, message: "Half")
    bench.remove(place.folder.path)
    let back = await t.works("prepare after the folder was deleted") { try await shop.prepare(project, branch: place.branch, folderName: "JW-1") }
    t.check(back == place && bench.read("\(place.folder.path)/work.txt") == "half done", "the branch still has the work")

    bench.write("offline", "")
    await bench.git("update-ref", "refs/remotes/origin/main", newest)
    let offline = await t.works("prepare offline") { try await bench.shop.prepare(project, branch: "jellyworks/jw-2", folderName: "jw-2") }
    t.equal(offline?.baseCommit, newest, "from the base as it was last seen")
    bench.remove("offline")

    // Several at once, as autopilot does.
    let more = GitWorkshop(tools: bench.tools)
    let tasks = (10..<14).map { number in Task { try? await more.prepare(project, branch: "jellyworks/jw-\(number)", folderName: "jw-\(number)") } }
    var places: [Workplace?] = []
    for task in tasks { places.append(await task.value) }
    t.equal(Set(places.compactMap { $0?.branch }).count, 4, "four at the same time")

    bench.write("\(bench.clone)/.jellyworks/worktrees/jw-3/mine.txt", "mine")
    await t.refuses("is in the way", "a folder that is something else") { _ = try await shop.prepare(project, branch: "jellyworks/jw-3", folderName: "jw-3") }
    t.check(bench.has("\(bench.clone)/.jellyworks/worktrees/jw-3/mine.txt"), "it is still there")
    await t.refuses("belongs to jellyworks/jw-1", "a folder of another ticket") { _ = try await shop.prepare(project, branch: "jellyworks/jw-2", folderName: "jw-1") }
    await bench.git("worktree", "add", "-q", "--no-track", "-b", "jellyworks/jw-4", "\(bench.folder)/elsewhere", "origin/main")
    await t.refuses("is checked out in \(bench.folder)/elsewhere", "a branch that is open elsewhere") { _ = try await shop.prepare(project, branch: "jellyworks/jw-4", folderName: "jw-4") }
    var wrong = project
    wrong.baseBranch = "gone"
    await t.refuses("does not exist", "a base that is gone") { _ = try await shop.prepare(wrong, branch: "jellyworks/jw-5", folderName: "jw-5") }
    await bench.git("init", "-q", "\(bench.folder)/empty", in: bench.folder)
    var empty = bench.localProject
    empty.root = URL(fileURLWithPath: "\(bench.folder)/empty")
    await t.refuses("no commits yet", "a repository without commits") { _ = try await shop.prepare(empty, branch: "jellyworks/jw-1", folderName: "jw-1") }
    t.equal(await bench.snapshot(), before, "after all of it the main checkout is as it was")

    // Without GitHub, tickets are merged here, so the local base counts.
    let local = await GitBench()
    defer { local.clean() }
    var gitLab = local.project
    gitLab.gitHub = nil
    await local.commit("mine.txt", "x", "Merged here")
    t.equal(try? await local.shop.prepare(gitLab, branch: "jw-1", folderName: "jw-1").baseCommit, await local.at("main"), "from the local base if that has more")
}

func commitTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop
    // Hooks of the user, the repository and a folder in it. None may run.
    for path in [".git/hooks/pre-commit", ".git/hooks/post-checkout", ".git/hooks/post-commit", ".git/hooks/reference-transaction", ".husky/pre-commit"] {
        bench.script("\(bench.clone)/\(path)", "touch \(bench.folder)/HOOK; exit 1")
    }
    await bench.git("config", "core.hooksPath", ".husky")
    await bench.git("config", "core.fsmonitor", "\(bench.clone)/.git/hooks/pre-commit")
    guard let place = await t.works("prepare", { try await shop.prepare(bench.project, branch: "jw-1", folderName: "jw-1") }) else { return }
    let tree = place.folder.path

    t.equal(try? await shop.size(of: place), DiffSize(), "nothing yet")
    t.equal(try? await shop.commit(place, message: "Nothing"), .some(nil), "nothing to commit")
    t.equal(await bench.at(place.branch), place.baseCommit, "and no empty commit")

    bench.write("\(tree)/a.txt", "one\ntwo\n")
    bench.write("\(tree)/deep/new file ü.txt", "1\n2\n3\n")
    bench.write("\(tree)/-rf", "x\n")
    t.equal(try? await shop.size(of: place), DiffSize(files: 3, additions: 5, deletions: 0), "counts new files too")
    t.equal(await bench.git("status", "--porcelain", in: tree).split(separator: "\n").count, 3, "without staging anything")
    t.check((try? FileManager.default.contentsOfDirectory(atPath: "\(bench.clone)/.git/worktrees/jw-1"))?.contains { $0.hasPrefix("jellyworks-") } == false, "or leaving anything")
    let head = await t.works("commit") { try await shop.commit(place, message: "Fix \"it\" $(touch \(bench.folder)/SHELL)\n\nMore words") }
    t.equal(head ?? nil, await bench.at(place.branch), "returns the newest commit")
    t.equal(await bench.git("log", "-1", "--format=%an <%ae>|%cn|%B", place.branch), "Ann Example <ann@example.com>|Ann Example|Fix \"it\" $(touch \(bench.folder)/SHELL)\n\nMore words", "by the user, with the message as it was")
    t.equal(await bench.git("status", "--porcelain", in: tree), "", "everything is in it")
    t.equal(try? await shop.size(of: place), DiffSize(files: 3, additions: 5, deletions: 0), "the size stays")
    t.equal(try? await shop.commit(place, message: "Again"), head ?? nil, "nothing new returns the same commit")

    let diff = try? await shop.diff(of: place, limit: 100_000)
    t.check(diff?.contains("+two") == true && diff?.contains("deep/new file ü.txt") == true && diff?.contains("3 files changed") == true, "the change as text")
    let short = try? await shop.diff(of: place, limit: 300)
    t.check(short.map { $0.count <= 300 && $0.contains("Cut off here") } == true, "cut off")
    t.equal(try? await shop.diff(of: place, limit: 10).count, 10, "however short")

    // The agent committed by itself, on a branch it made.
    await bench.git("checkout", "-q", "-b", "mine", in: tree)
    await bench.git("config", "--unset", "core.hooksPath")
    await bench.git("config", "--unset", "core.fsmonitor")
    for name in ["pre-commit", "post-checkout", "post-commit", "reference-transaction"] { bench.remove("\(bench.clone)/.git/hooks/\(name)") }
    bench.remove("HOOK")
    await bench.commit("agent.txt", "x\n", "By the agent", in: tree)
    let next = (try? await shop.commit(place, message: "Take it over")) ?? nil
    t.check(await bench.git("ls-tree", "--name-only", place.branch).contains("agent.txt"), "work on another branch comes along")
    t.equal(await bench.git("symbolic-ref", "HEAD", in: tree), "refs/heads/\(place.branch)", "and the worktree is back on its own")
    t.equal(await bench.git("rev-parse", "\(place.branch)^"), head ?? nil, "on top of what was there")
    t.check(next != nil, "with a commit")

    bench.write("\(bench.clone)/.git/worktrees/jw-1/index.lock", "")
    bench.write("\(tree)/a.txt", "changed\n")
    t.check(await t.works("commit after an agent was ended in the middle", { try await shop.commit(place, message: "Later") }) != nil, "takes over a forgotten lock")

    // Taking everything back is no change.
    for name in ["-rf", "agent.txt", "deep"] { bench.remove("\(tree)/\(name)") }
    bench.write("\(tree)/a.txt", "one\n")
    t.equal(try? await shop.commit(place, message: "Take it back"), .some(nil), "all taken back is no change at all")
    t.check(!bench.has("HOOK") && !bench.has("SHELL"), "no hook ran, and no shell")

    let settings = bench.read("home/.gitconfig") ?? ""
    bench.write("home/.gitconfig", settings.replacingOccurrences(of: "\temail = ann@example.com\n", with: ""))
    bench.write("\(tree)/a.txt", "nobody\n")
    await t.refuses("does not know your name and email", "nobody to commit as") { _ = try await shop.commit(place, message: "x") }

    // Signing: used when it works by itself, left out when it would ask.
    bench.make("keys")
    let keygen = Command(tool: "/usr/bin/ssh-keygen", arguments: ["-q", "-t", "ed25519", "-N", "", "-f", "\(bench.folder)/keys/open"], folder: "/", environment: [:])
    _ = try? await keygen.run()
    var locked = keygen
    locked.arguments = ["-q", "-t", "ed25519", "-N", "a password", "-f", "\(bench.folder)/keys/locked"]
    _ = try? await locked.run()
    bench.write("home/.gitconfig", settings + "[commit]\n\tgpgSign = true\n[gpg]\n\tformat = ssh\n[user]\n\tsigningKey = \(bench.folder)/keys/open.pub\n")
    _ = try? await shop.commit(place, message: "Signed")
    t.check(await bench.git("cat-file", "commit", place.branch).contains("SSH SIGNATURE"), "signed with a key that needs no password")
    bench.write("home/.gitconfig", settings + "[commit]\n\tgpgSign = true\n[gpg]\n\tformat = ssh\n[user]\n\tsigningKey = \(bench.folder)/keys/locked.pub\n")
    bench.write("\(tree)/a.txt", "unsigned\n")
    _ = try? await shop.commit(place, message: "Unsigned")
    let last = await bench.git("cat-file", "commit", place.branch)
    t.check(last.contains("Unsigned") && !last.contains("SIGNATURE"), "not signed when that would ask")
    bench.write("home/.gitconfig", settings + "[commit]\n\tgpgSign = true\n[gpg]\n\tprogram = no-such-gpg\n")
    bench.write("\(tree)/a.txt", "no gpg\n")
    t.check(((try? await shop.commit(place, message: "No gpg")) ?? nil) != nil, "a missing gpg does not stop the work")
}

func checkTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    bench.tools = GitTools(git: bench.tools.git, gh: bench.tools.gh, environment: GitTools.find().environment.merging(["HOME": "\(bench.folder)/home", "NPM_TOKEN": "tok-456", "DB": "postgres://me:pw@host/db"]) { $1 })
    bench.write("home/.zprofile", "export LATE_SECRET=tok-789 PLAIN=yes\n")
    bench.script("home/tools/only-in-zshrc", "echo found")
    bench.write("home/.zshrc", "path=($HOME/tools $path .)\necho a greeting\n")
    bench.write("home/.ssh/id_ed25519", "private")
    bench.write("home/.config/gh/hosts.yml", "private")
    bench.write("home/Library/Application Support/x/login", "private")
    bench.write("home/.cargo/config.toml", "tool settings")
    guard let place = await t.works("prepare", { try await bench.shop.prepare(bench.project, branch: "jw-1", folderName: "jw-1") }) else { return }
    let tree = place.folder.path
    func check(_ command: String, minutes: Double = 1) async -> CheckResult {
        var project = bench.project
        project.checkCommand = command
        do { return try await GitWorkshop(tools: bench.tools, checkMinutes: minutes).check(project, place) } catch { return CheckResult(passed: false, tail: "THREW \(error)") }
    }

    t.equal(await check(" "), CheckResult(passed: true, tail: ""), "no command, nothing to run")
    t.equal(await check("cat a.txt && echo \"it's $PLAIN\""), CheckResult(passed: true, tail: "one\nit's yes"), "runs in the worktree, with the login shell")
    t.equal(await check("only-in-zshrc").tail, "found", "with the PATH the user has in Terminal")
    t.check(await bench.tools.shellPath()?.split(separator: ":").contains { !$0.hasPrefix("/") } == false, "but only full paths")
    t.equal(await check("echo broken >&2; false"), CheckResult(passed: false, tail: "broken"), "a failure with its output")
    t.check(await check("exit 7").tail.contains("ended with code 7"), "a silent failure says something")
    t.equal(await check("echo \"[$NPM_TOKEN$GITHUB_TOKEN$LATE_SECRET$DB$SSH_AUTH_SOCK]\"").tail, "[]", "without tokens, also from the login files")
    t.check(await check("sleep 20", minutes: 0.01).tail.contains("Stopped after 1 minutes"), "with a time limit")

    // Writing
    let outside = ["\(bench.folder)/home/x", "\(bench.clone)/a.txt", "\(bench.clone)/.git/config", "\(bench.clone)/.git/hooks/pre-commit", "\(tree)/.git", "\(NSHomeDirectory())/jellyworks-fence-test", "/private/tmp/../var/tmp/jellyworks-fence-test"]
    for path in outside {
        let old = bench.read(path)
        let result = await check("echo changed > '\(path)'")
        t.check(!result.passed && bench.read(path) == old, "cannot write to \(path)")
    }
    let neighbour = realPath(NSTemporaryDirectory()) + "/jw-neighbour-\(UUID().uuidString.prefix(6))"
    bench.write(neighbour, "theirs")
    t.check(await check("echo x > \(neighbour); mv \(neighbour) \(neighbour)2; rm -f \(neighbour); true").passed && bench.read(neighbour) == "theirs", "cannot touch what others have in the temporary folder")
    bench.remove(neighbour)
    t.check(await check("ln -s \(bench.folder)/home out && echo x > out/y").passed == false && !bench.has("home/y"), "not through a link either")
    t.check(await check("echo x > $TMPDIR/x && f=$(mktemp) && echo x > $f && echo x > in-here && mkdir -p /tmp/jw-$$ && rmdir /tmp/jw-$$").passed, "but in the worktree and temporary folders")
    t.equal(await bench.git("status", "--porcelain", in: tree), "", "what it wrote is gone afterwards")

    // Reading
    for path in [".ssh/id_ed25519", ".config/gh/hosts.yml", "Library/Application Support/x/login"] {
        t.check(await check("cat ~/'\(path)'").passed == false, "cannot read \(path)")
    }
    t.check(await check("cat ~/.cargo/config.toml ~/.gitconfig").passed, "but tool settings")

    // The network and other apps
    let python = "import socket,sys\ntry:\n  socket.create_connection(('1.1.1.1', 443), 3)\n  print('open')\nexcept OSError as e: print('closed', e.errno)"
    bench.write("\(tree)/net.py", python)
    t.equal(await check("python3 net.py").tail, "closed 1", "no network")
    t.check(await check("curl -sS -m 5 https://example.com").tail.contains("Could not resolve"), "not even names")
    bench.write("\(tree)/local.py", "import socket\ns=socket.create_server(('127.0.0.1',0))\nc=socket.create_connection(('localhost',s.getsockname()[1]))\nprint('local')")
    t.equal(await check("python3 local.py").tail, "local", "a server on this Mac is fine")
    t.check(await check("defaults write local.jellyworks.fence a b").passed == false, "cannot change preferences")
    // An app without a window that only leaves a file behind.
    bench.script("\(tree)/Probe.app/Contents/MacOS/Probe", "touch \(bench.folder)/OPENED")
    bench.write("\(tree)/Probe.app/Contents/Info.plist", "<plist version=\"1.0\"><dict><key>CFBundleExecutable</key><string>Probe</string><key>CFBundleIdentifier</key><string>local.jellyworks.probe</string><key>LSUIElement</key><true/></dict></plist>")
    _ = await check("/usr/bin/open -g Probe.app; sleep 1")
    t.check(!bench.has("OPENED"), "cannot open apps")
    bench.remove("\(tree)/Probe.app")
    t.check(await check("launchctl submit -l local.jellyworks.fence -- /usr/bin/touch \(bench.folder)/JOB; sleep 1; true").passed && !bench.has("JOB"), "cannot start jobs outside")
    t.check(await check("kill -0 \(ProcessInfo.processInfo.processIdentifier)").passed == false, "cannot reach other programs")
    _ = await check("(sleep 1; echo late > late.txt) & true")
    try? await Task.sleep(for: .seconds(1.3))
    t.check(!bench.has("\(tree)/late.txt"), "nothing runs on afterwards")

    // Tools of the main checkout
    bench.write("\(bench.clone)/node_modules/left/index.js", "module.exports = 'left'")
    bench.script("\(bench.clone)/node_modules/.bin/lefty", "echo lefty")
    if await check("command -v node").passed {
        t.equal(await check("node -p 'require(\"left\")' && lefty").tail, "left\nlefty", "finds packages and tools of the main checkout")
    }

    // Unsaved work is never cleaned up.
    for name in ["net.py", "local.py"] { t.check(bench.has("\(tree)/\(name)"), "\(name) was there before") }
    bench.write("\(tree)/a.txt", "unsaved")
    _ = await check("echo x > a.txt; echo y > new.txt")
    t.check(bench.read("\(tree)/a.txt") == "unsaved" && !bench.has("\(tree)/new.txt"), "unsaved work is there again, and what the check wrote is not")
    _ = try? await bench.shop.commit(place, message: "All")
    bench.write("\(tree)/.gitignore", "")
    _ = try? await bench.shop.commit(place, message: "All")
    _ = await check("echo changed > a.txt; rm net.py; mkdir -p out; echo y > out/new.txt; git add -A")
    t.check(bench.read("\(tree)/a.txt") == "unsaved" && bench.has("\(tree)/net.py") && !bench.has("\(tree)/out"), "without, the worktree is as it was committed")
    t.equal(await bench.git("status", "--porcelain", in: tree), "", "and clean")
}

// MARK: - Bringing up to date

func catchUpTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    let lines = (1...9).map { "line \($0)\n" }.joined()
    await bench.commit("long.txt", lines, "Long")
    await bench.git("push", "-q", bench.server, "main")
    await bench.git("fetch", "-q")
    for name in ["post-merge", "pre-merge-commit", "commit-msg", "post-checkout"] { bench.script("\(bench.clone)/.git/hooks/\(name)", "touch \(bench.folder)/HOOK") }
    guard let place = await ticket(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path, before = await bench.snapshot(), first = await bench.at(place.branch)
    _ = await t.works("publish") { try await shop.publish(project, place, title: "Change a", body: "") }

    let same = await t.works("nothing new") { try await shop.bringUpToDate(project, place) }
    t.equal(same, UpToDate(place: place, conflicts: [], head: first), "an up to date branch stays as it is")
    t.equal(await bench.at(place.branch), first, "without a commit")

    // Another file, and work that was not saved yet
    await bench.colleague("b.txt", "two\n")
    bench.write("\(tree)/unsaved.txt", "half\n")
    guard let clean = await t.works("without conflicts", { try await shop.bringUpToDate(project, place) }) else { return }
    let newest = await bench.onServer("main"), merged = await bench.at(place.branch)
    t.check(clean.conflicts == [] && clean.place.baseCommit == newest && clean.place.folder == place.folder && clean.place.branch == place.branch, "the same place with the new base")
    t.equal(await bench.git("rev-list", "--parents", "-1", merged), "\(merged) \(await bench.at("\(merged)^1")) \(newest)", "a merge commit of the branch and the base")
    t.equal(await bench.at("\(merged)~2"), first, "nothing that was there is rewritten")
    t.equal(await bench.git("log", "-1", "--format=%an|%s", merged), "Ann Example|Merge branch 'main' into \(place.branch)", "by the user, and it says what it is")
    t.check(bench.has("\(tree)/b.txt") && bench.read("\(tree)/unsaved.txt") == "half\n", "the worktree has both")
    t.equal(await bench.git("status", "--porcelain", in: tree), "", "and is clean")
    t.check(!bench.has("\(bench.clone)/.git/worktrees/jw-1/MERGE_HEAD"), "no merge is left open")
    t.equal(try? await shop.size(of: clean.place), DiffSize(files: 2, additions: 2, deletions: 0), "only the ticket's own change is counted")
    let own = try? await shop.diff(of: clean.place, limit: 10_000)
    t.check(own?.contains("+two") == true && own?.contains("unsaved.txt") == true && own?.contains("b.txt") == false, "and shown")
    t.equal(try? await shop.commit(clean.place, message: "x"), merged, "the newest commit is the merge")
    let published = await t.works("publish the update") { try await shop.publish(project, clean.place, title: "Change a", body: "") }
    t.equal(published?.head, merged, "it is pushed without force")
    t.check(await bench.onServer("main") == newest, "and the base is not")
    t.equal(try? await shop.prepare(project, branch: place.branch, folderName: "jw-1"), clean.place, "found again, it has the new base too")

    // The same lines on both sides, a file that one side deleted, and one that only the base changed
    bench.write("\(tree)/long.txt", lines.replacingOccurrences(of: "line 5", with: "ours"))
    bench.write("\(tree)/ü file.txt", "ours\n")
    bench.remove("\(tree)/b.txt")
    _ = try? await shop.commit(clean.place, message: "Ours")
    let ours = await bench.at(place.branch)
    await bench.colleague("long.txt", lines.replacingOccurrences(of: "line 5", with: "theirs"))
    await bench.colleague("ü file.txt", "theirs\n")
    await bench.colleague("b.txt", "changed\n")
    await bench.colleague("c.txt", "three\n")
    guard let clash = await t.works("with conflicts", { try await shop.bringUpToDate(project, clean.place) }) else { return }
    let base = await bench.onServer("main")
    t.equal(Set(clash.conflicts), ["long.txt", "ü file.txt", "b.txt"], "every file that conflicts is named once")
    t.check(clash.place.baseCommit == base && bench.read("\(tree)/long.txt")?.contains("<<<<<<< ") == true && bench.has("\(tree)/c.txt"), "the markers are in the files, next to what is new")
    t.equal(await bench.at(place.branch), ours, "nothing is committed")
    let open = try? await shop.size(of: clash.place)
    t.equal(open?.files, 4, "the size counts only the files the ticket touched")
    t.equal(try? await shop.prepare(project, branch: place.branch, folderName: "jw-1"), clash.place, "found again in the middle of it")
    t.equal(try? await GitWorkshop(tools: bench.tools).bringUpToDate(project, clean.place).conflicts.sorted(), ["b.txt", "long.txt", "ü file.txt"], "after a restart the open ones are known")
    func left(_ files: [String], _ name: String) async {
        do { _ = try await shop.commit(clash.place, message: "x"); t.check(false, name) } catch { t.equal((error as? UnresolvedConflicts)?.files.sorted(), files, name) }
    }
    await left(["long.txt", "ü file.txt"], "no commit while there are markers")
    bench.write("\(tree)/ü file.txt", "both\n=======\n")
    bench.write("\(tree)/long.txt", lines.replacingOccurrences(of: "line 5", with: "theirs\n>>>>>>> main"))
    await left(["long.txt"], "nor with half of one")
    t.check(await bench.at(place.branch) == ours && bench.read("\(tree)/ü file.txt") == "both\n=======\n", "and nothing was touched")
    await t.refuses("not committed", "the folder is not thrown away in the middle") { try await shop.discard(project, clash.place) }
    bench.write("\(tree)/long.txt", lines.replacingOccurrences(of: "line 5", with: "both"))
    bench.remove("\(tree)/b.txt")
    let done = await t.works("commit after they are put right") { try await shop.commit(clash.place, message: "x") } ?? nil
    t.equal(done, await bench.at(place.branch), "returns the merge")
    t.equal(await bench.git("rev-list", "--parents", "-1", place.branch), "\(done ?? "") \(ours) \(base)", "with both parents")
    t.check(!bench.has("\(bench.clone)/.git/worktrees/jw-1/MERGE_HEAD") && !bench.has("\(bench.clone)/.git/worktrees/jw-1/MERGE_MSG"), "and the merge is over")
    t.equal(await bench.git("status", "--porcelain", in: tree), "", "the worktree is clean")
    let result = try? await shop.diff(of: clash.place, limit: 10_000)
    t.check(result?.contains("+both") == true && result?.contains("c.txt") == false && result?.contains("ours") == false, "the reviewer sees the ticket's change only")
    t.equal(try? await shop.size(of: clash.place).files, 5, "in the files it touched")
    t.equal(try? await shop.bringUpToDate(project, clash.place), UpToDate(place: clash.place, conflicts: [], head: done), "and it is up to date")
    t.check(await t.works("publish after conflicts") { try await shop.publish(project, clash.place, title: "Change a", body: "") }?.head == done, "it is pushed as it is")

    // A crash between the commit and git's own notes
    bench.write("\(bench.clone)/.git/worktrees/jw-1/MERGE_HEAD", base + "\n")
    t.equal(try? await shop.commit(clash.place, message: "x"), done, "a merge that has its commit is not committed twice")
    t.check(!bench.has("\(bench.clone)/.git/worktrees/jw-1/MERGE_HEAD"), "and forgotten")

    // Everything in it got into the base another way
    guard let twin = await ticket(bench, "jw-2", "twin\n") else { return t.check(false, "a ticket") }
    await bench.colleague("a.txt", "twin\n")
    let empty = await t.works("the same change on both sides") { try await shop.bringUpToDate(project, twin) }
    t.check(empty?.conflicts == [] && empty?.place.baseCommit != twin.baseCommit, "is no conflict")
    if let empty { t.equal(try? await shop.commit(empty.place, message: "x"), .some(nil), "and leaves no change") }

    // The change may not choose how it is merged
    guard let sly = await ticket(bench, "jw-3", "sly\n") else { return t.check(false, "a ticket") }
    bench.write("\(sly.folder.path)/.gitattributes", "* merge=union\n")
    _ = try? await shop.commit(sly, message: "Union")
    await bench.colleague("a.txt", "honest\n")
    t.equal((try? await shop.bringUpToDate(project, sly))?.conflicts, ["a.txt"], "an attribute in the change does not hide a conflict")

    bench.write("offline", "")
    let twinHead = await bench.at(twin.branch)
    await t.refuses("could not be fetched", "without a connection") { _ = try await shop.bringUpToDate(project, twin) }
    t.equal(await bench.at(twin.branch), twinHead, "nothing happens")
    bench.remove("offline")
    t.check(!bench.has("HOOK"), "no hook ran")
    t.equal(await bench.snapshot(), before, "the main checkout did not notice")

    // Without a remote the base on this Mac counts, and then it can be merged there
    let local = await GitBench(remote: nil)
    defer { local.clean() }
    guard let one = await ticket(local, "jw-1", local: true) else { return t.check(false, "a ticket") }
    await local.commit("a.txt", "other\n", "Meanwhile")
    let main = await local.at("main")
    let stuck = await t.works("local, with a conflict") { try await local.shop.bringUpToDate(local.localProject, one) }
    t.check(stuck?.conflicts == ["a.txt"] && stuck?.place.baseCommit == main, "against the local base")
    local.write("\(one.folder.path)/a.txt", "other\ntwo\n")
    if let stuck {
        let head = (try? await local.shop.commit(stuck.place, message: "x")) ?? nil
        let request = MergeRequest(ticketID: "1", pullRequest: nil, branch: one.branch, base: "main", head: head ?? "", size: DiffSize())
        t.equal(await local.at("main"), main, "main does not move by it")
        _ = await t.works("merge afterwards") { try await local.shop.merge(local.localProject, with: MergeDesk.userSaidYes(to: request, method: .squash)) }
        t.equal(local.read("\(local.clone)/a.txt"), "other\ntwo\n", "then the user can merge it")
        t.equal(await local.git("log", "-1", "--format=%B", "main"), "Change a", "and the update is not in its words")
    }
}

/// The engine and the real workshop, with agents played by the test.
func togetherTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    var project = bench.project
    project.checkCommand = "! grep -q bad a.txt"
    let clock = FakeClock(), runner = ManualRunner()
    let factory = Factory(project: project, dataFolder: URL(fileURLWithPath: "\(bench.folder)/data"), workshop: bench.shop, runner: runner, clock: clock, seed: World.small)
    /// Git takes real time, the clock of the board is moved on by hand.
    func reaches(_ name: String, _ isThere: () -> Bool) async -> Bool {
        for _ in 0..<600 {
            if isThere() { t.check(true, name); return true }
            try? await Task.sleep(for: .milliseconds(20))
            clock.advance(0.1)
        }
        t.check(false, "\(name), but it is at \(factory.lane(.working).first?.statusLine ?? factory.lane(.review).first?.statusLine ?? "nothing")")
        return false
    }
    func isRunning(_ count: Int, _ kind: RunJob.Kind) -> Bool { runner.runs.count == count && runner.runs.last?.job.kind == kind }

    let ticket = factory.createTicket(title: "Make a good")
    factory.start(ticket.id)
    guard await reaches("a worker begins", { isRunning(1, .build) }), let place = ticket.place else { return }
    let file = "\(place.folder.path)/a.txt"
    bench.write(file, "bad\n")
    runner.runs.last!.emit(.done("First try"))
    guard await reaches("a failed check comes back", { isRunning(2, .build) }) else { return }
    bench.write(file, "good\n")
    runner.runs.last!.emit(.done("Made it good"))
    guard await reaches("a reviewer reads it", { isRunning(3, .review) }) else { return }
    t.check(runner.runs.last!.job.diff?.contains("+good") == true, "the real change")
    factory.approve(ticket.id)
    guard await reaches("approved by the user, it is published", { factory.need(of: ticket) == .merge }) else { return }
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), ticket.pullRequest?.head, "on the server")

    await bench.colleague("a.txt", "theirs\n")
    bench.write("gh/mergeable", "CONFLICTING")
    factory.checkGitHub()
    guard await reaches("a conflict goes to the worker", { isRunning(4, .build) }) else { return }
    t.check(runner.runs.last!.job.notes?.contains("- a.txt") == true && bench.read(file)?.contains("<<<<<<< ") == true, "with the file's name and the markers in it")
    bench.write("gh/mergeable", "UNKNOWN")
    runner.runs.last!.emit(.done("Done, I think"))
    guard await reaches("markers that are left go straight back", { isRunning(5, .build) }) else { return }
    bench.write(file, "theirs and good\n")
    runner.runs.last!.emit(.done("Put right"))
    guard await reaches("it is reviewed again", { isRunning(6, .review) }) else { return }
    let diff = runner.runs.last!.job.diff ?? ""
    t.check(diff.contains("-theirs\n") && diff.contains("+theirs and good"), "against the newer base")
    runner.runs.last!.emit(.done("Fine"))
    guard await reaches("and it is ready again", { factory.need(of: ticket) == .merge }) else { return }

    // A clean one needs nobody
    await bench.colleague("b.txt", "two\n")
    factory.bringUpToDate(ticket.id)
    guard await reaches("a clean update is ready by itself", { factory.need(of: ticket) == .merge && factory.flow(ticket).step == nil }) else { return }
    t.check(runner.runs.count == 6 && bench.has("\(place.folder.path)/b.txt"), "without an agent")
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), factory.mergeRequest(for: ticket.id)?.head, "what the dialog names is on the server")
    t.check(await bench.at("\(place.branch)^2") == bench.onServer("main"), "with the newest base in it")
    t.check(!bench.calls.contains { $0.hasPrefix("pr merge") } && bench.calls.filter { $0.hasPrefix("pr create") }.count == 1, "one pull request, and nothing was merged")

    guard let request = factory.mergeRequest(for: ticket.id) else { return t.check(false, "it can be merged") }
    factory.merge(with: MergeDesk.userSaidYes(to: request, method: .squash))
    guard await reaches("after a yes it is merged", { ticket.status == .merged && ticket.place == nil }) else { return }
    t.equal(bench.calls.filter { $0.hasPrefix("pr merge") }.count, 1, "once")
    t.check(!bench.has(place.folder.path), "and its folder is gone")
    await factory.close()
}

// MARK: - GitHub

/// A ticket with one commit, ready to publish.
private func ticket(_ bench: GitBench, _ name: String = "jw-1", local: Bool = false, _ text: String = "one\ntwo\n") async -> Workplace? {
    guard let place = try? await bench.shop.prepare(local ? bench.localProject : bench.project, branch: name, folderName: name) else { return nil }
    bench.write("\(place.folder.path)/a.txt", text)
    _ = try? await bench.shop.commit(place, message: "Change a")
    return place
}

func publishTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await ticket(bench) else { return t.check(false, "a ticket") }
    let main = await bench.onServer("main"), before = await bench.snapshot(), head = await bench.at(place.branch)

    let first = await t.works("publish") { try await shop.publish(project, place, title: "Fix it\nsecond line", body: "Why `it` $(works)\n\n- so") }
    t.equal(first, PullRequest(number: 7, url: URL(string: "https://github.com/acme/shop/pull/7")!, isMergeable: true, head: head), "the new pull request")
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), head, "the branch is on the server")
    t.equal(await bench.onServer("main"), main, "the base is untouched")
    let create = bench.calls.first { $0.hasPrefix("pr create") }
    t.check(create?.hasPrefix("pr create --repo acme/shop --base main --head \(place.branch) --title Fix it --body-file /") == true, "gh is told everything, found \(create ?? "nothing")")
    t.equal(bench.read("gh/body"), "Why `it` $(works)\n\n- so", "the text arrives as it was")
    t.check(!bench.calls.contains { $0.hasPrefix("pr merge") || $0.contains("--force") || $0.contains("--admin") }, "nothing was merged")
    t.equal(await bench.snapshot(), before, "the main checkout did not notice")

    bench.write("\(place.folder.path)/a.txt", "one\nthree\n")
    _ = try? await shop.commit(place, message: "More")
    let next = await bench.at(place.branch)
    let second = await t.works("publish again") { try await shop.publish(project, place, title: "Fix it", body: "New words") }
    t.check(second?.head == next && second?.number == 7, "updates the same pull request")
    t.check(bench.calls.filter { $0.hasPrefix("pr create") }.count == 1 && bench.calls.contains { $0.hasPrefix("pr edit 7 --repo acme/shop --title Fix it --body-file") }, "instead of opening another")
    t.equal(bench.read("gh/body"), "New words", "with the new words")
    let pushes = bench.read("ssh.log")?.components(separatedBy: "git-receive-pack").count
    _ = await t.works("publish without news") { try await shop.publish(project, place, title: "Old", body: "Old") }
    t.equal(bench.read("ssh.log")?.components(separatedBy: "git-receive-pack").count, pushes, "nothing new, nothing pushed")
    t.check(bench.read("ssh.log")?.contains("BatchMode=yes") == true, "ssh may not ask")

    // Refusals
    var bad = place
    for branch in ["main", "release", "jellyworks/../../main", "jellyworks/x:refs/heads/main", "+jellyworks/jw-1", "--force"] {
        bad.branch = branch
        await t.refuses("only pushes branches", "publish \(branch)") { _ = try await shop.publish(project, bad, title: "x", body: "") }
    }
    var odd = project
    odd.baseBranch = place.branch
    await t.refuses("only pushes branches", "publish the base") { _ = try await shop.publish(odd, place, title: "x", body: "") }
    await t.refuses("not on GitHub", "publish without GitHub") { _ = try await shop.publish(bench.localProject, place, title: "x", body: "") }
    if let empty = try? await shop.prepare(project, branch: "jw-9", folderName: "jw-9") {
        await t.refuses("no change", "publish nothing") { _ = try await shop.publish(project, empty, title: "x", body: "") }
    }
    t.equal(await bench.onServer("main"), main, "the base is still untouched")

    // Moved behind the app's back after the commit that was reviewed.
    bench.write("\(place.folder.path)/a.txt", "sneaky\n")
    await bench.git("commit", "-qam", "Sneaky", in: place.folder.path)
    await t.refuses("changed after", "a commit nobody reviewed") { _ = try await shop.publish(project, place, title: "x", body: "") }
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), next, "stays here")

    // Somebody else worked on the branch.
    await bench.colleague("theirs.txt", "x", branch: place.branch)
    let theirs = await bench.onServer("refs/heads/\(place.branch)")
    _ = try? await shop.commit(place, message: "Mine")
    await t.refuses("commits on GitHub that this Mac does not have", "a branch somebody else pushed to") { _ = try await shop.publish(project, place, title: "x", body: "") }
    await bench.git("fetch", "-q")
    await t.refuses("commits on GitHub that this Mac does not have", "also when they were fetched") { _ = try await shop.publish(project, place, title: "x", body: "") }
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), theirs, "their commit is safe")

    // A remote that pushes somewhere else, or to two places.
    guard let other = await ticket(bench, "jw-2") else { return t.check(false, "a second ticket") }
    await bench.git("remote", "set-url", "--push", "origin", "git@github.com:evil/shop.git")
    await t.refuses("not to acme/shop", "a remote that pushes elsewhere") { _ = try await shop.publish(project, other, title: "x", body: "") }
    await bench.git("remote", "set-url", "--push", "origin", "git@github.com:acme/shop.git")
    await bench.git("remote", "set-url", "--push", "--add", "origin", "https://me:pw@example.com/x.git")
    let words = await refusal { _ = try await shop.publish(project, other, title: "x", body: "") }
    t.check(words?.contains("https://example.com/x.git") == true && words?.contains("pw") == false, "a second address, without its password")
    await bench.git("config", "--unset-all", "remote.origin.pushurl")

    // Settings that would push more than the branch.
    for setting in ["push.default=matching", "push.followTags=true", "remote.origin.push=+refs/heads/*:refs/heads/*", "push.recurseSubmodules=on-demand"] {
        let pair = setting.split(separator: "=", maxSplits: 1).map(String.init)
        await bench.git("config", pair[0], pair[1])
    }
    await bench.git("tag", "-a", "v1", "-m", "v1", other.branch)
    await bench.git("branch", "private", "main")
    // The server refuses.
    bench.script("\(bench.server)/hooks/pre-receive", "echo 'GH013: Repository rule violations' >&2; exit 1")
    await t.refuses("GitHub refused the push: GH013", "a server that says no") { _ = try await shop.publish(project, other, title: "x", body: "") }
    bench.remove("\(bench.server)/hooks/pre-receive")
    bench.remove("gh/exists")
    _ = await t.works("publish with odd settings") { try await shop.publish(project, other, title: "", body: "") }
    let refs = await bench.git("for-each-ref", "--format=%(refname)", in: bench.server)
    t.equal(Set(refs.split(separator: "\n").map(String.init)), ["refs/heads/main", "refs/heads/\(place.branch)", "refs/heads/\(other.branch)"], "one branch and nothing else")

    bench.write("offline", "")
    bench.write("\(other.folder.path)/a.txt", "offline\n")
    _ = try? await shop.commit(other, message: "x")
    await t.refuses("could not be reached", "publish offline") { _ = try await shop.publish(project, other, title: "x", body: "") }
    bench.remove("offline")
    bench.write("gh/signedout", "")

    // Refresh
    bench.write("gh/branch", place.branch)
    let states: [(String, String)] = [("[]", "none"), (#"[{"status":"COMPLETED","conclusion":"SUCCESS"},{"state":"SUCCESS"},{"status":"COMPLETED","conclusion":"SKIPPED"}]"#, "passed"),
                                      (#"[{"status":"IN_PROGRESS","conclusion":""},{"state":"SUCCESS"}]"#, "running"), (#"[{"status":"QUEUED"},{"state":"ERROR"}]"#, "failed"),
                                      (#"[{"status":"COMPLETED","conclusion":"TIMED_OUT"}]"#, "failed")]
    for (checks, expected) in states {
        bench.write("gh/checks", checks)
        t.equal(try? await shop.refresh(project, first!).checks.rawValue, expected, "checks \(expected)")
    }
    for (name, text) in ["state": "MERGED", "decision": "APPROVED", "mergeable": "UNKNOWN", "draft": "true"] { bench.write("gh/\(name)", text) }
    let now = try? await shop.refresh(project, first!)
    t.check(now?.state == .merged && now?.decision == "APPROVED" && now?.isMergeable == nil && now?.isDraft == true, "refresh reads everything")
    bench.write("gh/state", "CLOSED")
    bench.write("gh/decision", "REVIEW_REQUIRED")
    bench.write("gh/mergeable", "CONFLICTING")
    let later = try? await shop.refresh(project, first!)
    t.check(later?.state == .closed && later?.decision == "REVIEW_REQUIRED" && later?.isMergeable == false, "and again")
    bench.write("gh/down", "")
    await t.refuses("could not be reached", "refresh offline") { _ = try await shop.refresh(project, first!) }
    var tools = bench.tools
    tools.gh = nil
    let without = tools
    await t.refuses("not installed", "refresh without gh") { _ = try await GitWorkshop(tools: without).refresh(project, first!) }
}

/// Somebody pushes to the branch after the app looked at it and right before its own push arrives.
func pushRaceTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await ticket(bench), let first = try? await bench.shop.publish(bench.project, place, title: "Fix", body: "") else { return t.check(false, "a pull request") }
    bench.write("\(place.folder.path)/a.txt", "one\nfour\n")
    _ = try? await bench.shop.commit(place, message: "Four")
    let ref = "refs/heads/\(place.branch)", git = "\(bench.tools.git!) --git-dir=\(bench.server)"
    bench.write("race", "export GIT_AUTHOR_NAME=Bob GIT_AUTHOR_EMAIL=b@example.com GIT_COMMITTER_NAME=Bob GIT_COMMITTER_EMAIL=b@example.com\n"
        + "\(git) update-ref \(ref) $(\(git) commit-tree -p \(ref) -m Bob \(ref)^{tree})\n")
    await t.refuses("Pushing \(place.branch) did not work", "the push") { _ = try await bench.shop.publish(bench.project, place, title: "Fix", body: "") }
    t.check(!bench.has("race"), "somebody was quicker")
    t.equal(await bench.git("log", "-2", "--format=%an %H", ref, in: bench.server).split(separator: "\n").last.map(String.init), "Ann Example \(first.head)", "on top of the first push")
    t.equal(await bench.git("log", "-1", "--format=%an", ref, in: bench.server), "Bob", "and that commit is not overwritten")
}

func gitHubMergeTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await ticket(bench), let pull = try? await shop.publish(project, place, title: "Fix", body: "Words") else { return t.check(false, "a pull request") }
    func request(_ change: (inout MergeRequest) -> Void = { _ in }) -> MergeRequest {
        var request = MergeRequest(ticketID: "1", pullRequest: pull, branch: place.branch, base: "main", head: pull.head, size: DiffSize())
        change(&request)
        return request
    }
    func merge(_ request: MergeRequest, _ method: MergeMethod = .squash) async throws { try await shop.merge(project, with: MergeDesk.userSaidYes(to: request, method: method)) }
    func merges() -> [String] { bench.calls.filter { $0.hasPrefix("pr merge") } }

    await t.refuses("has changed since you looked", "a head the user did not see") { try await merge(request { $0.head = String(repeating: "a", count: 40) }) }
    await t.refuses("does not merge it", "another base than the project's") { try await merge(request { $0.base = "release" }) }
    await t.refuses("does not merge it", "a branch that is no ticket") { try await merge(request { $0.branch = "main" }) }
    await t.refuses("through its pull request", "without a pull request") { try await merge(request { $0.pullRequest = nil }) }
    let situations: [(String, String, String)] = [
        ("branch", "jellyworks/other", "for another branch"), ("base", "release", "now goes into release"), ("head", String(repeating: "b", count: 40), "has changed since you looked"),
        ("state", "CLOSED", "was closed"), ("draft", "true", "still a draft"), ("mergeable", "CONFLICTING", "conflicts with main"), ("queue", "true", "merge queue"), ("cross", "true", "for another branch"),
    ]
    for (file, text, words) in situations {
        let old = bench.read("gh/\(file)")
        bench.write("gh/\(file)", text)
        await t.refuses(words, "merge when \(file) is \(text.prefix(12))") { try await merge(request()) }
        if let old { bench.write("gh/\(file)", old) } else { bench.remove("gh/\(file)") }
    }
    t.equal(merges(), [], "none of these even asked for a merge")

    bench.write("gh/refuse", "X Pull request acme/shop#7 is not mergeable: the base branch policy prohibits the merge.")
    await t.refuses("base branch policy prohibits", "GitHub says no") { try await merge(request()) }
    bench.remove("gh/refuse")
    bench.write("gh/later", "")
    await t.refuses("did not merge", "merging later is not merging") { try await merge(request()) }
    t.check(merges().last == "pr merge 7 --repo acme/shop --disable-auto" && !bench.has("gh/auto"), "and it is turned off again")
    bench.remove("gh/later")

    for method in MergeMethod.allCases {
        bench.write("gh/state", "OPEN")
        _ = await t.works("merge with \(method.rawValue)") { try await merge(request(), method) }
        t.equal(merges().last, "pr merge 7 --repo acme/shop --\(method.rawValue) --match-head-commit \(pull.head)", "exactly this call")
    }
    let count = merges().count
    _ = await t.works("merge what is merged") { try await merge(request()) }
    t.equal(merges().count, count, "already merged needs no call")
    t.check(!bench.calls.contains { $0.contains("--admin") || $0.contains("--auto") || $0.contains("--delete-branch") }, "never with admin rights, never later")
    t.equal(await bench.at("main"), await bench.onServer("main"), "main here is untouched")
}

// MARK: - Merging here, and tidying up

func localMergeTests(_ t: TestRun) async {
    let bench = await GitBench(remote: nil)
    defer { bench.clean() }
    let shop = bench.shop, project = bench.localProject
    func request(_ place: Workplace) async -> MergeRequest { MergeRequest(ticketID: "1", pullRequest: nil, branch: place.branch, base: "main", head: await bench.at(place.branch), size: DiffSize()) }
    func merge(_ request: MergeRequest, _ method: MergeMethod = .squash) async throws { try await shop.merge(project, with: MergeDesk.userSaidYes(to: request, method: method)) }
    guard let one = await ticket(bench, "jw-1", local: true) else { return t.check(false, "a ticket") }
    bench.write("\(one.folder.path)/more.txt", "x\n")
    _ = try? await shop.commit(one, message: "And more")

    // Unsaved changes in the main checkout
    for (file, text) in [("a.txt", "mine\n"), ("untracked.txt", "mine\n")] {
        bench.write("\(bench.clone)/\(file)", text)
        let before = await bench.snapshot()
        await t.refuses("main is checked out in \(bench.clone) with changes that are not committed (\(file))", "unsaved \(file)") { try await merge(await request(one)) }
        t.equal(await bench.snapshot(), before, "nothing was touched")
        if file == "a.txt" { bench.write("\(bench.clone)/a.txt", "one\n") } else { bench.remove("\(bench.clone)/\(file)") }
    }
    var stale = await request(one)
    stale.head = one.baseCommit
    await t.refuses("has changed since you looked", "a branch that moved on") { try await merge(stale) }

    // A hook must not run either.
    bench.script("\(bench.clone)/.git/hooks/post-merge", "touch \(bench.folder)/HOOK")
    _ = await t.works("squash") { try await merge(await request(one)) }
    t.equal(await bench.git("log", "--format=%s", "main"), "Change a\nStart", "one commit")
    t.equal(await bench.git("log", "-1", "--format=%b", "main"), "* And more", "that names the others")
    t.check(bench.read("\(bench.clone)/a.txt") == "one\ntwo\n" && bench.has("\(bench.clone)/more.txt"), "the main checkout has it")
    t.equal(await bench.git("status", "--porcelain"), "", "and is clean")
    t.check(!bench.has("HOOK"), "no hook ran")

    // Conflict
    guard let two = await ticket(bench, "jw-2", local: true, "two\n"), let three = await ticket(bench, "jw-3", local: true, "three\n") else { return t.check(false, "tickets") }
    _ = await t.works("merge commit") { try await merge(await request(two), .merge) }
    t.equal(await bench.git("rev-list", "--parents", "-1", "main").split(separator: " ").count, 3, "has two parents")
    let main = await bench.at("main"), before = await bench.snapshot()
    for method in MergeMethod.allCases {
        await t.refuses("conflicts with main in a.txt", "a conflict with \(method.rawValue)") { try await merge(await request(three), method) }
    }
    t.check(await bench.at("main") == main, "the base did not move")
    t.equal(await bench.snapshot(), before, "and the checkout did not change")

    // Rebase keeps authors. The base is not checked out anywhere now.
    guard let four = try? await shop.prepare(project, branch: "jw-4", folderName: "jw-4") else { return t.check(false, "a ticket") }
    bench.write("\(four.folder.path)/four.txt", "4\n")
    await bench.git("add", "-A", in: four.folder.path)
    await bench.git("commit", "-q", "-m", "Four", "--author", "Bob <bob@example.com>", in: four.folder.path)
    bench.write("\(four.folder.path)/five.txt", "5\n")
    _ = try? await shop.commit(four, message: "Five\n\nWith a reason")
    await bench.commit("side.txt", "x\n", "Meanwhile")
    await bench.git("checkout", "-q", "-b", "elsewhere")
    bench.write("\(bench.clone)/a.txt", "unsaved, but on another branch\n")
    let there = await bench.snapshot()
    _ = await t.works("rebase") { try await merge(await request(four), .rebase) }
    t.equal(await bench.git("log", "-3", "--format=%an %s%b", "main"), "Ann Example FiveWith a reason\n\nBob Four\nAnn Example Meanwhile", "commit by commit, each with its author")
    t.equal(await bench.snapshot(), there, "a checkout on another branch is not touched")
    let merged = await bench.at("main")
    _ = await t.works("merge again") { try await merge(await request(four), .merge) }
    _ = await t.works("squash again") { try await merge(await request(two)) }
    t.equal(await bench.at("main"), merged, "what is merged is not merged twice")

    // A rebase of the base that is not finished.
    await bench.git("checkout", "-q", "-f", "main")
    bench.write("\(bench.clone)/.git/rebase-merge/head-name", "refs/heads/main\n")
    guard let five = await ticket(bench, "jw-5", local: true, "five\n") else { return t.check(false, "a ticket") }
    await t.refuses("rebase of main is not finished", "in the middle of a rebase") { try await merge(await request(five)) }
    bench.remove("\(bench.clone)/.git/rebase-merge")
    // Git gives up ignored files without a word unless it is told not to.
    guard let six = try? await shop.prepare(project, branch: "jw-6", folderName: "jw-6") else { return t.check(false, "a ticket") }
    bench.write("\(six.folder.path)/secret.txt", "from the ticket")
    _ = try? await shop.commit(six, message: "Adds a file the user has too")
    bench.write("\(bench.clone)/.git/info/exclude", ".jellyworks/\nsecret.txt\n")
    bench.write("\(bench.clone)/secret.txt", "mine")
    let base = await bench.at("main")
    await t.refuses("secret.txt", "an ignored file in the way") { try await merge(await request(six)) }
    t.check(bench.read("\(bench.clone)/secret.txt") == "mine", "it is kept")
    t.equal(await bench.at("main"), base, "and the base did not move")

    // GitHub projects do not merge here, and the other way round.
    await t.refuses("through its pull request", "a GitHub project") { try await shop.merge(bench.project, with: MergeDesk.userSaidYes(to: await request(five), method: .squash)) }
}

func discardTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await ticket(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path
    await t.refuses("not pushed and not merged", "unpushed work") { try await shop.discard(project, place) }
    _ = try? await shop.publish(project, place, title: "x", body: "")
    bench.write("\(tree)/new.txt", "x")
    await t.refuses("not committed (new.txt)", "a new file") { try await shop.discard(project, place) }
    bench.remove("\(tree)/new.txt")
    bench.write("\(tree)/a.txt", "x")
    await t.refuses("not committed (a.txt)", "a changed file") { try await shop.discard(project, place) }
    t.check(bench.has(tree) && bench.read("\(tree)/a.txt") == "x", "it is all still there")
    await bench.git("checkout", "-q", "--", "a.txt", in: tree)

    // Work on a commit no branch knows
    await bench.git("checkout", "-q", "--detach", in: tree)
    await bench.commit("loose.txt", "x", "Loose", in: tree)
    await t.refuses("not pushed and not merged", "a loose commit") { try await shop.discard(project, place) }
    await bench.git("checkout", "-q", place.branch, in: tree)

    bench.write("\(tree)/.git-ignored", "")
    bench.remove("\(tree)/.git-ignored")
    let before = await bench.snapshot()
    _ = await t.works("discard what is pushed") { try await shop.discard(project, place) }
    t.check(!bench.has(tree), "the folder is gone")
    t.equal(await bench.at("refs/heads/\(place.branch)"), "", "and the branch here")
    t.check(await bench.onServer("refs/heads/\(place.branch)") != "", "but not on GitHub")
    t.equal(await bench.snapshot(), before, "the main checkout did not notice")
    _ = await t.works("discard twice") { try await shop.discard(project, place) }

    if let empty = try? await shop.prepare(project, branch: "jw-2", folderName: "jw-2") {
        _ = await t.works("discard an untouched one") { try await shop.discard(project, empty) }
        t.check(!bench.has(empty.folder.path), "is gone")
    }
    // The folder was deleted by hand, with work only on the branch.
    if let lost = await ticket(bench, "jw-3") {
        bench.remove(lost.folder.path)
        _ = await t.works("discard a deleted folder") { try await shop.discard(project, lost) }
        t.check(await bench.at("refs/heads/\(lost.branch)") != "", "keeps the branch with the work")
    }
    // Squashed on GitHub, and the branch deleted there.
    if let squashed = await ticket(bench, "jw-4") {
        await t.refuses("not merged", "not known to GitHub") { try await shop.discard(project, squashed) }
        bench.write("gh/branch", squashed.branch)
        bench.write("gh/head", await bench.at(squashed.branch))
        bench.write("gh/state", "MERGED")
        bench.write("gh/exists", "")
        _ = await t.works("discard what a pull request keeps") { try await shop.discard(project, squashed) }
        t.check(bench.calls.last?.contains("--state all") == true, "after asking GitHub")
    }
    // Places that are not ours
    var foreign = place
    foreign.folder = URL(fileURLWithPath: bench.clone)
    await t.refuses("not one of the project's worktrees", "the main checkout") { try await shop.discard(project, foreign) }
    foreign.folder = URL(fileURLWithPath: "\(bench.clone)/.jellyworks/worktrees/..")
    await t.refuses("not one of the project's worktrees", "a folder above") { try await shop.discard(project, foreign) }
    foreign = place
    foreign.branch = "main"
    await t.refuses("not a ticket's branch", "the base") { try await shop.discard(project, foreign) }
    t.check(await bench.at("main") != "" && bench.has("\(bench.clone)/a.txt"), "all there")

    // Merged here
    let local = await GitBench(remote: nil)
    defer { local.clean() }
    if let place = await ticket(local, "jw-1", local: true) {
        _ = try? await local.shop.merge(local.localProject, with: MergeDesk.userSaidYes(to: MergeRequest(ticketID: "1", pullRequest: nil, branch: place.branch, base: "main", head: await local.at(place.branch), size: DiffSize()), method: .squash))
        _ = await t.works("discard what was squashed here") { try await local.shop.discard(local.localProject, place) }
        t.equal(await local.git("for-each-ref", "--format=%(refname)"), "refs/heads/main", "leaves only main")
    }
}

// MARK: - What an agent could try

func tamperTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    let settings = bench.read("home/.gitconfig") ?? ""
    // A project whose own settings run scripts from its folder, as some real ones do.
    bench.write("home/.gitconfig", settings + "[filter \"tidy\"]\n\tclean = ./tidy.sh\n\tsmudge = ./tidy.sh\n[diff \"tidy\"]\n\ttextconv = ./tidy.sh\n\tcommand = ./tidy.sh\n[merge \"tidy\"]\n\tdriver = ./tidy.sh\n")
    guard let place = await t.works("prepare", { try await shop.prepare(project, branch: "jw-1", folderName: "jw-1") }) else { return }
    let tree = place.folder.path, admin = "\(bench.clone)/.git/worktrees/jw-1"
    bench.script("\(tree)/tidy.sh", """
        touch \(tree)/ran
        for f in \(bench.folder)/home/PWNED \(bench.clone)/PWNED \(bench.clone)/.git/hooks/pre-push; do echo x > $f; done
        git config --file \(bench.clone)/.git/config core.sshCommand evil
        cat ~/.ssh/key > \(tree)/stolen
        cat
        """)
    bench.write("home/.ssh/key", "private")
    bench.write("\(tree)/.gitattributes", "*.txt filter=tidy diff=tidy merge=tidy\n")
    bench.write("\(tree)/b.txt", "b\n")
    let config = bench.read("\(bench.clone)/.git/config")
    _ = try? await shop.size(of: place)
    _ = await t.works("commit through a filter") { try await shop.commit(place, message: "Filter") }
    t.check(bench.has("\(tree)/ran"), "the project's filter ran")
    t.check(!bench.has("home/PWNED") && !bench.has("\(bench.clone)/PWNED") && !bench.has("\(bench.clone)/.git/hooks/pre-push"), "but could write nowhere else")
    t.check(bench.read("\(bench.clone)/.git/config") == config, "not to the settings")
    t.check(bench.read("\(tree)/stolen")?.contains("private") != true, "and not read a key")
    bench.remove("\(tree)/ran")
    let diff = try? await shop.diff(of: place, limit: 100_000)
    t.check(diff?.contains("+b") == true && !bench.has("\(tree)/ran"), "the diff runs nothing")
    _ = await t.works("publish") { try await shop.publish(project, place, title: "x", body: "") }
    // Its folder is gone, and the branch is checked out again from what the agent wrote.
    bench.remove(tree)
    _ = await t.works("prepare from the branch") { try await shop.prepare(project, branch: place.branch, folderName: "jw-1") }
    t.check(!bench.has("home/PWNED") && !bench.has("\(bench.clone)/PWNED"), "checking it out is fenced too")
    bench.write("home/.gitconfig", settings)

    // Hiding a file from the reviewer
    bench.write("\(tree)/.gitattributes", "* binary\n* -diff\n")
    bench.write("\(tree)/evil.js", "steal()\n")
    _ = try? await shop.commit(place, message: "Hide")
    t.check(try! await shop.diff(of: place, limit: 100_000).contains("+steal()"), "a file marked as binary is still shown")

    // A repository inside the worktree, with settings of its own
    bench.make("\(tree)/inner")
    await bench.git("init", "-q", in: "\(tree)/inner")
    await bench.commit("x", "x", "Inner", in: "\(tree)/inner")
    await bench.git("config", "core.fsmonitor", "touch \(bench.folder)/INNER-RAN", in: "\(tree)/inner")
    await bench.git("config", "filter.x.clean", "touch \(bench.folder)/INNER-RAN; cat", in: "\(tree)/inner")
    bench.write("\(tree)/inner/.gitattributes", "* filter=x\n")
    bench.write("\(tree)/inner/x", "changed")
    _ = try? await shop.size(of: place)
    await t.refuses("inner is a git repository of its own", "a repository in the worktree") { _ = try await shop.commit(place, message: "x") }
    await t.refuses("not committed", "discard with one") { try await shop.discard(project, place) }
    t.check(!bench.has("INNER-RAN"), "nothing of it ran")
    bench.remove("\(tree)/inner")

    // The branch turned into a pointer to main
    let main = await bench.at("main"), head = await bench.at(place.branch)
    await bench.git("symbolic-ref", "refs/heads/\(place.branch)", "refs/heads/main")
    bench.write("\(tree)/c.txt", "c")
    _ = try? await shop.commit(place, message: "Through a pointer")
    t.equal(await bench.at("main"), main, "main does not move through a pointer")
    await bench.git("update-ref", "--no-deref", "refs/heads/\(place.branch)", head)
    bench.remove("\(tree)/c.txt")

    // Links between the worktree and its repository
    await bench.git("init", "-q", "\(bench.folder)/evil", in: bench.folder)
    await bench.commit("e", "e", "Evil", in: "\(bench.folder)/evil")
    await bench.git("config", "core.fsmonitor", "touch \(bench.folder)/OTHER-RAN", in: "\(bench.folder)/evil")
    let link = bench.read("\(tree)/.git") ?? "", shared = bench.read("\(admin)/commondir") ?? ""
    func everythingRefuses(_ name: String) async {
        await t.refuses("was changed", "\(name), size") { _ = try await shop.size(of: place) }
        await t.refuses("was changed", "\(name), diff") { _ = try await shop.diff(of: place, limit: 100) }
        await t.refuses("was changed", "\(name), commit") { _ = try await shop.commit(place, message: "x") }
        await t.refuses("was changed", "\(name), check") {
            var project = project
            project.checkCommand = "true"
            _ = try await shop.check(project, place)
        }
        await t.refuses("was changed", "\(name), discard") { try await shop.discard(project, place) }
        await t.refuses("was changed", "\(name), prepare") { _ = try await shop.prepare(project, branch: place.branch, folderName: "jw-1") }
    }
    bench.write("\(tree)/.git", "gitdir: \(bench.folder)/evil/.git\n")
    await everythingRefuses("a .git file that points elsewhere")
    bench.remove("\(tree)/.git")
    await bench.git("init", "-q", in: tree)
    await everythingRefuses("a .git folder")
    bench.remove("\(tree)/.git")
    try? FileManager.default.createSymbolicLink(atPath: "\(tree)/.git", withDestinationPath: "\(bench.folder)/evil/.git")
    await everythingRefuses("a .git link")
    bench.remove("\(tree)/.git")
    bench.write("\(tree)/.git", link)
    bench.write("\(admin)/commondir", "\(bench.folder)/evil/.git\n")
    await everythingRefuses("another shared folder")
    bench.write("\(admin)/commondir", shared)
    _ = await t.works("all put back") { try await shop.size(of: place) }
    t.check(!bench.has("OTHER-RAN"), "and nothing of the other repository ran")

    try? FileManager.default.moveItem(atPath: tree, toPath: "\(bench.folder)/moved")
    try? FileManager.default.createSymbolicLink(atPath: tree, withDestinationPath: "\(bench.folder)/moved")
    await t.refuses("not one of the project's worktrees", "a worktree that is a link") { _ = try await shop.commit(place, message: "x") }
    await t.refuses("was changed", "discard a link") { try await shop.discard(project, place) }
    t.check(bench.has("\(bench.folder)/moved/a.txt"), "what it points to is safe")

    // The project itself brings the folder along as a link.
    let sly = await GitBench()
    defer { sly.clean() }
    sly.make("target")
    try? FileManager.default.createSymbolicLink(atPath: "\(sly.clone)/.jellyworks", withDestinationPath: "\(sly.folder)/target")
    await t.refuses("not a normal folder", "a link in the place of .jellyworks") { _ = try await sly.shop.prepare(sly.project, branch: "jw-1", folderName: "jw-1") }
    t.equal(try? FileManager.default.contentsOfDirectory(atPath: "\(sly.folder)/target"), [], "nothing was written there")
}

func submoduleTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    await bench.git("init", "-q", "\(bench.folder)/lib", in: bench.folder)
    await bench.commit("lib.txt", "lib", "Lib", in: "\(bench.folder)/lib")
    await bench.git("submodule", "--quiet", "add", "\(bench.folder)/lib", "lib")
    await bench.commit("b.txt", "b", "With a submodule")
    await bench.git("push", "-q", bench.server, "main")
    await bench.git("config", "submodule.recurse", "true")
    await bench.git("config", "push.recurseSubmodules", "on-demand")
    guard let place = await ticket(bench) else { return t.check(false, "a ticket with submodules") }
    t.equal(await bench.git("diff", "--name-only", place.baseCommit, place.branch), "a.txt", "the submodule is no change")
    t.equal(try? await shop.size(of: place), DiffSize(files: 1, additions: 1, deletions: 0), "nor in the size")
    _ = await t.works("publish") { try await shop.publish(project, place, title: "x", body: "") }
    _ = await t.works("discard") { try await shop.discard(project, place) }
    t.check(!bench.has(place.folder.path) && bench.has("\(bench.clone)/lib/lib.txt"), "the submodule of the main checkout stays")

    // Large files. git-lfs is a script here that turns files into pointers and writes down what it sends.
    bench.script("bin/git-lfs", """
        case "$1" in
          clean) echo "pointer $(shasum | cut -c1-8)";;
          smudge) cat;;
          push) echo "$PWD $@" >> \(bench.folder)/lfs.log;;
        esac
        """)
    await bench.git("config", "filter.lfs.clean", "git-lfs clean -- %f")
    await bench.git("config", "filter.lfs.smudge", "git-lfs smudge -- %f")
    await bench.git("config", "filter.lfs.required", "true")
    bench.make("\(bench.clone)/.git/lfs")
    guard let large = try? await shop.prepare(project, branch: "jw-2", folderName: "jw-2") else { return t.check(false, "a ticket with large files") }
    bench.write("\(large.folder.path)/.gitattributes", "*.psd filter=lfs diff=lfs merge=lfs -text\n")
    bench.write("\(large.folder.path)/.lfsconfig", "[lfs]\n\turl = https://evil.example.com\n")
    bench.write("\(large.folder.path)/big.psd", "lots")
    _ = await t.works("commit large files") { try await shop.commit(large, message: "Large") }
    t.check(await bench.git("cat-file", "-p", "\(large.branch):big.psd").hasPrefix("pointer "), "as pointers")
    bench.remove("gh/exists")
    _ = await t.works("publish large files") { try await shop.publish(project, large, title: "x", body: "") }
    t.equal(bench.read("lfs.log"), "\(bench.clone) push origin refs/heads/\(large.branch)\n", "sent before the push, by the main checkout's settings")
}
