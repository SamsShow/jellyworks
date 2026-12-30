import Foundation

func projectTests(_ t: TestRun) {
    let data = temporaryFolder(), files = FileManager.default
    func folder(_ name: String) -> URL {
        let url = data.appending(path: "work/\(name)", directoryHint: .isDirectory)
        try? files.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    func project(_ name: String, id: String? = nil) -> Project {
        Project(id: id ?? "id-\(name)", name: name, root: folder(name), baseBranch: "main", remote: "origin", gitHub: "sample/\(name)")
    }
    let store = ProjectStore(dataFolder: data)
    t.check(store.projects.isEmpty && store.lastOpened == nil && store.problem == nil, "the first start knows nothing")
    store.add(project("one"))
    store.add(project("two"))
    t.equal(store.projects.map(\.name), ["two", "one"], "newest first")
    store.open("id-one")
    t.equal(store.projects.map(\.name), ["one", "two"], "opening counts")
    var changed = store.project("id-two")!
    (changed.checkCommand, changed.baseBranch, changed.name) = ("pnpm test", "develop", "Second")
    store.update(changed)
    t.equal(store.projects.map(\.name), ["one", "Second"], "new settings do not change the order")
    var again = project("two")
    again.gitHub = nil
    let added = store.add(again)
    t.check(added.checkCommand == "pnpm test" && added.baseBranch == "develop" && added.name == "Second" && added.gitHub == nil && store.projects.count == 2,
            "adding a known folder keeps the choices and takes the remote as it is now")
    t.equal(store.add(project("two", id: "other-id")).id, "id-two", "the same folder is the same project, whatever its id")

    let next = ProjectStore(dataFolder: data)
    t.check(next.projects == store.projects && next.lastOpened?.name == "one", "everything is there the next time")
    try? files.moveItem(at: folder("one"), to: data.appending(path: "work/moved"))
    let missing = ProjectStore(dataFolder: data)
    t.check(missing.lastOpened != nil && missing.isMissing(missing.lastOpened!) && !missing.isMissing(missing.project("id-two")!), "a missing folder stays on the list and can be told apart")
    missing.relocate("id-one", to: data.appending(path: "work/moved"))
    t.check(!missing.isMissing(missing.project("id-one")!), "and can be found again")
    let board = missing.boardFolder(of: missing.project("id-one")!)
    try? files.createDirectory(at: board, withIntermediateDirectories: true)
    missing.forget("id-one")
    t.check(missing.projects.map(\.id) == ["id-two"] && missing.lastOpened == nil, "a forgotten project is off the list")
    t.check(files.fileExists(atPath: data.appending(path: "work/moved").path) && files.fileExists(atPath: board.path), "its folder and its board are not touched")
    t.equal(ProjectStore(dataFolder: data).projects.map(\.id), ["id-two"], "for good")
    t.check(board.path.hasSuffix("projects/id-one"), "every board has a folder of its own")
    let odd = missing.boardFolder(of: Project(id: "../../etc", name: "Odd", root: data, baseBranch: "main"))
    t.check(odd.standardizedFileURL.path.hasPrefix(data.standardizedFileURL.path + "/projects/"), "that never is outside the data folder")

    try? Data("{ nonsense".utf8).write(to: data.appending(path: "projects.json"))
    let damaged = ProjectStore(dataFolder: data)
    t.check(damaged.projects.isEmpty && damaged.problem != nil, "a list that cannot be read is reported")
    damaged.add(project("three"))
    let kept = (try? files.contentsOfDirectory(atPath: data.path))?.first { $0.hasPrefix("projects damaged") }
    t.equal(kept.flatMap { try? String(contentsOf: data.appending(path: $0), encoding: .utf8) }, "{ nonsense", "and kept")
    t.equal(ProjectStore(dataFolder: data).projects.map(\.name), ["three"], "and a new one works")
}
