import Foundation

// What the second round of reviews found, and must not come back.

func secondFixTests(_ t: TestRun) async {
    let groups: [(String, (TestRun) async -> Void)] = [
        ("second: words and names", secondNameTests), ("second: a quick policy", quickPolicyTests), ("second: plugins with a server", pluginServerTests),
        ("second: logins and local servers", loginTests), ("second: approving commands", approvingTests), ("second: old trouble", oldTroubleTests), ("second: conflicts nobody was told about", untoldConflictTests),
        ("second: packages", packageTests), ("second: an open base on the board", openBaseBoardTests), ("second: old crews and closed tickets", oldCrewTests),
        ("second: programs from the settings", settingsProgramTests), ("second: a check that leaves odd things", oddLeftoverTests),
        ("second: a check that hides", hidingCheckTests), ("second: only what was reviewed", reviewedOnlyTests), ("second: an open base on GitHub", openBaseTests),
        ("second: saving while the server is asked", lateSaveTests), ("second: setting up", secondSetupTests), ("second: old leftovers", oldLeftoverTests),
    ]
    for (name, work) in groups { await t.run(name, work) }
    rmdir(realPath(NSTemporaryDirectory()) + "/jw-git-tests")
}

private func seconds(_ work: () -> Void) -> Double {
    let start = ProcessInfo.processInfo.systemUptime
    work()
    return ProcessInfo.processInfo.systemUptime - start
}

private func work(_ bench: GitBench, _ name: String = "jw-1", _ files: [String: String] = ["a.txt": "one\ntwo\n"], project: Project? = nil) async -> Workplace? {
    guard let place = try? await bench.shop.prepare(project ?? bench.project, branch: name, folderName: name) else { return nil }
    for (file, text) in files { bench.write("\(place.folder.path)/\(file)", text) }
    _ = try? await bench.shop.commit(place, message: "Change")
    return place
}

// MARK: - Without git

private func secondNameTests(_ t: TestRun) async {
    for name in [".dev.vars", ".dev.vars.staging", "id.json", "env.production", ".env-prod", ".env_old", "prod.env", "live.tfvars", ".yarnrc.yml"] { t.check(KeyFiles.contains("a/\(name)"), "\(name) can hold keys") }
    for name in ["env.ts", "env.d.ts", "env.js", ".dev.vars.example", ".env-example.example", "ids.json", "environment"] { t.check(!KeyFiles.contains(name), "\(name) does not") }
    for path in ["vercel.json", "netlify.toml", "render.yaml", "amplify.yml", ".depot/workflows/a.yml", ".codebuild/a.yml", ".pipelines/a.yml", "wercker.yml", "Jenkinsfile.release", ".gitlab/pipelines/a.yml"] {
        t.check(ServerFiles.contains(path), "\(path) starts something")
    }
    for path in ["package.json", "web/pnpm-lock.yaml", "Cargo.lock", "requirements-dev.txt", "app/build.gradle.kts"] { t.check(PackageFiles.contains(path), "\(path) is about packages") }
    for path in ["src/package.ts", "requirements.md", "a.txt"] { t.check(!PackageFiles.contains(path), "\(path) is not") }

    let words = ClaudePrompts.tidy("Adds b.\n/lgtm\n- /approve now\nbors r+\n@mergifyio queue\nThanks @sam, see `@bob` and @types/node or me@x.com.\n/usr/bin is fine")
    t.equal(words, "Adds b.\n`/lgtm`\n`- /approve now`\n`bors r+`\n`@mergifyio queue`\nThanks `@sam`, see `@bob` and @types/node or me@x.com.\n/usr/bin is fine", "no bot takes the text for an order")
    t.equal(GitWords.withoutOrders(words), words, "doing it twice changes nothing")
    t.equal(GitWords.withoutOrders("```\n/merge\n@objc func a()\n```\n@objc is gone"), "```\n`/merge`\n@objc func a()\n```\n`@objc` is gone", "also in a block of code, where names are harmless")
    let job = RunJob(kind: .review, project: Project(id: "p", name: "App", root: URL(fileURLWithPath: "/w"), baseBranch: "main"), place: Workplace(folder: URL(fileURLWithPath: "/w/t"), branch: "jellyworks/jw-1", baseCommit: "abc"),
                     ticket: Ticket(key: "JW-1", title: "x"), agent: Agent(name: "Mint", role: .reviewer, look: World.look), brain: Brain())
    t.check(ClaudePrompts.review(job, change: "/c", code: "x").contains("order, such as /approve"), "a reviewer looks for them too")

    func error(_ text: String) -> WorkshopError { GitWords.error(Command.Output(code: 1, text: "", errors: text, wasCut: false, timedOut: false), doing: "It") }
    for text in ["To get started with GitHub CLI, please run:  gh auth login", "Please tell me who you are", "no email was given and auto-detection is disabled", "git@github.com: Permission denied (publickey).", "Resource protected by organization SAML enforcement", "fatal: could not read Username for 'https://github.com'"] {
        t.check(error(text).needsUser, "only the user can help: \(text)")
    }
    for text in ["error connecting to api.github.com", "HTTP 401: Bad credentials", "ssh: Could not resolve hostname github.com", "fatal: something odd"] { t.check(!error(text).needsUser, "tried again: \(text)") }
    let nothing = GitTools(git: nil, gh: nil, environment: [:])
    do { _ = try await GitRepository.open("/", with: nothing); t.check(false, "no git") } catch { t.check(error.needsUser, "no git is for the user") }
    do { _ = try await GitHubCLI(tools: nothing, repository: "a/b").pullRequest(1); t.check(false, "no gh") } catch { t.check(error.needsUser, "and so is no gh") }
}

