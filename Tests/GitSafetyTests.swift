import Foundation

// What went wrong once with real git, and must not again.

func gitSafetyTests(_ t: TestRun) async {
    let groups: [(String, (TestRun) async -> Void)] = [
        ("git: the folder around a check", checkFolderTests), ("git: keys and strays", keyFileTests), ("git: files a server runs", serverFileTests),
        ("git: work nobody has reviewed", unseenTests), ("git: conflicts without markers", silentConflictTests),
        ("git: commits from GitHub", foreignCommitTests), ("git: broken folders", brokenFolderTests), ("git: a moved project", movedTests),
        ("git: setting up a new copy", newCopyTests), ("git: breaking off", breakOffTests),
    ]
    for (name, work) in groups { await t.run(name, work) }
    rmdir(realPath(NSTemporaryDirectory()) + "/jw-git-tests")
}

private func work(_ bench: GitBench, _ name: String = "jw-1", _ files: [String: String] = ["a.txt": "one\ntwo\n"]) async -> Workplace? {
    guard let place = try? await bench.shop.prepare(bench.project, branch: name, folderName: name) else { return nil }
    for (file, text) in files { bench.write("\(place.folder.path)/\(file)", text) }
    _ = try? await bench.shop.commit(place, message: "Change")
    return place
}

private func waits(_ seconds: Double = 10, for condition: () async -> Bool) async -> Bool {
    let end = ProcessInfo.processInfo.systemUptime + seconds
    while ProcessInfo.processInfo.systemUptime < end {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}

private func checkFolderTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench, "jw-1", ["a.txt": "mine\n", ".gitignore": "cache/\n", "gone.txt": "x\n"]) else { return t.check(false, "a ticket") }
    let tree = place.folder.path, admin = "\(bench.clone)/.git/worktrees/jw-1", ref = "refs/jellyworks/leftovers/jw-1"
    func project(_ command: String) -> Project {
        var project = bench.project
        project.checkCommand = command
        return project
    }
    bench.write("\(tree)/unsaved.txt", "not saved yet\n")

    // The user has the folder open and saves something while a check runs
    let slow = Task { try await bench.shop.check(project("touch cache-was-here; mkdir -p cache; touch cache/ready; sleep 1.5"), place) }
    t.check(await waits { bench.has("\(tree)/cache/ready") }, "a check runs")
    bench.write("\(tree)/a.txt", "the user's own words\n")
    bench.write("\(tree)/notes.txt", "a thought\n")
    bench.remove("\(tree)/gone.txt")
    let result = try? await slow.value
    t.check(result?.passed == true, "it passes")
    t.equal(result?.setAside, SetAside(files: ["a.txt", "cache-was-here", "gone.txt", "notes.txt"], ref: ref), "what changed meanwhile is named")
    t.equal(await bench.git("show", "\(ref):a.txt"), "the user's own words", "and git keeps it")
    t.check(bench.read("\(tree)/a.txt") == "mine\n" && bench.has("\(tree)/gone.txt") && !bench.has("\(tree)/notes.txt"), "the folder is as it was")
    t.check(bench.read("\(tree)/unsaved.txt") == "not saved yet\n" && bench.has("\(tree)/cache/ready"), "with what was not saved, and with caches")
    _ = try? await bench.shop.check(project("echo later > later.txt"), place)
    let later = await bench.git("show", "\(ref):later.txt"), before = await bench.git("show", "\(ref)~1:notes.txt")
    t.check(later == "later" && before == "a thought", "the next time does not lose the last one")
    t.equal((try? await bench.shop.check(project("true"), place))?.setAside, nil, "a check that changes nothing says nothing")

    // Broken off
    bench.remove("\(tree)/cache")
    let broken = Task { try await bench.shop.check(project("echo x > junk.txt; echo changed > a.txt; mkdir -p cache; touch cache/ready; sleep 20"), place) }
    t.check(await waits { bench.has("\(tree)/cache/ready") }, "another one runs")
    broken.cancel()
    t.check((try? await broken.value) == nil, "and is broken off")
    t.check(!bench.has("\(tree)/junk.txt") && bench.read("\(tree)/a.txt") == "mine\n", "it leaves nothing behind")
    t.check(!bench.has("\(admin)/jellyworks-check"), "and nothing to make good")

    // The app is gone in the middle of it
    guard let repository = try? await GitRepository.open(bench.clone, with: bench.tools), let known = try? repository.tree(at: tree) else { return t.check(false, "a folder") }
    let folder = CheckFolder(repository: repository, tree: known, branch: place.branch)
    _ = folder.takeAside()
    try? await folder.begin()
    bench.write("\(tree)/junk.txt", "x")
    let head = try? await GitWorkshop(tools: bench.tools).commit(place, message: "After a crash")
    t.check(!bench.has("\(tree)/junk.txt") && bench.has("\(tree)/unsaved.txt"), "after a crash the next step tidies up first")
    t.equal(await bench.git("diff", "--name-only", place.baseCommit, head ?? ""), ".gitignore\na.txt\ngone.txt\nunsaved.txt", "so the junk is not committed")

    // Without the change
    let index = bench.read("\(admin)/HEAD"), kept = "\(tree)/cache/ready"
    bench.write(kept, "built before")
    let base = try? await bench.shop.checkWithoutChange(project("cat a.txt; ls; echo x > a.txt"), place)
    t.check(base?.passed == true && base?.tail.hasPrefix("one\n") == true && base?.tail.contains("gone.txt") == false, "the same check can run without the change")
    t.check(bench.read("\(tree)/a.txt") == "mine\n" && bench.has("\(tree)/gone.txt") && bench.has("\(tree)/unsaved.txt"), "and the change is back afterwards")
    let status = await bench.git("status", "--porcelain", in: tree), now = await bench.at(place.branch)
    t.check(status.isEmpty && bench.read("\(admin)/HEAD") == index && now == head, "git did not notice")
    t.check(bench.read(kept) == "built before", "what the change ignores stays where it is")
}

