import SwiftUI

/// The window: the board of the open project, or the welcome screen.
struct MainView: View {
    @Environment(Lobby.self) private var lobby
    @Environment(\.openWindow) private var openWindow
    @State private var isTargeted = false

    var body: some View {
        ZStack {
            if let session = lobby.session {
                // A new identity per project, so nothing on screen survives from one to the next
                RootView().session(session).id(ObjectIdentifier(session))
            } else if let name = lobby.closing {
                ClosingView(name: name)
            } else {
                WelcomeView(isTargeted: isTargeted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.floor)
        .overlay {
            if isTargeted, lobby.session != nil { DropVeil().transition(.opacity) }
        }
        .overlay(alignment: .bottom) { LookingNote() }
        .animation(Theme.quick, value: isTargeted)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .environment(\.isInWindow, true)
        .dropDestination(for: URL.self) { urls, _ in
            guard !lobby.isCovered, let folder = urls.first(where: \.isFileURL) else { return false }
            lobby.look(at: folder)
            return true
        } isTargeted: { isTargeted = $0 }
        .modifier(LobbyDialogs())
        .navigationTitle(lobby.session?.factory.project.name ?? "Jellyworks")
        .task { await lobby.clis.look() }
        .onAppear { JellyworksApp.Delegate.showWindow = { openWindow(id: "main") } }
    }
}

private struct LobbyDialogs: ViewModifier {
    @Environment(Lobby.self) private var lobby

    func body(content: Content) -> some View {
        content
            // One sheet that changes what is in it, so going from a list to a folder does not close and open it
            .sheet(isPresented: Binding { lobby.found != nil } set: { if !$0 { lobby.found = nil } }) { FoundSheet() }
            .alert(title, isPresented: Binding { lobby.question != nil } set: { if !$0 { lobby.question = nil } }, presenting: lobby.question) { question in
                switch question {
                case .leave(let next):
                    Button("End them and leave") { lobby.go(to: next) }
                    Button("Stay", role: .cancel) {}
                case .forget(let project):
                    Button("Forget it") { lobby.forget(project) }
                    Button("Cancel", role: .cancel) {}
                case .missing(let project):
                    Button("Find it") { lobby.find(project) }
                    Button("Forget it") { lobby.forget(project) }
                    Button("Cancel", role: .cancel) {}
                }
            } message: { question in
                Text(message(question))
            }
    }

    private var title: String {
        switch lobby.question {
        case .leave: "Leave \(lobby.session?.factory.project.name ?? "this project")?"
        case .forget(let project): "Forget \(project.name)?"
        case .missing(let project): "\(project.name) is not there"
        case nil: ""
        }
    }

    private func message(_ question: Lobby.Question) -> String {
        switch question {
        case .leave: return Words.leaving(lobby.session?.factory.agentsAtWork ?? 0)
        case .forget(let project):
            let agents = lobby.session?.factory.project.id == project.id ? lobby.session?.factory.agentsAtWork ?? 0 : 0
            return "It goes off the list. The folder, the branches and the board stay on this Mac, so the tickets are back when you open the folder again."
                + (agents > 0 ? " \(agents.of("agent")) at work will be stopped." : "")
        case .missing(let project): return "There is no folder at \(project.root.short). It may have moved, or be on a disk that is not connected."
        }
    }
}

/// The last project's agents are going home. Mostly too short to see.
private struct ClosingView: View {
    let name: String

    var body: some View {
        VStack(spacing: 14) {
            JellyView(look: JellyLook(color: .mint, shape: .gumdrop, accessory: .sprout), mood: .sleepy, size: 96, seed: "closing")
            HStack(spacing: 9) {
                DotMatrix(isMoving: true)
                Text("Closing \(name)").font(Theme.text(13, .medium)).foregroundStyle(Theme.ink2)
            }
        }
        .background { WindowHandle().frame(width: 4000, height: 4000) }
    }
}

/// A folder is held over an open board.
private struct DropVeil: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
            Label("Drop it to open the project", systemImage: "folder").font(Theme.text(16, .semibold)).foregroundStyle(Theme.ink)
                .padding(.horizontal, 22).padding(.vertical, 16)
                .background(Theme.lane, in: RoundedRectangle(cornerRadius: 14))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.color(.review), lineWidth: 1.5))
        }
        .allowsHitTesting(false)
    }
}

/// Only for a folder that takes a while, for example because its server has to be asked.
private struct LookingNote: View {
    @Environment(Lobby.self) private var lobby
    @State private var shown: URL?

    var body: some View {
        ZStack {
            if let shown, lobby.found == nil {
                HStack(spacing: 10) {
                    DotMatrix(isMoving: true)
                    Text("Looking at \(shown.lastPathComponent)").font(Theme.text(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                    IconButton(name: "Stop looking", symbol: "xmark", size: 24) { lobby.stopLooking() }
                }
                .padding(.leading, 14).padding(.trailing, 7).frame(height: 40)
                .background(Theme.raised, in: Capsule())
                .padding(.bottom, 22)
                .transition(.opacity)
            }
        }
        .animation(Theme.quick, value: shown)
        .task(id: lobby.looking) {
            guard let folder = lobby.looking else { return shown = nil }
            try? await Task.sleep(for: .milliseconds(300))
            if !Task.isCancelled { shown = folder }
        }
    }
}