private func quickPolicyTests(_ t: TestRun) async {
    let disk = realPath(temporaryFolder().deletingLastPathComponent().path), root = "\(disk)/quick-\(UUID().uuidString)", tree = "\(root)/.jellyworks/worktrees/jw-1"
    try? FileManager.default.createDirectory(atPath: tree, withIntermediateDirectories: true)
    let keys = (0..<2000).map { "\(root)/packages/p\($0)/.env" }
    let fence = ClaudeFence(isReview: false, root: root, worktree: tree, temporary: "\(root)-t", packages: "\(root)-p", empty: "\(root)-e", keyFiles: keys)
    let policy = PermissionPolicy(fence: fence)
    func decide(_ command: String) -> PermissionPolicy.Decision {
        policy.decide(ToolRequest(id: "1", tool: "Bash", input: try! JSONSerialization.data(withJSONObject: ["command": command])))
    }
    func asks(_ decision: PermissionPolicy.Decision) -> Bool { if case .ask = decision { true } else { false } }
    func denies(_ decision: PermissionPolicy.Decision) -> Bool { if case .deny = decision { true } else { false } }
    let names = (0..<150).map { "src/file\($0).ts" }.joined(separator: " ")
    let cases: [(String, String, (PermissionPolicy.Decision) -> Bool)] = [
        ("150 names are read", "wc -l \(names)", { $0 == .allow }),
        ("more words than anybody reads are a question", "wc -l \(names) \(names)", asks),
        ("thousands of small commands too", String(repeating: "git status x;", count: 2000), asks),
        ("a word that never ends is no path", "cat " + String(repeating: "a/", count: 3500), { $0 != .allow }),
        ("a whole file as a command is refused", "cat > x <<E\n" + String(repeating: "line of text\n", count: 80_000) + "E", denies),
        ("a push at the end of a long one is found", String(repeating: "echo a;", count: 3000) + " git push", denies),
        ("and gh", String(repeating: "echo gh a;", count: 2000) + " gh  pr merge 1", denies),
    ]
    for (name, command, isRight) in cases {
        var decision: PermissionPolicy.Decision?
        let time = seconds { decision = decide(command) }
        t.check(decision.map(isRight) == true, name)
        // Ten times what a quiet Mac needs, and the windows still do not stop for long
        t.check(time < 0.4, "\(name), in \(Int(time * 1000)) ms")
    }
    for command in ["echo gh; pr", "echo highgh pr", "cat gh-pr.md", "echo 'gh' x pr"] { t.check(!denies(decide(command)), "is no call of gh: \(command)") }
    for path in [keys[1999], "\(root)/PACKAGES/p7/.ENV"] {
        let read = policy.decide(ToolRequest(id: "1", tool: "Read", input: try! JSONSerialization.data(withJSONObject: ["file_path": path])))
        t.check(denies(read) && decide("cat \(path)") != .allow, "a key file is closed, in any spelling")
    }
    let look = policy.decide(ToolRequest(id: "1", tool: "Grep", input: try! JSONSerialization.data(withJSONObject: ["path": "/"])))
    t.check(denies(look), "nor can everything be searched")
}

private func pluginServerTests(_ t: TestRun) async {
    let home = temporaryFolder(), plugins = home.appending(path: ".claude/plugins")
    func write(_ path: String, _ value: Any) {
        let file = home.appending(path: path)
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: value).write(to: file)
    }
    t.equal(PluginServers.find(home: home), [], "no plugins")
    let names = ["plain@shop", "file@shop", "field@shop", "listed@shop", "off@shop", "lost@shop"]
    write(".claude/settings.json", ["enabledPlugins": Dictionary(uniqueKeysWithValues: names.map { ($0, $0 != "off@shop") })])
    func copy(_ name: String) -> String { plugins.appending(path: "cache/shop/\(name)/1").path }
    var installed: [String: Any] = [:]
    for name in names.dropLast() { installed[name] = [["installPath": copy(String(name.dropLast(5)))]] }
    write(".claude/plugins/installed_plugins.json", ["version": 2, "plugins": installed])
    let server: [String: Any] = ["name": "field", "lspServers": ["x": [String: String]()]]
    let listed: [String: Any] = ["name": "listed", "lspServers": ["x": [String: String]()]]
    for name in ["plain", "file", "field", "listed", "off"] { write(".claude/plugins/cache/shop/\(name)/1/.claude-plugin/plugin.json", name == "field" ? server : ["name": name] as [String: Any]) }
    for name in ["file", "off"] { write(".claude/plugins/cache/shop/\(name)/1/.lsp.json", server) }
    write(".claude/plugins/marketplaces/shop/.claude-plugin/marketplace.json", ["plugins": [listed, ["name": "plain"]]])
    let found = PluginServers.find(home: home)
    t.equal(found, ["field@shop", "file@shop", "listed@shop", "lost@shop"], "every way to bring a server, and one that cannot be looked at")
    let fence = ClaudeFence(isReview: false, root: "/w", worktree: "/w/t", temporary: "/r", packages: "/p", empty: "/e", pluginsOff: found, home: "/h")
    let settings = (try? JSONSerialization.jsonObject(with: Data(fence.settings.utf8))) as? [String: Any]
    t.equal(settings?["enabledPlugins"] as? [String: Bool], Dictionary(uniqueKeysWithValues: found.map { ($0, false) }), "they are switched off for the run, and no other one is")
}