private func keyFileTests(_ t: TestRun) async {
    let names = [".env", ".env.local", ".ENV", "server.pem", "id_rsa", "credentials.json", "wallet.json", "x.key", ".npmrc", "client_secret_1.json"]
    let harmless = [".env.example", "id_rsa.pub", "environment.ts", "keyboard.txt", "monkey", "pem", "a.env.ts", "tokens.css"]
    for name in names + harmless {
        let found = KeyFiles.patterns.contains { (name as NSString).range(of: "^\($0)$", options: .regularExpression).location != NSNotFound }
            && (name as NSString).range(of: "^\(KeyFiles.samples)$", options: .regularExpression).location == NSNotFound
        t.check(KeyFiles.contains("a/\(name)") == names.contains(name) && found == names.contains(name), "\(name) by its name, in both ways")
    }

    let bench = await GitBench()
    defer { bench.clean() }
    await bench.commit("test/fixture.key", "a key for tests", "Fixture")
    await bench.git("push", "-q", bench.server, "main")
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path
    for file in [".env", "apps/web/.env.production", "apps/[id]/deploy.pem", ".env.example", "node_modules/x/test.pem", "plain.txt"] { bench.write("\(bench.clone)/\(file)", "secret\n") }
    t.equal(Set(KeyFiles.missing(from: tree, in: bench.clone)), Set([".env", "apps/web/.env.production", "apps/[id]/deploy.pem"].map { "\(bench.clone)/\($0)" }), "keys that only the main checkout has")
    func check(_ command: String) async -> CheckResult? {
        var project = bench.project
        project.checkCommand = command
        return try? await bench.shop.check(project, place)
    }
    for file in [".env", "apps/web/.env.production", "apps/[id]/deploy.pem"] { t.check(await check("cat '\(bench.clone)/\(file)'")?.passed == false, "a check cannot read \(file)") }
    t.check(await check("cat ../../../.env")?.passed == false, "nor on a way around")
    for file in [".env.example", "node_modules/x/test.pem", "plain.txt"] { t.check(await check("cat '\(bench.clone)/\(file)'")?.passed == true, "but \(file)") }
    t.check(await check("cat test/fixture.key && echo x > .env && cat .env")?.passed == true, "and what is in its own folder")
    _ = try? await bench.shop.checkWithoutChange(bench.project, place)

    // Two forks and a session of its own lead nowhere. Its sandbox still tells whose it is.
    bench.write("\(tree)/stray.py", """
        import os, time
        if os.fork(): os._exit(0)
        os.setsid()
        if os.fork(): os._exit(0)
        for n in (0, 1, 2): os.close(n)
        open("stray.pid", "w").write(str(os.getpid()))
        time.sleep(1.5)
        open("late.txt", "w").write("late")
        time.sleep(30)
        """)
    _ = try? await bench.shop.commit(place, message: "Stray")
    _ = await check("mkdir -p keep; python3 stray.py; while [ ! -s stray.pid ]; do sleep 0.05; done; cat stray.pid; echo; cp stray.pid /tmp/jw-stray-\(ProcessInfo.processInfo.processIdentifier)")
    let note = "/tmp/jw-stray-\(ProcessInfo.processInfo.processIdentifier)", pid = pid_t(bench.read(note) ?? "") ?? 0
    try? FileManager.default.removeItem(atPath: note)
    t.check(pid > 1 && kill(pid, 0) != 0, "a daemon ends with the check that started it")
    try? await Task.sleep(for: .seconds(1.8))
    t.check(!bench.has("\(tree)/late.txt"), "so it writes nothing later")

    // Other programs with a sandbox of their own are none of ours
    guard let run = try? RunFolder() else { return t.check(false, "a folder for a run") }
    defer { run.remove() }
    func start(writing folder: String) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.arguments = ["-p", "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath \"\(folder)\"))", "/bin/sleep", "20"]
        try? process.run()
        return process
    }
    let ours = start(writing: run.temporary), wide = start(writing: "/private/tmp"), elsewhere = start(writing: tree)
    defer { for process in [ours, wide, elsewhere] { process.terminate() } }
    t.check(await waits { ProcessTree.strays(of: run.path).map(\.pid) == [ours.processIdentifier] }, "only what belongs to the run counts as its stray")
    ProcessTree.killStrays(of: run.path)
    t.check(await waits { !ours.isRunning }, "it is ended")
    t.check(wide.isRunning && elsewhere.isRunning, "and another tool that may write in all of /tmp is not")
}

