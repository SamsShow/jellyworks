import AppKit
import SwiftUI

/// Everything that is in the air: flying jellies, carried cards and confetti.
/// Goes over the whole window content, once.
struct StageOverlay: View {
    @Environment(Factory.self) private var factory
    @Environment(CardDrag.self) private var drag
    @Environment(UIState.self) private var ui
    @AppStorage(Playtime.key) private var isPlaytime = true

    var body: some View {
        // Whatever is read here moves the ledges or says whether anybody may play on them
        let floor = StageFloor(
            isOpen: isPlaytime && factory.settings.running && ui.page == .board, isPanelOpen: ui.openTicketID != nil, isSidebarOpen: ui.isSidebarOpen)
        StageHost(factory: factory, drag: drag, floor: floor)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// What the stage has to know about the rest of the window.
struct StageFloor: Equatable {
    /// Idle jellies may come out and play.
    var isOpen = false
    /// The ticket panel covers the right side.
    var isPanelOpen = false
    var isSidebarOpen = true
}

/// Who is out playing right now, for the sidebar.
@Observable final class Playtime {
    static let shared = Playtime()
    /// The setting's name in the user defaults.
    static let key = "playtime"
    var players: Set<String> = []
}

private struct StageHost: NSViewRepresentable {
    let factory: Factory
    let drag: CardDrag
    let floor: StageFloor

    func makeNSView(context: Context) -> StageView {
        let view = StageView(factory: factory, drag: drag)
        view.listen()
        return view
    }

    func updateNSView(_ view: StageView, context: Context) { view.floor = floor }

    static func dismantleNSView(_ view: StageView, coordinator: ()) { view.close() }
}
