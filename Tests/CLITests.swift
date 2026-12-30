import Foundation

/// Finding the CLIs on this Mac, with scripts that only pretend to be one. The real ones are not started.
func cliTests(_ t: TestRun) {
    let folder = temporaryFolder()
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    func script(_ name: String, _ body: String) -> String {
        let path = folder.appending(path: name).path
        FileManager.default.createFile(atPath: path, contents: Data("#!/bin/sh\n\(body)\n".utf8), attributes: [.posixPermissions: 0o755])
        return path
    }
    t.equal(CLIFinder.version(of: script("quick", "[ \"$*\" = --version ] && echo \"tool 2.1.7-beta (Code)\"")), "2.1.7-beta", "reads a version, and asks for nothing else")
    t.equal(CLIFinder.version(of: script("silent", "exit 1")), nil, "copes without one")
    let start = ProcessInfo.processInfo.systemUptime
    t.equal(CLIFinder.version(of: script("slow", "exec sleep 5"), timeout: 0.3), nil, "gives up on a slow one")
    t.check(ProcessInfo.processInfo.systemUptime - start < 2, "in time")

    func install(_ place: String, _ body: String) -> String {
        try? FileManager.default.createDirectory(at: folder.appending(path: place), withIntermediateDirectories: true)
        _ = script("\(place)/tool", body)
        return folder.appending(path: place).path
    }
    let old = install("old", "echo 2.1.179"), new = install("new", "echo 2.1.332"), mute = install("mute", "exit 1")
    let link = install("link", ""), linked = link + "/tool"
    try? FileManager.default.removeItem(atPath: linked)
    try? FileManager.default.createSymbolicLink(atPath: linked, withDestinationPath: new + "/tool")
    t.equal(CLIFinder.newest("tool", in: [old, new]), InstalledCLI(path: new + "/tool", version: "2.1.332"), "the newest copy wins, not the first")
    t.equal(CLIFinder.newest("tool", in: [new, old, link])?.path, new + "/tool", "in any order")
    t.equal(CLIFinder.newest("tool", in: [mute, old])?.version, "2.1.179", "a copy that does not answer comes last")
    t.equal(CLIFinder.newest("tool", in: [mute])?.path, mute + "/tool", "but it still counts as installed")
    t.equal(CLIFinder.newest("tool", in: [folder.path]), nil, "nothing there is nothing found")
}