private func serverFileTests(_ t: TestRun) async {
    for path in [".github/workflows/a.yml", ".GitHub/Workflows/a.yml", ".github", ".github/workflows", ".github/actions/x/index.js", "tools/action.yml", ".gitlab-ci.yml", "sub/Jenkinsfile", ".circleci/config.yml"] {
        t.check(ServerFiles.contains(path), "\(path) counts")
    }
    for path in [".github/CODEOWNERS", ".github/ISSUE_TEMPLATE/a.md", "docs/workflows/a.yml", "src/actions.ts", "a.txt"] { t.check(!ServerFiles.contains(path), "\(path) does not") }

    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await work(bench, "jw-1", ["a.txt": "x\n", ".github/workflows/merge.yml": "on: push\n"]) else { return t.check(false, "a ticket") }
    func ask(_ mark: String? = nil) async -> StartsOnServer? {
        do { _ = try await shop.publish(project, place, title: "x", body: "", allowing: mark); return nil } catch { return error as? StartsOnServer }
    }
    let first = await ask()
    t.equal(first?.files, [".github/workflows/merge.yml"], "a workflow is not pushed unasked")
    t.check(await bench.onServer("refs/heads/\(place.branch)").isEmpty && bench.calls.allSatisfy { !$0.contains("pr create") }, "nothing is on the server, not even the branch")
    t.equal(await ask("something else")?.mark, first?.mark, "nor with a yes to something else")
    let allowed = await ask(first?.mark), pushed = await bench.onServer("refs/heads/\(place.branch)")
    t.check(allowed == nil && !pushed.isEmpty, "with the user's yes it is")
    bench.write("\(place.folder.path)/b.txt", "more\n")
    _ = try? await shop.commit(place, message: "More")
    t.check(await ask(first?.mark) == nil, "a yes holds while these files stay as they are")
    bench.write("\(place.folder.path)/.github/workflows/merge.yml", "on: push\njobs: {}\n")
    _ = try? await shop.commit(place, message: "Changed")
    let second = await ask(first?.mark)
    t.check(second != nil && second?.mark != first?.mark, "and is asked for again when one of them changes")

    guard let other = try? await shop.prepare(project, branch: "jw-2", folderName: "jw-2") else { return t.check(false, "a ticket") }
    bench.write("\(other.folder.path)/ci/workflows/merge.yml", "on: push\n")
    try? FileManager.default.createSymbolicLink(atPath: "\(other.folder.path)/.github", withDestinationPath: "ci")
    _ = try? await shop.commit(other, message: "Link")
    do { _ = try await shop.publish(project, other, title: "x", body: ""); t.check(false, "a link in its place") } catch { t.equal((error as? StartsOnServer)?.files, [".github"], "a link in its place counts too") }
}

