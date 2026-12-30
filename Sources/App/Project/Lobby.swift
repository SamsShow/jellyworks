import AppKit
import Observation
import SwiftUI

/// One open project: its board and what its window shows.
final class Session {
    let factory: Factory
    let ui = UIState()
    let drag: CardDrag

    init(factory: Factory) {
        self.factory = factory
        drag = CardDrag(factory: factory, ui: ui)
    }
}

extension View {
    func session(_ session: Session) -> some View {
        environment(session.factory).environment(session.ui).environment(session.drag)
    }
}

/// Which project is open, and everything about getting to another one. The window shows the welcome screen
/// while there is no session.
@Observable final class Lobby {
    /// What a folder turned out to be, when it needs a word from the user first.
    enum Found: Equatable {
        /// Not opened before. The user sees what is in it and says yes.
        case repository(Project)
        /// A folder with several repositories in it.
        case several(URL, [URL])
        case plain(PlainFolder)
        case problem(URL, String)
    }

    enum Question: Equatable {
        /// Agents are at work here. nil goes to the welcome screen.
        case leave(to: Project?)
        case forget(Project)
        case missing(Project)
    }

    enum SettingsPage: Hashable { case project, everybody }

    let store: ProjectStore
    let clis = CLIs()
    private(set) var choices: SavedChoices
    private(set) var session: Session?
    /// The project that is being closed. A push that has begun runs to its end first.
    private(set) var closing: String?
    /// The folder that is being looked at right now. The window stays usable meanwhile.
    private(set) var looking: URL?
    var found: Found?
    var question: Question?
    var settingsPage = SettingsPage.project

    /// Nobody can see the window, so GitHub is asked less often.
    @ObservationIgnored var isVisible = true { didSet { session?.factory.isWatched = isVisible } }

    /// What the screens ask about a project beyond its board. Pictures and tests must not ask the real GitHub.
    struct Lookups {
        /// Words for the user if pull requests could not be opened, or nil.
        var gitHubProblem: (Project) async -> String? = { await FolderInspector.gitHubProblem(for: $0) }
        var branches: (Project) async -> [String] = { (try? await FolderInspector.baseBranches(of: $0)) ?? [] }
    }

    @ObservationIgnored let lookups: Lookups
    @ObservationIgnored private let makeFactory: (Project, URL) -> Factory
    @ObservationIgnored private let endAgents: () async -> Void
    @ObservationIgnored private var search: Task<Void, Never>?
    @ObservationIgnored private var change: Task<Void, Never>?

    /// `makeFactory` gets the project and the folder for its board. `endAgents` waits until no agent's process is left.
    init(dataFolder: URL, lookups: Lookups = Lookups(), makeFactory: @escaping (Project, URL) -> Factory, endAgents: @escaping () async -> Void) {
        self.lookups = lookups
        store = ProjectStore(dataFolder: dataFolder)
        choices = SavedChoices.load(from: dataFolder)
        self.makeFactory = makeFactory
        self.endAgents = endAgents
    }

    /// Real git, GitHub and Claude. One of each for the whole app, because they remember what is going on.
    static func real(dataFolder: URL) -> Lobby {
        let workshop = GitWorkshop(), runner = ClaudeRunner()
        let lobby = Lobby(dataFolder: dataFolder) {
            Factory(project: $0, dataFolder: $1, workshop: workshop, runner: runner)
        } endAgents: {
            await runner.endAll()
        }
        if let last = lobby.store.lastOpened, !lobby.store.isMissing(last) { lobby.begin(last) }
        return lobby
    }

    /// Something of the lobby is in front, so the board should not answer to the keyboard.
    var isCovered: Bool { found != nil || question != nil }

    // MARK: - Looking at a folder

    func chooseFolder() {
        found = nil
        pick { self.look(at: $0) }
    }

    /// Not modal, so agents and their timers go on while it is open.
    private func pick(_ use: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Choose the folder of a project"
        panel.prompt = "Choose"
        panel.begin { answer in
            if answer == .OK, let folder = panel.url { use(folder) }
        }
    }

    /// Reads the folder in the background and changes nothing in it. With `movingTo` it is where a known project is now.
    func look(at folder: URL, movingTo known: Project? = nil) {
        search?.cancel()
        looking = folder
        search = Task {
            let finding = await FolderInspector.inspect(folder)
            guard !Task.isCancelled else { return }
            looking = nil
            settle(finding, in: folder, movingTo: known)
        }
    }

