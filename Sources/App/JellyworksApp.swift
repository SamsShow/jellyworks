import SwiftUI

@main enum Launch {
    static func main() {
        let arguments = Arguments(CommandLine.arguments)
        if let file = arguments["icon"] { return AppIcon.write(to: URL(fileURLWithPath: file)) }
        #if DEV
        // A debug build never opens a real board
        Rehearsal.perform(arguments)
        #else
        guard DataLock.take(dataFolder) else { return sayIsOpen() }
        JellyworksApp.main()
        #endif
    }

    private static func sayIsOpen() {
        NSApplication.shared.setActivationPolicy(.regular)
        let alert = NSAlert()
        alert.messageText = "Jellyworks is already open"
        alert.informativeText = "Two copies would send two agents to the same ticket."
        NSApp.activate()
        alert.runModal()
        let others = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
        others.first { $0 != .current }?.activate()
    }

    static var dataFolder: URL {
        if let folder = Arguments(CommandLine.arguments)["data"] { return URL(fileURLWithPath: folder, isDirectory: true) }
        return URL.applicationSupportDirectory.appending(path: "Jellyworks", directoryHint: .isDirectory)
    }
}

/// "--name value" pairs.
struct Arguments {
    private var values: [String: String] = [:]

    init(_ words: [String]) {
        for (word, next) in zip(words, words.dropFirst()) where word.hasPrefix("--") { values[String(word.dropFirst(2))] = next }
    }

    subscript(_ name: String) -> String? { values[name] }
}

struct JellyworksApp: App {
    static let lobby = Lobby.real(dataFolder: Launch.dataFolder)
    @NSApplicationDelegateAdaptor(Delegate.self) private var delegate

    var body: some Scene {
        Window("Jellyworks", id: "main") {
            MainView()
                // The hidden title bar adds its own height to this, which makes 620
                .frame(minWidth: 960, minHeight: 588)
                .background(WindowWatch(lobby: Self.lobby))
                .environment(Self.lobby)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1440, height: 900)
        .commands { MenuBar(lobby: Self.lobby) }

        Settings { SettingsView().environment(Self.lobby) }
    }

    final class Delegate: NSObject, NSApplicationDelegate {
        /// Set by the window. Closing it means quitting, and it has to come back if the user would rather stay.
        static var showWindow: () -> Void = {}
        private var bell: Bell?

        func applicationDidFinishLaunching(_ notification: Notification) {
            NSApp.appearance = NSAppearance(named: .darkAqua)
            NSWindow.allowsAutomaticWindowTabbing = false
            bell = Bell(lobby: lobby)
        }

        func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

        /// Agents are ended and a push that has begun is finished before the app is gone.
        func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
            guard lobby.session != nil || lobby.closing != nil else { return .terminateNow }
            guard mayQuit() else {
                Self.showWindow()
                return .terminateCancel
            }
            for window in NSApp.windows { window.makeFirstResponder(nil) }
            Task {
                await lobby.closeForGood()
                NSApp.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }

        private func mayQuit() -> Bool {
            guard let agents = lobby.session?.factory.agentsAtWork, agents > 0 else { return true }
            let alert = NSAlert()
            alert.messageText = "Quit Jellyworks?"
            alert.informativeText = Words.leaving(agents)
            alert.addButton(withTitle: "End them and quit")
            alert.addButton(withTitle: "Stay").keyEquivalent = "\u{1b}"
            return alert.runModal() == .alertFirstButtonReturn
        }
    }
}