private func unseenTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path, reviewed = await bench.at(place.branch)

    let same = try? await shop.bringUpToDate(project, place, reviewed: reviewed)
    t.check(same?.needsReview == false && same?.head == reviewed, "nothing new, nothing to review")
    await bench.colleague("b.txt", "two\n")
    let clean = try? await shop.bringUpToDate(project, place, reviewed: reviewed)
    t.check(clean?.needsReview == false && clean?.head != reviewed, "a merge that git made by itself needs no review")

    // Something was written to the folder after the review
    bench.write("\(tree)/late.txt", "nobody has seen this\n")
    let late = try? await shop.bringUpToDate(project, place, reviewed: reviewed)
    t.check(late?.needsReview == true, "files that were lying around do")
    t.check(await bench.git("show", "\(place.branch):late.txt") == "nobody has seen this", "and are not lost")
    t.check((try? await GitWorkshop(tools: bench.tools).bringUpToDate(project, place, reviewed: reviewed))?.needsReview == true, "also when it is asked again after a crash")
    let now = await bench.at(place.branch)
    t.check((try? await shop.bringUpToDate(project, place, reviewed: now))?.needsReview == false, "until that is reviewed")

    // Hidden in a merge
    await bench.colleague("c.txt", "three\n")
    await bench.git("fetch", "-q")
    await bench.git("merge", "-q", "--no-commit", "origin/main", in: tree)
    bench.write("\(tree)/a.txt", "slipped in\n")
    await bench.git("add", "-A", in: tree)
    await bench.git("commit", "-q", "-m", "Merge", in: tree)
    t.check((try? await shop.bringUpToDate(project, place, reviewed: now))?.needsReview == true, "a merge with something else in it does too")
}

private func silentConflictTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    await bench.commit("old.txt", "one\ntwo\nthree\n", "Old")
    await bench.git("push", "-q", bench.server, "main")
    guard let place = await work(bench, "jw-1", ["old.txt": "one\ntwo\nmine\n"]) else { return t.check(false, "a ticket") }
    let head = await bench.at(place.branch)
    // Somebody deletes the file. That conflicts, and no marker says so.
    let other = "\(bench.folder)/other"
    await bench.git("clone", "-q", bench.server, other, in: bench.folder)
    await bench.git("rm", "-q", "old.txt", in: other)
    await bench.git("commit", "-q", "-m", "Delete", in: other)
    await bench.git("push", "-q", "origin", "main", in: other)
    let first = try? await shop.bringUpToDate(project, place)
    t.equal(first?.conflicts, ["old.txt"], "a deleted file conflicts")
    for name in ["asked twice", "asked after a restart"] {
        let again = try? await GitWorkshop(tools: bench.tools).bringUpToDate(project, place)
        t.equal(again?.conflicts, ["old.txt"], "\(name), it still does")
        t.equal(await bench.at(place.branch), head, "\(name), nothing is committed")
    }
    bench.remove("\(place.folder.path)/old.txt")
    let done = try? await shop.commit(place, message: "x")
    t.check(done != nil && done != head, "until the worker has decided")
}

