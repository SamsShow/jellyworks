import Foundation

/// Counts checks and prints the ones that fail.
final class TestRun {
    private(set) var passed = 0
    private(set) var failures: [String] = []
    private var group = ""

    func check(_ condition: Bool, _ name: String) {
        if condition {
            passed += 1
        } else {
            failures.append("\(group): \(name)")
            print("  FAILED  \(name)")
        }
    }

    func equal<T: Equatable>(_ found: T, _ expected: T, _ name: String) {
        check(found == expected, found == expected ? name : "\(name), expected \(expected) but found \(found)")
    }

    /// Runs one named group of checks and prints how long it took.
    func run(_ name: String, _ work: (TestRun) async -> Void) async {
        // For working on one group: scripts/check.sh test merge
        if let only = CommandLine.arguments.dropFirst().first, !name.contains(only) { return }
        group = name
        let before = (passed, failures.count)
        let start = ProcessInfo.processInfo.systemUptime
        await work(self)
        let milliseconds = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
        print("\(failures.count == before.1 ? "ok    " : "FAILED") \(name), \(passed - before.0) checks, \(milliseconds) ms")
    }
}

@main struct Tests {
    static func main() async {
        setvbuf(stdout, nil, _IOLBF, 0)
        let t = TestRun()
        try? FileManager.default.createDirectory(at: testFolder, withIntermediateDirectories: true)
        await t.run("timing", timingTests)
        await t.run("life of a ticket", lifeTests)
        await t.run("queueing and limits", queueTests)
        await t.run("stopping and deleting", stopTests)
        await t.run("dragging", dragTests)
        await t.run("agents", agentTests)
        await t.run("order in a lane", orderTests)
        await t.run("claude controls", brainTests)
        await t.run("observation", observationTests)
        await t.run("questions and notes", questionTests)
        await t.run("commit, check and review", stepTests)
        await t.run("your own review", approveTests)
        await t.run("bringing up to date", updateTests)
        await t.run("failures", failureTests)
        await t.run("plan limit", limitTests)
        await t.run("pause", pauseTests)
        await t.run("late answers", lateTests)
        await t.run("restarts", restartTests)
        await t.run("quitting", closeTests)
        await t.run("the merge rule", mergeRuleTests)
        await t.run("merging", mergeTests)
        await t.run("GitHub", gitHubTests)
        await t.run("without GitHub", localTests)
        await t.run("sources", sourceTests)
        await t.run("projects", projectTests)
        await fixTests(t)
        await t.run("storage", storageTests)
        await t.run("new board", seedTests)
        await t.run("scripted runs", scriptedTests)
        await t.run("random simulation", simulationTests)
        await t.run("stage", stageTests)
        await t.run("finding CLIs", cliTests)
        await t.run("claude: memory", claudeMemoryTests)
        await t.run("claude: fence and command line", claudeFenceTests)
        await t.run("claude: permissions", claudePolicyTests)
        await t.run("claude: stream", claudeStreamTests)
        await t.run("claude: prompts", claudePromptTests)
        await t.run("claude: processes", claudeProcessTests)
        await t.run("claude: runs", claudeRunTests)
        await gitTests(t)
        await gitSafetyTests(t)
        await secondFixTests(t)
        print("\(t.passed) checks passed, \(t.failures.count) failed")
        for failure in t.failures { print("  \(failure)") }
        try? FileManager.default.removeItem(at: testFolder)
        exit(t.failures.isEmpty ? 0 : 1)
    }
}