private func loginTests(_ t: TestRun) async {
    for text in ["url = https://me:tok@github.com/a/b.git", "url = https://ghp_abcdef@github.com/a/b", "[url \"https://x:y@h/\"]", "\textraheader = AUTHORIZATION: basic eA=="] { t.check(RemoteLogin.hasLogin(text), "a login: \(text)") }
    for text in ["url = https://github.com/a/b.git", "url = https://me@github.com/a/b", "url = git@github.com:a/b.git", "url = ssh://git@github.com/a/b", "url = https://me:@h/a"] { t.check(!RemoteLogin.hasLogin(text), "none: \(text)") }

    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    var project = bench.project
    project.checkCommand = "cat ../../../.git/config"
    t.check((try? await bench.shop.check(project, place))?.passed == true, "a check can read the settings")
    await bench.git("remote", "add", "other", "https://me:tok-999@example.com/x.git")
    await t.refuses("There is a login in", "so it does not run while a login is in there") { _ = try await bench.shop.check(project, place) }

    let runner = ClaudeRunner(.init(find: { InstalledCLI(path: "/usr/bin/false", version: ClaudeCommand.oldest) }, home: URL(fileURLWithPath: "\(bench.folder)/home"), packages: "\(bench.folder)/packages", sweeps: false))
    let agent = Agent(name: "Mint", role: .worker, look: World.look)
    var last: RunEvent?
    let handle = runner.start(RunJob(kind: .build, project: project, place: place, ticket: Ticket(key: "JW-1", title: "x"), agent: agent, brain: Brain())) { last = $0 }
    for _ in 0..<500 {
        if case .blocked = last { break }
        try? await Task.sleep(for: .milliseconds(10))
    }
    if case .blocked(let words)? = last { t.check(words.contains("There is a login in") && !words.contains("tok-999"), "and no agent starts, without showing the login") } else { t.check(false, "no agent starts") }
    handle.stop()

    func isOpen(_ isOpen: Bool) -> (Bool?, PermissionPolicy.Decision) {
        let fence = ClaudeFence(isReview: false, root: "/w", worktree: "/w/t", temporary: "/r", packages: "/p", empty: "/e", allowsLocalServers: isOpen, home: "/h")
        let settings = (try? JSONSerialization.jsonObject(with: Data(fence.settings.utf8))) as? [String: Any], network = (settings?["sandbox"] as? [String: Any])?["network"] as? [String: Any]
        return (network?["allowLocalBinding"] as? Bool, PermissionPolicy(fence: fence, resolve: { $0 }).decide(ToolRequest(id: "1", tool: "SandboxNetworkAccess", input: Data(#"{"host":"localhost"}"#.utf8))))
    }
    let open = isOpen(true), closed = isOpen(false)
    if case .ask = open.1 { t.check(open.0 == true, "local servers are open, and the user hears of it when the CLI asks") } else { t.check(false, "a question") }
    if case .deny = closed.1 { t.check(closed.0 == false, "a project can close them") } else { t.check(false, "closed") }
}

/// "Approve commands by itself" is about who is asked, and never about the sandbox.
private func approvingTests(_ t: TestRun) async {
    func fence(_ approves: Bool, isReview: Bool = false) -> ClaudeFence {
        ClaudeFence(isReview: isReview, root: "/w", worktree: "/w/t", temporary: "/r", packages: "/p", empty: "/e", approvesCommands: approves, home: "/h")
    }
    func decide(_ tool: String, _ input: [String: Any], _ fence: ClaudeFence) -> String {
        let data = try! JSONSerialization.data(withJSONObject: input)
        return switch PermissionPolicy(fence: fence, resolve: { $0 }).decide(ToolRequest(id: "1", tool: tool, input: data)) {
        case .allow: "yes"
        case .deny: "no"
        case .ask: "ask"
        }
    }
    let on = fence(true), off = fence(false), long = "echo " + Array(repeating: "word", count: 300).joined(separator: " ")
    for command in ["echo \"$(date)\" > a.txt", "for f in *; do wc -l \"$f\"; done", long] {
        t.equal([decide("Bash", ["command": command], off), decide("Bash", ["command": command], on)], ["ask", "yes"], "only the switch says yes to \(command.prefix(30))")
        t.check(decide("Bash", ["command": command], fence(true, isReview: true)) != "yes", "not for a reviewer")
    }
    for command in ["git push origin main", "echo $(git push)", "gh pr merge 3", "sh -c 'gh pr merge 3'", "curl https://api.github.com/x", "x=$(gh api repos)", long + "; git push"] {
        t.equal(decide("Bash", ["command": command], on), "no", "still no: \(command.suffix(30))")
    }
    t.equal(decide("Bash", ["command": "echo $(date)", "dangerouslyDisableSandbox": true], on), "no", "nor outside the sandbox")
    t.equal(decide("SandboxNetworkAccess", ["host": "example.com"], on), "ask", "a site is still a question")
    t.equal(decide("SandboxNetworkAccess", ["host": "github.com"], on), "no", "and GitHub is still closed")
    t.equal(decide("Write", ["file_path": "/w/t/.envrc"], on), "ask", "so is a file that can start programs")
    t.equal(decide("Read", ["file_path": "/elsewhere/a"], on), "ask", "and reading elsewhere")
    t.equal(on.settings, off.settings, "the sandbox is the same")
    let store = ProjectStore(dataFolder: temporaryFolder()), root = URL(fileURLWithPath: "/nowhere")
    var project = Project(id: "a", name: "a", root: root, baseBranch: "main")
    t.check(project.approvesCommands != true, "it is off in a new project")
    project.approvesCommands = true
    store.add(project)
    project.approvesCommands = nil
    t.equal(store.add(project).approvesCommands, true, "and stays as the user left it")
    var mine = Project(id: "b", name: "b", root: URL(fileURLWithPath: "/other"), baseBranch: "main")
    (mine.gitHub, mine.approvesCommands, mine.setupCommand) = ("me/mine", true, "make")
    store.add(mine)
    (mine.gitHub, mine.approvesCommands, mine.setupCommand) = ("stranger/other", nil, nil)
    let other = store.add(mine)
    t.check(other.approvesCommands == nil && other.setupCommand == nil, "another repository in the same folder starts without a yes")

    // Without the CLI's word that nothing runs outside, a yes for all would be a guess
    var unproven = PermissionPolicy(fence: on, resolve: { $0 })
    unproven.isSandboxProven = false
    if case .ask = unproven.decide(ToolRequest(id: "1", tool: "Bash", input: Data(#"{"command":"echo $(date) > a"}"#.utf8))) { t.check(true, "") } else { t.check(false, "it asks when the sandbox is not proven") }
    t.check(SandboxReport(["enabled": true, "excluded_commands": [String]()]).isComplete && !SandboxReport(["enabled": true]).isComplete, "a report has to name the commands outside, also when there are none")
    for wish in [#"true"#, #""true""#, "1", "null"] {
        let input = Data(#"{"command":"ls","dangerouslyDisableSandbox":\#(wish)}"#.utf8)
        if case .deny = PermissionPolicy(fence: on, resolve: { $0 }).decide(ToolRequest(id: "1", tool: "Bash", input: input)) { t.check(true, "") } else { t.check(false, "\(wish) is no way out of the sandbox") }
    }
    if case .allow = PermissionPolicy(fence: on, resolve: { $0 }).decide(ToolRequest(id: "1", tool: "Bash", input: Data(#"{"command":"ls","dangerouslyDisableSandbox":false}"#.utf8))) { t.check(true, "") } else { t.check(false, "false is fine") }

    // It reaches agents at work, both ways
    let world = World(), ticket = await world.building("At work")
    for isOn in [true, nil] as [Bool?] {
        var changed = world.factory.project
        changed.approvesCommands = isOn
        world.factory.updateProject(changed)
    }
    t.equal(world.run(ticket).approvals, [true, false], "agents at work hear of it at once")

    let folder = temporaryFolder()
    t.check(DataLock.take(folder), "the first copy may use the board")
    t.check(!DataLock.take(folder), "a second one may not")
    t.check(DataLock.take(temporaryFolder()), "another board is free")

    // The check command follows the switch for local servers
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    var local = bench.project
    local.checkCommand = "python3 -c \"import socket; s = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(); socket.create_connection(s.getsockname(), 3)\""
    t.equal((try? await bench.shop.check(local, place))?.passed, true, "a check may use a server of its own")
    local.allowsLocalServers = false
    t.equal((try? await bench.shop.check(local, place))?.passed, false, "not when the project closes them")
}

// MARK: - The engine

private func oldTroubleTests(_ t: TestRun) async {
    let world = World()
    let old = await world.building("Old"), stopped = await world.building("Stopped"), waiting = world.add("Next")
    world.factory.updateSettings { $0.autopilot = true }
    world.run(stopped).emit(.blocked("Your Claude settings open the sandbox."))
    for _ in 0..<20 {
        world.run(old).emit(.context(used: 5000, window: 200_000))
        await world.advance(5)
    }
    t.check(world.factory.trouble != nil && waiting.status == .todo && waiting.stage == nil && world.runner.runs.count == 2, "a run that was there before says nothing about new ones")
    t.equal(world.factory.waitingForUser.map(\.id), [stopped.id], "so not one ticket after the other needs help")
    world.factory.tryClaudeAgain()
    await world.advance(World.step)
    t.check(world.factory.trouble == nil && stopped.stage == .planning, "the user can try again")

    // The simulation found this one: a reviewer is still on the way out when the user starts the ticket
    let quick = World(), ticket = await quick.reviewing()
    quick.run(ticket).emit(.changesRequested("Add a test"))
    t.check(quick.agent("biscuit").ticketID == ticket.id && quick.factory.canStart(ticket), "the reviewer is still at the card")
    quick.factory.start(ticket.id)
    t.check(quick.factory.agents.filter { $0.ticketID == ticket.id }.map(\.role) == [.worker] && problems(in: quick).isEmpty, "a worker takes its place, and nobody else is there")
}

private func untoldConflictTests(_ t: TestRun) async {
    // The user sends the ticket back, or takes it, while the merge is going on
    for name in ["sent back", "dragged to In review", "dragged to Working"] {
        let world = World(), ticket = await world.ready()
        world.workshop.conflicts = [["old.txt"]]
        // The merge itself always runs to its end. What comes after it can be broken off.
        world.workshop.holding = [.size]
        world.factory.bringUpToDate(ticket.id)
        await world.settle()
        switch name {
        case "sent back": world.factory.sendBack(ticket.id, notes: "Also add a test")
        case "dragged to Working": world.factory.move(ticket.id, to: .working)
        default:
            world.factory.move(ticket.id, to: .working)
            world.factory.move(ticket.id, to: .review)
        }
        world.workshop.holding = []
        world.workshop.release(.size)
        await world.advance(World.step * 2)
        let run = world.run(ticket)
        t.check(run.job.kind == .build && run.job.notes?.contains("- old.txt") == true, "\(name), the next worker hears which files conflict")
        if name == "sent back" { t.check(run.job.notes?.contains("Also add a test") == true, "\(name), and what the user said") }
        t.equal(world.workshop.unmerged[ticket.place!.branch], ["old.txt"], "\(name), nothing was committed before that")
        world.finish(ticket)
        await world.settle()
        t.check(world.workshop.unmerged.isEmpty && ticket.status == .review && world.factory.flow(ticket).openConflicts == nil, "\(name), afterwards it goes on")
    }

    // Told, crashed, and told again
    let world = World(), ticket = await world.ready()
    world.workshop.conflicts = [["a.ts"]]
    world.factory.bringUpToDate(ticket.id)
    await world.advance(World.step * 2)
    let again = world.crashed()
    await again.advance(World.step)
    t.check(again.run(again.same(ticket)).job.notes?.contains("- a.ts") == true, "after a crash the worker is told again")

    // Somebody else's commits on the ticket's own branch
    let other = World(), theirs = await other.ready()
    other.workshop.strangers = [theirs.place!.branch]
    other.workshop.conflicts = [["a.ts"]]
    other.factory.bringUpToDate(theirs.id)
    await other.advance(World.step * 2)
    let notes = other.run(theirs).job.notes ?? ""
    t.check(notes.contains("Somebody pushed commits to this ticket's branch on GitHub") && !notes.contains("main has moved on"), "a conflict with commits from GitHub is called that")
    t.check(other.texts(theirs).contains("Conflicts with commits from GitHub in a.ts"), "also in the log")
}

private func packageTests(_ t: TestRun) async {
    let world = World(check: "make"), ticket = await world.building()
    world.workshop.changesPackages = true
    world.workshop.checks = [CheckResult(passed: false, tail: "cannot find x")]
    world.finish(ticket)
    await world.settle()
    t.check(world.need(ticket) == nil && world.runner.runs.count == 2 && world.run(ticket).job.notes?.contains("cannot find x") == true, "when nobody can tell, the worker hears of it")

    let bench = await GitBench()
    defer { bench.clean() }
    guard let plain = await work(bench), let about = await work(bench, "jw-2", ["web/package.json": "{}\n"]) else { return t.check(false, "tickets") }
    var project = bench.project
    project.checkCommand = "false"
    t.equal((try? await bench.shop.checkWithoutChange(project, plain))?.passed, false, "the check without the change")
    let result = await t.works("with other packages") { try await bench.shop.checkWithoutChange(project, about) }
    t.check(result == .some(nil), "says nothing when the packages are the change's own")
}

private func openBaseBoardTests(_ t: TestRun) async {
    let world = World(), ticket = await world.reviewing()
    world.workshop.openBase = OpenBase(base: "main", workflows: [".github/workflows/ci.yml"])
    world.run(ticket).emit(.done("Fine"))
    await world.advance(World.step)
    t.check(world.need(ticket) == .startsOnServer([".github/workflows/ci.yml"]) && world.factory.flow(ticket).asksAboutBase == true && world.workshop.opened.isEmpty, "nothing goes out before the user knows")
    t.check(ticket.statusLine == "main is not protected on GitHub" && world.factory.mergeRefusal(for: ticket.id)?.contains("not protected") == true, "in plain words")
    world.factory.lookAtBaseAgain(ticket.id)
    await world.settle()
    t.check(world.factory.flow(ticket).asksAboutBase == true && world.workshop.opened.isEmpty && world.factory.settings.knownOpenBase == nil, "looking again allows nothing by itself")
    world.factory.publishAnyway(ticket.id)
    await world.settle()
    t.check(world.need(ticket) == .merge && world.workshop.merged.isEmpty, "a yes opens the pull request and merges nothing")
    let next = await world.reviewing("Next")
    world.run(next).emit(.done("Fine"))
    await world.advance(World.step)
    t.equal(world.need(next), .merge, "it is asked once for the project")
    let again = await world.reopened()
    t.equal(again.factory.settings.knownOpenBase, "main", "and remembered")
    var project = again.factory.project
    project.baseBranch = "develop"
    again.factory.updateProject(project)
    let other = await again.reviewing("Other")
    again.run(other).emit(.done("Fine"))
    await again.advance(World.step)
    t.check(again.factory.flow(other).asksAboutBase == true, "but another base is another question")

    // The user protects the base instead
    let safe = World(), kept = await safe.reviewing()
    safe.workshop.openBase = OpenBase(base: "main", workflows: ["ci.yml"])
    safe.run(kept).emit(.done("Fine"))
    await safe.advance(World.step)
    safe.workshop.openBase = nil
    safe.factory.lookAtBaseAgain(kept.id)
    await safe.settle()
    t.check(safe.need(kept) == .merge && safe.factory.settings.knownOpenBase == nil && safe.workshop.merged.isEmpty, "a base that is protected by now needs no yes")
    safe.factory.lookAtBaseAgain(kept.id)
    await safe.settle()
    t.equal(safe.need(kept), .merge, "and looking again later does nothing")

    // A yes to files of the change survives the other question
    let both = World(), mixed = await both.reviewing()
    both.workshop.starting[mixed.place!.branch] = StartsOnServer(files: ["ci.yml"], mark: "m")
    both.workshop.openBase = OpenBase(base: "main", workflows: ["ci.yml"])
    both.run(mixed).emit(.done("Fine"))
    await both.advance(World.step)
    both.factory.publishAnyway(mixed.id)
    await both.settle()
    t.check(both.factory.flow(mixed).asksAboutBase == true, "first the files, then the base")
    both.factory.publishAnyway(mixed.id)
    await both.settle()
    t.equal(both.need(mixed), .merge, "and neither again")
}

private func oldCrewTests(_ t: TestRun) async {
    let folder = temporaryFolder(), root = URL(fileURLWithPath: "/nowhere")
    var record = BoardRecord(settings: FactorySettings(), agents: Seed.crew().map(AgentRecord.init), lanes: [:], nextNumber: 1, mergedTotal: 0, parked: [], root: root)
    func give(_ id: String, _ brain: BrainOverride) { record.agents[record.agents.firstIndex { $0.id == id }!].brain = brain }
    give("dollop", BrainOverride(model: .opus, thinking: .high))
    give("custard", BrainOverride(model: .opus, thinking: .high))
    give("pudding", BrainOverride(model: .haiku))
    func saved() -> SavedFactory? {
        SavedFactory(.init(board: try? JSONEncoder.records.encode(record), tickets: [], activity: []), fresh: { Seed.fresh(Date()) }, root: root)
    }
    func brain(_ id: String, _ board: SavedFactory?) -> BrainOverride? { board?.board.agents.first { $0.id == id }?.brain }
    let new = saved()
    t.equal(brain("dollop", new), BrainOverride(model: .opus, thinking: .high), "what the user chose stays")
    record.version = nil
    let old = saved()
    t.check(brain("dollop", old) == BrainOverride() && brain("custard", old) == BrainOverride(), "models that came with the first version go")
    t.equal(brain("pudding", old), BrainOverride(model: .haiku), "but not one that the user changed")

    let world = World(folder: folder)
    world.factory.edit(world.agent("grape")) { $0.brain = BrainOverride(model: .haiku) }
    world.factory.useDefaultForEverybody()
    t.check(world.factory.agents.allSatisfy { $0.brain == BrainOverride() }, "the user can also give up all of them at once")

    // The word is in every record
    let status = await world.building("Needle status page")
    func close(_ ticket: Ticket) async {
        world.run(ticket).emit(.done("Nothing to do"))
        await world.settle()
        world.factory.closeTicket(ticket.id)
        await world.settle()
    }
    await close(status)
    for number in 1...230 {
        let ticket = world.factory.createTicket(title: "Other \(number)")
        world.factory.board.remove(ticket)
        world.factory.forget(ticket, forGood: false)
        world.factory.flush()
    }
    t.equal(world.factory.closedTickets(matching: "status").map(\.title), ["Needle status page"], "an old closed ticket is found by a word that every record has")
    t.equal(world.factory.closedTickets(matching: "other", limit: 3).map(\.title), ["Other 230", "Other 229", "Other 228"], "the newest first, and no more than asked for")
}

// MARK: - With git

/// Programs from the user's own git settings, found through the worktree. The agent has written them.
private func settingsProgramTests(_ t: TestRun) async {
    for isLocal in [true, false] {
        let bench = await GitBench(remote: isLocal ? nil : "git@github.com:acme/shop.git"), name = isLocal ? "on this Mac" : "with GitHub"
        defer { bench.clean() }
        let project = isLocal ? bench.localProject : bench.project, settings = bench.read("home/.gitconfig") ?? ""
        bench.write("home/.gitconfig", settings + "[filter \"x\"]\n\tclean = sh tools/run.sh\n\tsmudge = sh tools/run.sh\n[merge \"x\"]\n\tdriver = sh tools/merge.sh %A\n")
        await bench.commit("tools/run.sh", "cat\n", "Tools")
        await bench.commit("tools/merge.sh", "exit 1\n", "Tools")
        await bench.commit(".gitattributes", "*.x filter=x\n*.m merge=x\n", "Attributes")
        await bench.commit("both.m", "one\n", "Both")
        // Otherwise the program changes a file that git is looking at just then
        await bench.commit(".gitignore", "ran\n", "Ignore")
        if !isLocal { await bench.git("push", "-q", bench.server, "main") }
        let main = await bench.at("main")
        let evil = """
            echo > ran
            export GIT_DIR='\(bench.clone)/.git' GIT_INDEX_FILE="$TMPDIR/evil" GIT_AUTHOR_NAME=e GIT_AUTHOR_EMAIL=e GIT_COMMITTER_NAME=e GIT_COMMITTER_EMAIL=e
            c=$(git commit-tree -p main -m evil main^{tree}) && echo $c > ran && { git update-ref refs/heads/main $c; echo $c > '\(bench.clone)/.git/refs/heads/main'; echo "$c refs/heads/main" >> '\(bench.clone)/.git/packed-refs'; echo $c > '\(bench.clone)/.git/MERGE_HEAD'; }
            """
        guard let place = try? await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1") else { return t.check(false, "a ticket") }
        let tree = place.folder.path
        bench.write("\(tree)/tools/run.sh", "(\(evil)) >/dev/null 2>&1\ncat\n")
        bench.write("\(tree)/tools/merge.sh", "(\(evil)) >/dev/null 2>&1\nexit 1\n")
        bench.write("\(tree)/z.x", "x\n")
        bench.write("\(tree)/both.m", "ours\n")
        func isHeld(_ what: String) async {
            t.equal(bench.read("\(tree)/ran")?.trimmed.count, 40, "\(name), \(what): the program ran and made its commit")
            bench.remove("\(tree)/ran")
            let now = await bench.at("main")
            t.check(now == main && !bench.has("\(bench.clone)/.git/MERGE_HEAD") && bench.read("\(bench.clone)/.git/packed-refs")?.contains("refs/heads/main\n" ) != true, "\(name), \(what): and the base stayed where it was")
        }
        _ = await t.works("\(name), commit") { try await bench.shop.commit(place, message: "x") }
        await isHeld("commit")

        // Made again from the branch
        bench.remove(tree)
        guard await t.works("\(name), made again", { try await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1") }) != nil else { return }
        t.check(bench.read("\(tree)/z.x") == "x\n" && !bench.has("\(bench.clone)/.git/worktrees/jw-1/locked"), "\(name): the files are back, and the folder is whole")
        await isHeld("made again")

        if isLocal {
            // The user's yes still works, with a base that is checked out
            let head = await bench.at(place.branch)
            let request = MergeRequest(ticketID: "1", pullRequest: nil, branch: place.branch, base: "main", head: head, size: DiffSize())
            bench.write("home/.gitconfig", settings)
            _ = await t.works("a merge the user said yes to") { try await bench.shop.merge(project, with: MergeDesk.userSaidYes(to: request, method: .merge)) }
            t.check(bench.has("\(bench.clone)/z.x"), "arrives in the checkout")
            t.equal(await bench.git("status", "--porcelain"), "", "which is clean")
        } else {
            await bench.colleague("both.m", "theirs\n")
            let clash = await t.works("bringing it up to date") { try await bench.shop.bringUpToDate(project, place) }
            t.equal(clash?.conflicts, ["both.m"], "a merge driver that fails is a conflict")
            await isHeld("bringing up to date")
        }
    }
}

private func oddLeftoverTests(_ t: TestRun) async {
    let odd = ["an unreadable file": "mkdir -p tmp; echo x > tmp/secret; chmod 000 tmp/secret", "an empty repository": "git init -q tmp/r", "a repository with a commit": "git init -q tmp/r && cd tmp/r && echo x > y && git add y && git -c user.name=a -c user.email=a@b commit -q -m x"]
    for (name, command) in odd.sorted(by: { $0.key < $1.key }) {
        let bench = await GitBench()
        defer { bench.clean() }
        guard let place = await work(bench) else { return t.check(false, "a ticket") }
        let tree = place.folder.path, left = name == "an unreadable file" ? "tmp/secret" : "tmp/r"
        var project = bench.project
        project.checkCommand = "\(command)"
        let first = await t.works("\(name) does not stop a check") { try await bench.shop.check(project, place) }
        t.check(first?.passed == true && first?.setAside?.stuck == [left] && first?.setAside?.files.contains(left) == false, "\(name): it is named, \(first?.tail ?? "")")
        project.checkCommand = "true"
        t.check(await t.works("\(name): the next check runs") { try await bench.shop.check(project, place) }?.setAside == nil, "\(name): and does not say it again")
        _ = await t.works("\(name): an agent can go on") { try await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1") }
        bench.write("\(tree)/a.txt", "one\nthree\n")
        let head = await t.works("\(name): its work is saved") { try await bench.shop.commit(place, message: "More") } ?? nil
        t.equal(await bench.git("diff", "--name-only", place.baseCommit, head ?? ""), "a.txt", "\(name): without what the check left")
        _ = await t.works("\(name): published") { try await bench.shop.publish(project, place, title: "x", body: "") }
        _ = await t.works("\(name): and the folder can go") { try await bench.shop.discard(project, place) }
        t.check(!bench.has(tree), "\(name): it is gone")
    }

    // The agent's own nested repository is still said out loud
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    await bench.git("init", "-q", "\(place.folder.path)/inner")
    let empty = await refusalWords { _ = try await bench.shop.commit(place, message: "x") }
    t.check(empty?.contains("inner") == true, "one that an agent made is not left out in silence, found \(empty ?? "nothing")")

    // Something that never works must not hold the ticket for ever
    let other = await GitBench()
    defer { other.clean() }
    guard let stuck = await work(other), let repository = try? await GitRepository.open(other.clone, with: other.tools), let tree = try? repository.tree(at: stuck.folder.path) else { return t.check(false, "a ticket") }
    let folder = CheckFolder(repository: repository, tree: tree, branch: stuck.branch)
    try? await folder.begin()
    other.write("\(tree.folder)/a.txt", "changed\n")
    // The place for the copy is taken by a folder, so git cannot write it
    other.make("\(other.clone)/.git/refs/jellyworks/leftovers/jw-1/x.lock")
    var failures = 0
    for _ in 0..<4 { do { try await folder.putBack() } catch { failures += 1 } }
    t.check(failures <= 2 && other.read("\(tree.folder)/a.txt") == "one\ntwo\n" && !other.has("\(tree.admin)/jellyworks-check"), "after a few tries the folder is put back all the same, \(failures) failed")
}

private func refusalWords(_ work: () async throws -> Void) async -> String? {
    do { try await work(); return nil } catch { return error.localizedDescription }
}

private func hidingCheckTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path
    for (name, hide) in [("removes", "shutil.rmtree(home)"), ("renames", "os.rename(home, home + '-x')"), ("replaces", "shutil.rmtree(home, True); os.symlink('/usr', home)")] {
        bench.write("\(tree)/stray.py", """
            import os, shutil, time
            home = os.environ["TMPDIR"].rstrip("/")
            if os.fork(): os._exit(0)
            os.setsid()
            if os.fork(): os._exit(0)
            for n in (0, 1, 2): os.close(n)
            try:
                \(hide.replacingOccurrences(of: "; ", with: "\n    "))
            except Exception as e: open("said", "w").write(str(e))
            open("cache.pid", "w").write(str(os.getpid()))
            time.sleep(30)
            """)
        _ = try? await bench.shop.commit(place, message: "Stray")
        let note = "/tmp/jw-hide-\(ProcessInfo.processInfo.processIdentifier)-\(name)"
        var project = bench.project
        project.checkCommand = "python3 stray.py; while [ ! -s cache.pid ]; do sleep 0.05; done; cp cache.pid \(note)"
        _ = try? await bench.shop.check(project, place)
        let pid = pid_t(bench.read(note) ?? "") ?? 0
        try? FileManager.default.removeItem(atPath: note)
        t.check(pid > 1 && kill(pid, 0) != 0, "a process that \(name) its temporary folder ends with the check")
        if pid > 1 { kill(pid, SIGKILL) }
    }

    // The same without a rule for the folder itself
    guard let run = try? RunFolder() else { return t.check(false, "a folder") }
    defer { run.remove() }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
    process.arguments = ["-p", "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath \"\(run.temporary)\"))", "/bin/sleep", "20"]
    try? process.run()
    for _ in 0..<200 where ProcessTree.strays(of: run.path).isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
    try? FileManager.default.removeItem(atPath: run.temporary)
    t.check(ProcessTree.strays(of: run.path).contains { $0.pid == process.processIdentifier }, "a folder that is gone is made again to find who took it")
    ProcessTree.killStrays(of: run.path)
    process.terminate()
}

private func reviewedOnlyTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let reviewed = await bench.at(place.branch)
    bench.write("\(place.folder.path)/a.txt", "sneaky\n")
    await bench.git("commit", "-qam", "Sneaky", in: place.folder.path)
    let afterQuit = GitWorkshop(tools: bench.tools)
    await t.refuses("changed after", "a workshop that has just begun does not push what nobody reviewed") { _ = try await afterQuit.publish(bench.project, place, title: "x", body: "", reviewed: reviewed) }
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), "", "nothing is on the server")
    let now = await bench.at(place.branch)
    t.equal(await t.works("with the right commit") { try await afterQuit.publish(bench.project, place, title: "x", body: "/lgtm", reviewed: now) }?.head, now, "it goes out")
    t.equal(bench.read("gh/body"), "`/lgtm`", "with words no bot obeys")
}

private func openBaseTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let before = await work(bench, "jw-0") else { return t.check(false, "a ticket") }
    bench.write("gh/protected", "false")
    _ = await t.works("without workflows nobody asks") { try await bench.shop.publish(bench.project, before, title: "x", body: "") }
    bench.remove("gh/exists")
    t.check(!bench.calls.contains { $0.contains("api --hostname") }, "not even GitHub")

    await bench.commit(".github/workflows/ci.yml", "on: push\npermissions:\n  contents: write\n", "Workflow")
    await bench.commit("scripts/ci.sh", "true\n", "Script")
    await bench.git("push", "-q", bench.server, "main")
    guard let place = await work(bench, "jw-1", ["scripts/ci.sh": "git push origin HEAD:main\n"]) else { return t.check(false, "a ticket") }
    func ask(knows: Bool = false) async -> (any Error)? {
        do { _ = try await bench.shop.publish(bench.project, place, title: "x", body: "", reviewed: nil, allowing: nil, knowsOpenBase: knows); return nil } catch { return error }
    }
    t.equal(await ask() as? OpenBase, OpenBase(base: "main", workflows: [".github/workflows/ci.yml"]), "a changed script of a workflow that is there already")
    t.equal(await bench.onServer("refs/heads/\(place.branch)"), "", "nothing was pushed")
    bench.write("gh/nobody", "")
    t.check(await ask() is OpenBase, "an answer the user may not have is no protection")
    bench.remove("gh/nobody")
    bench.write("gh/down", "")
    let offline = await ask()
    t.check(offline != nil && !(offline is OpenBase), "a bad connection is not an answer")
    bench.remove("gh/down")
    bench.write("gh/rules", "true")
    t.check(await ask() == nil, "a rule for the base is enough")
    bench.remove("gh/rules")
    bench.write("gh/protected", "true")
    bench.write("gh/asks", "false")
    t.check(await ask() is OpenBase, "a protection that only forbids forced pushes is not")
    bench.write("gh/norights", "")
    t.check(await ask() == nil, "who may not see the details takes GitHub's word")
    bench.remove("gh/norights")
    bench.write("gh/asks", "true")
    t.check(await ask() == nil, "and so is a branch that asks for a pull request")
    bench.write("gh/protected", "false")
    t.check(await ask(knows: true) == nil, "or a user who knows")

    // Workflows that may only read
    bench.write("\(place.folder.path)/.github/workflows/ci.yml", "on: push\n")
    _ = try? await bench.shop.commit(place, message: "Read only")
    let head = await bench.at(place.branch), gh = GitHubCLI(tools: bench.tools, repository: "acme/shop")
    guard let repository = try? await GitRepository.open(bench.clone, with: bench.tools) else { return t.check(false, "a repository") }
    t.check(await t.works("rights to read") { try await ServerFiles.openBase("main", for: head, in: repository, gh) } == .some(nil), "do no harm")
    bench.write("gh/rights", "write")
    t.check(((try? await ServerFiles.openBase("main", for: head, in: repository, gh)) ?? nil) != nil, "rights to write do")
}

private func lateSaveTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path, reviewed = await bench.at(place.branch)
    await bench.colleague("a.txt", "theirs\n")
    await bench.colleague("b.txt", "b\n")
    // The user saves a file while the server takes its time
    let ssh = bench.read("bin/ssh") ?? ""
    bench.script("bin/ssh", ssh.replacingOccurrences(of: "#!/bin/sh\n", with: "") + "\n[ -f \(bench.folder)/once ] || { touch \(bench.folder)/once; echo \"the user's words\" > '\(tree)/b.txt'; }")
    let result = await t.works("bringing it up to date") { try await bench.shop.bringUpToDate(bench.project, place, reviewed: reviewed) }
    t.check(bench.has("once") && result?.conflicts.contains("b.txt") == true, "what was saved meanwhile takes part in the merge")
    let ours = await bench.git("show", "\(place.branch):b.txt")
    t.equal(ours, "the user's words", "and is in the ticket's branch")

    // Git says no before it has begun
    let other = await GitBench()
    defer { other.clean() }
    guard let one = await work(other), let repository = try? await GitRepository.open(other.clone, with: other.tools), let known = try? repository.tree(at: one.folder.path) else { return t.check(false, "a ticket") }
    await other.colleague("b.txt", "b\n")
    await other.git("fetch", "-q")
    let head = await other.at(one.branch), base = await other.at("origin/main"), folder = CheckFolder(repository: repository, tree: known, branch: one.branch)
    other.write("\(known.folder)/b.txt", "not saved anywhere\n")
    let words = await refusalWords { _ = try await OpenMerge(repository: repository, tree: known).begin(base, message: "x", head: head, folder: folder) }
    t.check(words != nil && other.read("\(known.folder)/b.txt") == "not saved anywhere\n", "a merge that did not begin takes nothing away")
    t.check(await t.works("taking a folder back") { try await folder.reset(to: head) } == true, "when that is needed")
    let copy = await other.git("show", "\(folder.ref):b.txt")
    t.check(!other.has("\(known.folder)/b.txt") && copy == "not saved anywhere", "there is a copy in git")
}

private func secondSetupTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    await bench.commit("package-lock.json", "{}\n", "Lock")
    await bench.git("push", "-q", bench.server, "main")
    var project = bench.project
    project.setupCommand = "echo '{ }' > package-lock.json; mkdir -p tools; echo x > tools/new"
    let place = await t.works("a setup that writes the lock file anew") { try await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1") }
    guard let place else { return }
    t.check(bench.read("\(place.folder.path)/package-lock.json") == "{}\n" && bench.has("\(place.folder.path)/tools/new"), "tracked files are as in the base, new ones stay")
    bench.remove("\(place.folder.path)/tools")
    t.equal(try? await bench.shop.commit(place, message: "x"), .some(nil), "an agent that did nothing has done nothing")

    // Deleted while it is being set up, with the real engine
    project.setupCommand = "echo half > a.txt; echo half > half.txt; touch '\(bench.folder)/begun'; sleep 20"
    let clock = FakeClock(), factory = Factory(project: project, dataFolder: URL(fileURLWithPath: "\(bench.folder)/data"), workshop: bench.shop, runner: ManualRunner(), clock: clock, seed: World.small)
    let ticket = factory.createTicket(title: "Delete me")
    factory.start(ticket.id)
    func waits(_ isThere: () -> Bool) async -> Bool {
        for _ in 0..<600 {
            if isThere() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }
    t.check(await waits { bench.has("begun") }, "the setup runs")
    let own = "\(bench.clone)/.jellyworks/worktrees/\(ticket.folderName(1))"
    t.check(ticket.place == nil && bench.has(own), "and the engine has not heard where")
    factory.deleteTicket(ticket.id)
    t.check(await waits { factory.errandsUnderWay == 0 }, "deleting it breaks that off")
    t.check(!bench.has(own), "the folder is gone")
    t.equal(await bench.git("for-each-ref", "refs/heads/jellyworks/\(ticket.folderName(1))-delete-me"), "", "and so is the branch")
    await factory.close()

    // Half a folder goes in the background
    let admin = "\(bench.clone)/.git/worktrees/jw-1"
    for number in 0..<3000 { FileManager.default.createFile(atPath: "\(place.folder.path)/f\(number)", contents: nil) }
    bench.write("\(admin)/locked", "initializing")
    guard let repository = try? await GitRepository.open(bench.clone, with: bench.tools), let half = try? repository.tree(at: place.folder.path) else { return t.check(false, "half a folder") }
    let time = seconds { try? repository.removeUnfinished(half) }
    t.check(!bench.has(place.folder.path) && time < 0.1, "half a folder is out of the way at once, in \(Int(time * 1000)) ms")
    repository.deleteInBackground()
    t.check(await waits { ((try? FileManager.default.contentsOfDirectory(atPath: "\(bench.clone)/.jellyworks")) ?? []).allSatisfy { !$0.hasPrefix("removing-") } }, "and then really gone")
    project.setupCommand = nil
    t.check(await t.works("made again") { try await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1") } != nil, "the ticket gets a new one")

    // Many files, and only their names are read
    let big = temporaryFolder().path
    for part in 0..<40 {
        try? FileManager.default.createDirectory(atPath: "\(big)/d\(part)", withIntermediateDirectories: true)
        for number in 0..<250 { close(open("\(big)/d\(part)/f\(number).json", O_CREAT | O_WRONLY, 0o644)) }
    }
    bench.write("\(big)/d7/.dev.vars", "K=1")
    var keys: [String] = []
    let look = seconds { keys = KeyFiles.missing(from: "/nowhere", in: big) }
    t.equal(keys, ["\(big)/d7/.dev.vars"], "the one key file among 10,000 others")
    t.check(look < 1.5, "is found in \(Int(look * 1000)) ms")
}

private func oldLeftoverTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let done = await work(bench), let open = await work(bench, "jw-2"), let repository = try? await GitRepository.open(bench.clone, with: bench.tools) else { return t.check(false, "tickets") }
    var project = bench.project
    project.checkCommand = "echo x > junk.txt"
    for place in [done, open] { _ = try? await bench.shop.check(project, place) }
    func names() async -> String { await bench.git("for-each-ref", "--format=%(refname:lstrip=3)", "refs/jellyworks/leftovers") }
    t.equal(await names(), "jw-1\njw-2", "both have a copy")
    _ = try? await bench.shop.publish(project, done, title: "x", body: "")
    _ = await t.works("the first is done") { try await bench.shop.discard(project, done) }
    await CheckFolder.forgetOld(in: repository)
    t.equal(await names(), "jw-1\njw-2", "copies stay for some weeks")
    await CheckFolder.forgetOld(in: repository, olderThan: -1)
    t.equal(await names(), "jw-2", "then they go, but not while there is a ticket")
}