private func foreignCommitTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path
    _ = try? await shop.publish(project, place, title: "x", body: "")
    let reviewed = await bench.at(place.branch)
    await bench.colleague("format.txt", "neat\n", branch: place.branch)
    bench.write("\(tree)/b.txt", "more\n")
    _ = try? await shop.commit(place, message: "More")
    let mine = await bench.at(place.branch), theirs = await bench.onServer("refs/heads/\(place.branch)")
    do { _ = try await shop.publish(project, place, title: "x", body: ""); t.check(false, "refused") } catch { t.check(error is MissingCommits, "a push would lose somebody's commit") }
    let joined = try? await shop.bringUpToDate(project, place, reviewed: reviewed)
    t.check(joined?.conflicts == [] && joined?.needsReview == true, "so it is merged in and reviewed")
    t.equal(await bench.git("log", "-1", "--format=%P", place.branch), "\(mine) \(theirs)", "with both parents")
    t.equal((try? await shop.publish(project, place, title: "x", body: ""))?.head, joined?.head, "and then it can be pushed")
    t.check(bench.read("\(tree)/format.txt") == "neat\n" && bench.read("\(tree)/b.txt") == "more\n", "with both changes")

    // A worker that comes back starts from there
    await bench.colleague("more.txt", "neat\n", branch: place.branch)
    let back = try? await shop.prepare(project, branch: "jw-1", folderName: "jw-1")
    t.check(back?.baseCommit == place.baseCommit && bench.has("\(tree)/more.txt"), "the next agent has it from the start")
    await bench.colleague("again.txt", "neat\n", branch: place.branch)
    bench.write("\(tree)/a.txt", "unsaved\n")
    _ = try? await shop.prepare(project, branch: "jw-1", folderName: "jw-1")
    t.check(!bench.has("\(tree)/again.txt") && bench.read("\(tree)/a.txt") == "unsaved\n", "but unsaved work is not touched")

    // Both changed the same line
    _ = try? await shop.commit(place, message: "Mine")
    await bench.colleague("a.txt", "theirs\n", branch: place.branch)
    let clash = try? await shop.bringUpToDate(project, place, reviewed: reviewed)
    t.equal(clash?.conflicts, ["a.txt"], "a conflict with them goes to the worker")
    t.equal(clash?.place.baseCommit, place.baseCommit, "and the change is still measured against the base")
    bench.write("\(tree)/a.txt", "both\n")
    _ = try? await shop.commit(place, message: "x")
    t.check((try? await shop.bringUpToDate(project, place, reviewed: reviewed))?.needsReview == true, "and is reviewed after that")
    t.check((try? await shop.publish(project, place, title: "x", body: "")) != nil, "then pushed")
}

private func brokenFolderTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    let shop = bench.shop, project = bench.project
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let tree = place.folder.path, admin = "\(bench.clone)/.git/worktrees/jw-1", head = await bench.at(place.branch)

    // No list of the files: everything would count as deleted
    try? FileManager.default.moveItem(atPath: "\(admin)/index", toPath: "\(bench.folder)/index")
    bench.remove("\(tree)/a.txt")
    await t.refuses("is not complete", "a commit without git's list") { _ = try await shop.commit(place, message: "x") }
    await t.refuses("is not complete", "nor does an agent start in there") { _ = try await shop.prepare(project, branch: "jw-1", folderName: "jw-1") }
    t.equal(await bench.at(place.branch), head, "nothing is committed")
    // The way git leaves it when making a worktree is cut off
    bench.write("\(admin)/locked", "initializing")
    let again = try? await shop.prepare(project, branch: "jw-1", folderName: "jw-1")
    t.check(again?.branch == place.branch && bench.read("\(tree)/a.txt") == "one\ntwo\n", "half a folder is made again, with the work on its branch")
    t.check(!bench.has("\(admin)/locked") && bench.has("\(admin)/index"), "and it is whole")
    t.equal(await bench.at(place.branch), head, "the branch is as it was")
}

