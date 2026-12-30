import SwiftUI

/// The open project.
struct RootView: View {
    @Environment(UIState.self) private var ui

    var body: some View {
        HStack(spacing: 0) {
            Sidebar()
            VStack(spacing: 0) {
                TopBar()
                switch ui.page {
                case .board: BoardView()
                case .activity: ActivityView()
                }
            }
        }
        // From the left edge even if something does not fit, so the sidebar never leaves the window
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .background(Theme.floor)
        .overlay { StageOverlay().allowsHitTesting(false).accessibilityHidden(true) }
        // Above the stage, so a card carried to a lane under the panel goes behind it
        .overlay { PanelHost().padding(.top, TopBar.height) }
        .overlay { FloatingCard() }
        .overlay {
            if ui.isJumping { JumpPalette().transition(.opacity) }
        }
        .animation(Theme.quick, value: ui.isJumping)
        .ignoresSafeArea()
        .preferredColorScheme(.dark)
        .environment(\.isInWindow, true)
        // Otherwise a line that changes while cards make room is blended from old to new on every frame
        .contentTransition(.identity)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1160 } action: { hasRoom in
            guard ui.hasRoomForSidebar != hasRoom else { return }
            ui.hasRoomForSidebar = hasRoom
            ui.sidebarChoice = nil
        }
        .modifier(Dialogs())
    }
}

private struct Dialogs: ViewModifier {
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    func body(content: Content) -> some View {
        @Bindable var ui = ui
        content
            .sheet(item: $ui.sheet) { sheet in
                switch sheet {
                case .newTicket: NewTicketSheet()
                case .agent(let id): AgentSheet(agent: id.flatMap { factory.agent($0) })
                case .change(let id): if let ticket = factory.ticket(id) { ChangeSheet(ticket: ticket) }
                case .closed(let id): if let ticket = factory.closedTicket(id) { ClosedSheet(ticket: ticket) }
                case .merge(let id): if let ticket = factory.ticket(id) { MergeDialog(ticket: ticket).environment(\.isInWindow, true) }
                }
            }
            .alert(title, isPresented: Binding { ui.confirmation != nil } set: { if !$0 { ui.confirmation = nil } }, presenting: ui.confirmation) { what in
                Button("Delete ticket", role: .destructive) { confirm(what) }
                Button("Cancel", role: .cancel) {}
            } message: { what in
                Text(message(what))
            }
    }

    private var title: String {
        guard case .deleteTicket(let id) = ui.confirmation else { return "" }
        return "Delete \(factory.ticket(id)?.key ?? "ticket")?"
    }

    private func message(_ what: UIState.Confirmation) -> String {
        switch what {
        case .deleteTicket(let id):
            (["\"\(factory.ticket(id)?.title ?? "")\" and its activity will be gone for good."] + factory.whatDeletingMeans(id)).joined(separator: "\n\n")
        }
    }

    private func confirm(_ what: UIState.Confirmation) {
        switch what {
        case .deleteTicket(let id):
            if ui.openTicketID == id { ui.openTicketID = nil }
            factory.deleteTicket(id)
        }
    }
}