    func stopLooking() {
        search?.cancel()
        looking = nil
    }

    private func settle(_ finding: FolderFinding, in folder: URL, movingTo known: Project?) {
        switch finding {
        case .repository(let project):
            if let known {
                guard known.gitHub == nil || project.gitHub == nil || known.gitHub == project.gitHub else {
                    found = .problem(folder, "This is another project, \(project.gitHub ?? project.name). \(known.name) is \(known.gitHub ?? "a different one").")
                    return
                }
                store.relocate(known.id, to: project.root)
            }
            if known != nil || isKnown(project) { add(project) } else { found = .repository(project) }
        case .repositories(let folders): found = .several(folder, folders)
        case .plain(let plain): found = .plain(plain)
        case .problem(let words): found = .problem(folder, words)
        }
    }

    private func isKnown(_ project: Project) -> Bool {
        store.projects.contains { $0.id == project.id || $0.root.standardizedFileURL.path == project.root.standardizedFileURL.path }
    }

    /// The user forgot it once, but its board is still there.
    func hasOldBoard(_ project: Project) -> Bool { FileManager.default.fileExists(atPath: store.boardFolder(of: project).path) }

    /// Puts it on the list, or brings what is known about its remote up to date, and goes there.
    func add(_ project: Project) {
        let added = store.add(project)
        found = nil
        if let factory = session?.factory, factory.project.id == added.id { factory.updateProject(added) } else { open(added) }
    }

    // MARK: - Going there

    func open(_ project: Project) {
        guard project.id != session?.factory.project.id else { return }
        guard !store.isMissing(project) else { return question = .missing(project) }
        leave(to: project)
    }

    /// Asks first if that would interrupt somebody.
    private func leave(to project: Project?) {
        if let factory = session?.factory, factory.agentsAtWork > 0 { question = .leave(to: project) } else { go(to: project) }
    }

    /// Ends whoever is at work, waits for them, and opens the other board. nil goes to the welcome screen.
    func go(to project: Project?) {
        guard closing == nil else { return }
        found = nil
        guard let old = takeSession() else { return project.map(begin) ?? () }
        change = Task {
            await old.factory.close()
            await endAgents()
            closing = nil
            if let project { begin(project) }
        }
    }

    /// For quitting. Everything is saved and nobody is left when this returns.
    func closeForGood() async {
        await change?.value
        guard let old = takeSession() else { return }
        await old.factory.close()
        await endAgents()
    }

    private func takeSession() -> Session? {
        guard let old = session else { return nil }
        NotificationCenter.default.post(name: .saveDrafts, object: nil)
        closing = old.factory.project.name
        session = nil
        return old
    }

    private func begin(_ project: Project) {
        Whereabouts.shared.startOver()
        store.open(project.id)
        let factory = makeFactory(project, store.boardFolder(of: project))
        if let brain = choices.brain { factory.updateSettings { $0.brain = brain } }
        factory.isWatched = isVisible
        session = Session(factory: factory)
    }

    func askToForget(_ project: Project) { question = .forget(project) }

    /// Takes it off the list. The folder and the board stay where they are.
    func forget(_ project: Project) {
        store.forget(project.id)
        if session?.factory.project.id == project.id { go(to: nil) }
    }

    func find(_ project: Project) {
        pick { self.look(at: $0, movingTo: project) }
    }

    // MARK: - Settings

    /// New settings for the open project, for the board and for the list.
    func update(_ project: Project) {
        store.update(project)
        session?.factory.updateProject(project)
    }

    /// The same for every project, so the open board and the next one both follow it.
    func brain<Value>(_ path: WritableKeyPath<Brain, Value>) -> Binding<Value> {
        Binding { self.brain[keyPath: path] } set: { value in
            var brain = self.brain
            brain[keyPath: path] = value
            self.session?.factory.updateSettings { $0.brain = brain }
            // As the engine took it, because it has limits of its own
            self.choices.brain = self.session?.factory.settings.brain ?? brain
            self.choices.save(to: self.store.dataFolder)
        }
    }

    var brain: Brain { session?.factory.settings.brain ?? choices.brain ?? Brain() }

    func method(for project: Project) -> MergeMethod { choices.methods[project.id] ?? .squash }

    func remember(_ method: MergeMethod, for project: Project) {
        guard self.method(for: project) != method else { return }
        choices.methods[project.id] = method
        choices.save(to: store.dataFolder)
    }
}
