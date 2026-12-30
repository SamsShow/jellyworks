import AppKit
import SwiftUI

/// Draws one view of the app into a PNG from a window that never comes on screen.
///
///     <out> --snapshot out.png --view board --size 1440x900 --data folder --after 3
///
/// `--view` is one of the names in `scene(_:)`. Sheets and settings are drawn at their own size.
enum Snapshot {
    /// What is drawn, and what happens once it has been on screen for a moment.
    private struct Scene {
        var view: AnyView
        var isWindow = true
        var prepare: () -> Void = {}
    }

    private static var lobby: Lobby!
    private static var factory: Factory { lobby.session!.factory }
    private static var ui: UIState { lobby.session!.ui }

    static func take(to file: URL, _ arguments: Arguments) {
        let name = arguments["view"] ?? "board"
        start()
        // Slow enough that nobody walks out of the picture, except where the picture is about the bustle
        let pace = arguments["pace"].flatMap(Double.init) ?? (["board", "activity", "panel"].contains(name) ? 1 : 0.002)
        lobby = Rehearsal.lobby(dataFolder: Rehearsal.folder(arguments), pace: pace, isEmpty: name == "empty")
        guard let scene = scene(name) else { fail("Unknown view: \(name)") }
        let (window, host) = window(showing: scene.view, lobby, size: scene.isWindow ? size(arguments["size"]) : nil)

        wait(for: arguments["after"].flatMap(Double.init) ?? 2)
        scene.prepare()
        wait(for: 1.2)
        if !scene.isWindow { window.setContentSize(host.fittingSize) }
        wait(for: 0.9)
        guard let image = picture(of: window), (try? image.write(to: file)) != nil else { fail("Could not write \(file.path)") }
    }

    // MARK: - Scenes

    private static func scene(_ name: String) -> Scene? { lobbyScene(name) ?? boardScene(name) }

    /// Before a project is open.
    private static func lobbyScene(_ name: String) -> Scene? {
        switch name {
        case "welcome":
            return Scene(view: AnyView(MainView()))
        case "recent":
            for name in ["storefront", "notes", "api", "handbook"] { lobby.store.add(sample(name)) }
            return Scene(view: AnyView(MainView()))
        case "found-repository":
            return sheet(.repository(sample("storefront", gitHub: "acme/storefront", check: "pnpm test")))
        case "found-local":
            return sheet(.repository(sample("notes")))
        case "found-several":
            let names = ["api", "dashboard", "design-tokens", "infra", "landing", "mobile", "payments", "playground", "storefront", "worker"]
            return sheet(.several(projects, names.map { projects.appending(path: $0) }))
        case "found-plain":
            return sheet(.plain(PlainFolder(folder: projects.appending(path: "prototype"), files: 3134, secrets: [".env", "deploy/service-account.json"],
                                            heavy: [HeavyFolder(path: "node_modules", files: 3002)])))
        case "found-problem":
            return sheet(.problem(projects.appending(path: "old-site"), "old-site has no commits yet. Make a first commit, then open it again."))
        default:
            return nil
        }
    }

    private static func boardScene(_ name: String) -> Scene? {
        let session = Rehearsal.open(lobby)
        let board = AnyView(MainView())
        func panel(_ prepare: @escaping () -> Ticket?) -> Scene { Scene(view: board) { ui.openTicketID = prepare()?.id } }
        func alone(_ view: some View) -> Scene { Scene(view: AnyView(view.session(session)), isWindow: false) }
        switch name {
        case "board", "empty": return Scene(view: board)
        case "activity": return Scene(view: board) { ui.page = .activity }
        case "panel": return panel { factory.lane(.working).max { ($0.context?.used ?? 0) < ($1.context?.used ?? 0) } }
        case "question": return Scene(view: board) { _ = ask(choice) }
        case "question-panel": return panel { ask(choice) }
        case "permission": return Scene(view: board) { _ = ask(permission) }
        case "permission-long": return Scene(view: board) { _ = ask(long) }
        case "permission-panel": return panel { ask(permission) }
        case "needs": return Scene(view: board, prepare: stopShort)
        case "needs-panel":
            return panel {
                stopShort()
                return factory.lane(.review).first { ![nil, .merge].contains(factory.need(of: $0)) }
            }
        case "checks-panel":
            return panel {
                stopShort()
                return factory.lane(.working).first { factory.need(of: $0) != nil }
            }
        case "ready-panel": return panel { ready }
        case "base-panel", "files-panel":
            return panel {
                guard let ticket = factory.lane(.review).first(where: { factory.need(of: $0) == nil }) else { return nil }
                factory.act {
                    factory.note(ticket) { $0.asksAboutBase = name == "base-panel" ? true : nil }
                    factory.waitForUser(ticket, .startsOnServer([".github/workflows/ci.yml", ".github/workflows/release.yml"]),
                                        name == "base-panel" ? "main is not protected on GitHub" : "Changes what GitHub runs by itself")
                }
                return ticket
            }
        case "limit": return Scene(view: board, prepare: limit)
        case "limit-panel":
            return panel {
                limit()
                return factory.lane(.working).first { $0.stage == .queued }
            }
        case "merge": return ready.map { alone(MergeDialog(ticket: $0)) }
        case "merge-warning":
            // The dialog asks GitHub when it opens
            if let branch = ready?.place?.branch {
                (factory.workshop as? ScriptedWorkshop)?.onGitHub(branch) { ($0.checks, $0.decision) = (.failed, "CHANGES_REQUESTED") }
            }
            return ready.map { alone(MergeDialog(ticket: $0)) }
        case "merge-early": return factory.lane(.review).first { factory.need(of: $0) == nil }.map { alone(MergeDialog(ticket: $0)) }
        case "new-ticket": return alone(NewTicketSheet())
        case "agent": return alone(AgentSheet(agent: factory.agents.first { $0.role == .worker }))
        case "settings": return alone(SettingsView())
        case "settings-safety":
            factory.updateSettings { $0.knownOpenBase = factory.project.baseBranch }
            factory.agents.first.map { factory.edit($0) { $0.brain = BrainOverride(model: .opus) } }
            return alone(SettingsView())
        case "settings-shared":
            lobby.settingsPage = .everybody
            return alone(SettingsView())
        default: return nil
        }
    }