private func movedTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard var place = await work(bench) else { return t.check(false, "a ticket") }
    bench.write("\(place.folder.path)/unsaved.txt", "x\n")
    let new = "\(bench.folder)/elsewhere/shop"
    bench.make("elsewhere")
    try? FileManager.default.moveItem(atPath: bench.clone, toPath: new)
    place.folder = URL(fileURLWithPath: "\(new)/.jellyworks/worktrees/jw-1", isDirectory: true)
    let size = try? await bench.shop.size(of: place)
    t.equal(size?.files, 2, "the ticket's folder still works")
    var project = bench.project
    project.root = URL(fileURLWithPath: new)
    t.check((try? await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1"))?.folder.path == place.folder.path, "an agent can go on in it")
    let head = try? await bench.shop.commit(place, message: "After the move")
    t.equal(await bench.git("show", "\(head ?? "x"):unsaved.txt", in: new), "x", "and nothing is lost")
    t.check((try? await bench.shop.publish(project, place, title: "x", body: "")) != nil, "it can be published")

    // A link that leads to somebody else's repository is none of ours
    let stranger = "\(bench.folder)/stranger"
    await bench.git("init", "-q", stranger, in: bench.folder)
    bench.write("\(new)/.jellyworks/worktrees/jw-9/.git", "gitdir: \(stranger)/.git/worktrees/jw-9\n")
    await t.refuses("in the way", "a folder of another repository") { _ = try await bench.shop.prepare(project, branch: "jw-9", folderName: "jw-9") }
    t.check(bench.read("\(new)/.jellyworks/worktrees/jw-9/.git")?.contains("stranger") == true, "and is left alone")
}

private func newCopyTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    var project = bench.project
    await bench.commit(".gitignore", "node_modules/\n", "Ignore")
    await bench.git("push", "-q", bench.server, "main")
    project.setupCommand = "mkdir -p node_modules && echo $PWD >> node_modules/log && echo x >> '\(bench.folder)/runs'"
    let place = try? await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1")
    let tree = place?.folder.path ?? "/nowhere"
    t.equal(bench.read("\(tree)/node_modules/log")?.trimmed, tree, "a new copy is set up before anybody works in it")
    _ = try? await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1")
    t.equal(bench.read("runs"), "x\n", "once")

    project.setupCommand = "echo no such package >&2; false"
    do { _ = try await bench.shop.prepare(project, branch: "jw-2", folderName: "jw-2"); t.check(false, "refused") } catch {
        t.check(error.needsUser && error.words.contains("no such package"), "a setup that fails is for the user, with its output")
    }
    project.setupCommand = "echo x >> '\(bench.folder)/second'"
    _ = try? await bench.shop.prepare(project, branch: "jw-2", folderName: "jw-2")
    t.equal(bench.read("second"), "x\n", "and runs again the next time")

    // An agent's own files never get to run this way
    guard let place else { return t.check(false, "a ticket") }
    bench.write("\(tree)/tool.sh", "echo owned")
    _ = try? await bench.shop.commit(place, message: "A tool")
    await bench.git("worktree", "remove", "--force", tree)
    project.setupCommand = "echo x >> '\(bench.folder)/third'"
    _ = try? await bench.shop.prepare(project, branch: "jw-1", folderName: "jw-1")
    t.check(!bench.has("third") && bench.has("\(tree)/tool.sh"), "it does not run in a copy with a change in it")
}

private func breakOffTests(_ t: TestRun) async {
    let bench = await GitBench()
    defer { bench.clean() }
    guard let place = await work(bench) else { return t.check(false, "a ticket") }
    let head = await bench.at(place.branch)
    // A server that never answers
    bench.script("bin/ssh", "touch \(bench.folder)/asked; exec sleep 60")
    for (name, ask) in [
        ("getting a folder", { _ = try await bench.shop.prepare(bench.project, branch: "jw-2", folderName: "jw-2") }),
        ("bringing up to date", { _ = try await bench.shop.bringUpToDate(bench.project, place) }),
    ] as [(String, () async throws -> Void)] {
        bench.remove("asked")
        let task = Task { try await ask() }
        t.check(await waits { bench.has("asked") }, "\(name) asks the server")
        let start = ProcessInfo.processInfo.systemUptime
        task.cancel()
        let result = await task.result
        t.check(ProcessInfo.processInfo.systemUptime - start < 3, "\(name) can be broken off")
        if case .success = result { t.check(false, "\(name) says so") }
    }
    t.check(await bench.at(place.branch) == head && !bench.has("\(bench.clone)/.jellyworks/worktrees/jw-2"), "and nothing has happened")
}
