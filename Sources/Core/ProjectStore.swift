import Foundation
import Observation

/// The projects this app knows, newest first. A project whose folder is missing stays in the list, because it may be
/// on a disk that is not plugged in. Nothing here ever touches the user's folders.
///
/// The list is in `projects.json` in the app's data folder. Each project's board is in `projects/<id>/` next to it.
@Observable final class ProjectStore {
    private(set) var projects: [Project] = []
    /// What to show at the next start.
    private(set) var lastOpenedID: String?
    /// What went wrong with reading or writing the list, in words for the user.
    private(set) var problem: String?

    @ObservationIgnored let dataFolder: URL
    private var file: URL { dataFolder.appending(path: "projects.json") }

    private struct Saved: Codable {
        var projects: [Project]
        var lastOpenedID: String?
    }

    init(dataFolder: URL) {
        self.dataFolder = dataFolder
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        do {
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: file))
            (projects, lastOpenedID) = (saved.projects, saved.lastOpenedID)
        } catch {
            // Kept, because the next change writes a new one
            let name = "projects damaged \(UUID().uuidString.prefix(8)).json"
            try? FileManager.default.moveItem(at: file, to: dataFolder.appending(path: name))
            problem = "The list of projects could not be read. It was kept as \(name). Your boards are still there: open the folders again."
        }
    }

    /// nil when there is none, or when it was forgotten.
    var lastOpened: Project? { projects.first { $0.id == lastOpenedID } }

    func project(_ id: String) -> Project? { projects.first { $0.id == id } }

    /// Adds a folder the user picked, or finds the project it already is. It comes first in the list. A known project
    /// keeps its board, its name, its commands and its base branch. The remote is taken from the folder as it is now.
    @discardableResult
    func add(_ project: Project) -> Project {
        var added = project
        if let known = projects.first(where: { $0.id == project.id }) ?? projects.first(where: { Self.path($0.root) == Self.path(project.root) }) {
            (added.id, added.name, added.baseBranch) = (known.id, known.name, known.baseBranch)
            (added.checkCommand, added.setupCommand) = (known.checkCommand, known.setupCommand)
            (added.allowsLocalServers, added.approvesCommands) = (known.allowsLocalServers, known.approvesCommands)
            // Another repository in the same place: a yes to the old one's code is no yes to this one's
            if let old = known.gitHub, let new = project.gitHub, old.lowercased() != new.lowercased() {
                (added.approvesCommands, added.setupCommand, added.checkCommand) = (nil, project.setupCommand, project.checkCommand)
            }
        }
        projects.removeAll { $0.id == added.id }
        projects.insert(added, at: 0)
        save()
        return added
    }

    /// Notes that the user is in this project now.
    func open(_ id: String) {
        guard let project = project(id) else { return }
        projects.removeAll { $0.id == id }
        projects.insert(project, at: 0)
        lastOpenedID = id
        save()
    }

    /// New settings for a known project. The engine that has it open needs them too, see `Factory.updateProject`.
    func update(_ project: Project) {
        guard let index = projects.firstIndex(where: { $0.id == project.id }), projects[index] != project else { return }
        projects[index] = project
        save()
    }

    /// The user moved the folder. The project keeps its board.
    func relocate(_ id: String, to root: URL) {
        guard var project = project(id) else { return }
        project.root = root
        update(project)
    }

    /// Takes the project off the list. The folder, its worktrees and its board all stay, so adding it again brings the board back.
    func forget(_ id: String) {
        projects.removeAll { $0.id == id }
        if lastOpenedID == id { lastOpenedID = nil }
        save()
    }

    /// The folder is not there right now.
    func isMissing(_ project: Project) -> Bool {
        var isFolder: ObjCBool = false
        return !(FileManager.default.fileExists(atPath: project.root.path, isDirectory: &isFolder) && isFolder.boolValue)
    }

    /// Where the project's board is kept.
    func boardFolder(of project: Project) -> URL {
        let name = String(project.id.map { $0.isASCII && ($0.isLetter || $0.isNumber) || "-_".contains($0) ? $0 : "-" })
        return dataFolder.appending(path: "projects", directoryHint: .isDirectory).appending(path: name, directoryHint: .isDirectory)
    }

    private static func path(_ url: URL) -> String { url.resolvingSymlinksInPath().standardizedFileURL.path }

    private func save() {
        do {
            try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
            let json = JSONEncoder()
            json.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            try json.encode(Saved(projects: projects, lastOpenedID: lastOpenedID)).write(to: file, options: .atomic)
            problem = nil
        } catch {
            problem = "The list of projects is not being saved: \(error.localizedDescription)"
        }
    }
}