    private static func sheet(_ found: Lobby.Found) -> Scene {
        lobby.found = found
        return Scene(view: AnyView(FoundSheet()), isWindow: false)
    }

    private static let projects = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appending(path: "Projects")

    private static func sample(_ name: String, gitHub: String? = nil, check: String? = nil) -> Project {
        Project(id: "sample-\(name)", name: name, root: projects.appending(path: name), baseBranch: "main",
                remote: gitHub == nil ? nil : "origin", gitHub: gitHub, checkCommand: check)
    }

    // MARK: - Situations

    private static let choice = Question(
        text: "The same bug is in a second place. Fix both here?", options: ["Fix both", "Only this one", "File a ticket for the other"])
    private static let permission = Question(
        text: "The agent wants to run a command.", options: [], permission: .init(subject: "docker compose up -d postgres && pnpm db:migrate"))
    /// Too long to read on a card, so it cannot be allowed there.
    private static let long = Question(
        text: "The agent wants to connect to a site. Whatever it can read, it could send there.", options: [],
        permission: .init(subject: (1...14).map { "packages/service-\($0)/openapi.yaml" }.joined(separator: " ")))

    private static var ready: Ticket? { factory.lane(.review).first { factory.need(of: $0) == .merge } }

    /// As if the agent on the second card had asked this just now.
    private static func ask(_ question: Question) -> Ticket? {
        guard let ticket = factory.lane(.working).dropFirst().first(where: { $0.stage?.isRunning == true }),
              let agent = factory.performer(of: ticket) else { return nil }
        factory.act {
            factory.change(ticket) { ($0.stage, $0.question) = (.waiting, question) }
            agent.status = .waiting
            agent.activity = "Has a question"
        }
        return ticket
    }

    /// One ticket for each way of getting stuck.
    private static func stopShort() {
        let review = factory.lane(.review).filter { factory.need(of: $0) == nil }, working = factory.lane(.working)
        guard let reviewed = review.first, let failing = working.first, let idle = working.last else { return }
        factory.act {
            factory.waitForUser(reviewed, .rounds("The error case is still not covered by a test, and the new name is hard to follow."),
                                "Reviewed 3 times and still not right")
            factory.note(failing) { $0.head = "sample" }
            factory.waitForUser(failing, .checkFails(output), "pnpm test keeps failing")
            factory.waitForUser(idle, .noChange("The bug is not there any more. It was fixed together with the new upload form, so there is nothing to change."),
                                "Finished without changes")
        }
    }

    private static let output = """
        > storefront@2.4.0 test
        > vitest run

         FAIL  chat/paste.test.ts > keeps line breaks
        AssertionError: expected 'one two' to be 'one\\ntwo'
          at chat/paste.test.ts:42:18

         Test Files  1 failed | 38 passed (39)
              Tests  1 failed | 214 passed (215)
        """

    private static func limit() {
        guard let ticket = factory.lane(.working).first else { return }
        factory.act {
            factory.beginLimit(until: Date() + 2 * 3600)
            factory.clear(ticket)
            factory.queue(ticket, by: .system)
        }
    }

    // MARK: - The window

    static func start() {
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApp.appearance = NSAppearance(named: .darkAqua)
    }

    /// Without a size the window is as large as what it shows.
    static func window(showing content: AnyView, _ lobby: Lobby, size: CGSize?) -> (NSWindow, NSView) {
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = NSColor(Theme.floor)
        let host = NSHostingView(rootView: AnyView(content.environment(\.isInWindow, true).environment(lobby)))
        if size != nil { host.sizingOptions = [] }
        window.contentView = host
        window.setContentSize(size ?? host.fittingSize)
        return (window, host)
    }

    static func size(_ text: String?) -> CGSize {
        let sides = (text ?? "1440x900").split(separator: "x").compactMap { Double($0) }
        guard sides.count == 2 else { fail("A size looks like 1440x900") }
        return CGSize(width: sides[0], height: sides[1])
    }

    static func wait(for seconds: Double) {
        RunLoop.main.run(until: Date(timeIntervalSinceNow: seconds))
    }

    static func picture(of window: NSWindow) -> Data? {
        guard let frame = window.contentView?.superview, let layer = frame.layer else { return nil }
        frame.layoutSubtreeIfNeeded()
        let scale: CGFloat = 2
        guard let context = CGContext(
            data: nil, width: Int(frame.bounds.width * scale), height: Int(frame.bounds.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.scaleBy(x: scale, y: scale)
        layer.render(in: context)
        return context.makeImage().flatMap { NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:]) }
    }

    static func fail(_ reason: String) -> Never {
        FileHandle.standardError.write(Data((reason + "\n").utf8))
        exit(1)
    }
}
