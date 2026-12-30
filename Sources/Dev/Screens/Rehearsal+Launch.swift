import AppKit

extension Rehearsal {
    /// The options of a debug build. It has no others, and never goes on to the real app.
    static func perform(_ arguments: Arguments) {
        if let file = arguments["snapshot"] {
            Snapshot.take(to: URL(fileURLWithPath: file), arguments)
        } else if let file = arguments["trace"] {
            Trace.run(to: URL(fileURLWithPath: file), arguments)
        } else if let file = arguments["cast"] {
            try? JellySheet.png().write(to: URL(fileURLWithPath: file))
        } else {
            Snapshot.fail("This is a debug build. It only draws: --snapshot <png> --view board, --trace <txt> or --cast <png>. The app comes from scripts/build-app.sh.")
        }
    }

    /// Never the real data: without a folder of its own it gets a new empty one.
    static func folder(_ arguments: Arguments) -> URL {
        arguments["data"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appending(path: "jellyworks-\(UUID().uuidString)", directoryHint: .isDirectory)
    }

    /// The app as it is, with agents that only play and a sample board. `isEmpty` starts with a new board instead.
    static func lobby(dataFolder: URL, pace: Double, mergesByItself: Bool = false, isEmpty: Bool = false) -> Lobby {
        let lookups = Lobby.Lookups(gitHubProblem: { _ in nil }, branches: { _ in ["main", "develop", "release/2.4"] })
        return Lobby(dataFolder: dataFolder, lookups: lookups) { project, folder in
            guard isEmpty else { return factory(dataFolder: folder, pace: pace, mergesByItself: mergesByItself) }
            let workshop = ScriptedWorkshop()
            let runner = ScriptedRunner(workshop: workshop, scheduler: Scheduler(clock: SystemClock()), random: { .random(in: 0..<1) }, pace: pace)
            return Factory(project: project, dataFolder: folder, workshop: workshop, runner: runner)
        } endAgents: {}
    }

    /// Opens the sample project, whose folder is next to its board.
    static func open(_ lobby: Lobby) -> Session {
        let folder = lobby.store.boardFolder(of: project(root: lobby.store.dataFolder)).appending(path: "sample", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        lobby.add(project(root: folder))
        guard let session = lobby.session else { Snapshot.fail("The sample project did not open") }
        return session
    }
}
