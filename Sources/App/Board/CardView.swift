import SwiftUI

/// A card in its place in a lane: the drawing, the seat, and everything it answers to.
struct CardView: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @Environment(CardDrag.self) private var drag
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let place = Whereabouts.shared.card(ticket.id)
        let isAway = place.isCarried || drag.floating === ticket
        CardFace(ticket: ticket, isHovered: isHovered)
            .overlay(alignment: .bottomTrailing) {
                Seat(ticket: ticket).background {
                    Color.clear.frame(width: Seat.side, height: Seat.side).spot(.seat(ticket.id)).padding(.trailing, Seat.margin).padding(.bottom, 6)
                }
            }
            .overlay { CardEdge(ticket: ticket, isFocused: isFocused) }
            .onChange(of: place.landings) { drag.lanes[ticket.status]?.bounce(ticket.id) }
            .opacity(isAway ? 0 : 1)
            .spot(.card(ticket.id))
            .contentShape(RoundedRectangle(cornerRadius: Theme.cardRadius))
            .onHover { isHovered = $0 }
            .onTapGesture { ui.openTicketID = ticket.id }
            .gesture(DragGesture(minimumDistance: 5, coordinateSpace: .local).onChanged { drag.start(ticket, grabbedAt: $0.startLocation) })
            .contextMenu { TicketMenu(ticket: ticket) }
            .focusable()
            .focused($isFocused)
            .focusEffectDisabled()
            .onKeyPress(.return) {
                ui.openTicketID = ticket.id
                return .handled
            }
            .onMoveCommand(perform: walk)
            .onChange(of: isFocused) { _, now in
                if now { ui.focusedCardID = ticket.id } else if ui.focusedCardID == ticket.id { ui.focusedCardID = nil }
            }
            .onChange(of: ui.cardToFocus, initial: true) { _, id in
                guard id == ticket.id else { return }
                isFocused = true
                ui.cardToFocus = nil
            }
            .accessibilityElement(children: .ignore)
            .modifier(SpokenCard(ticket: ticket))
            .accessibilityAddTraits(.isButton)
            .accessibilityHidden(isAway)
            .accessibilityAction { ui.openTicketID = ticket.id }
            .accessibilityActions {
                ForEach(TicketStatus.allCases.filter { factory.canGo(ticket, to: $0) }, id: \.self) { status in
                    Button("Move to \(status.name)") { ui.moveToTop(ticket, status, in: factory) }
                }
            }
    }

    /// Plain arrows walk from card to card. With Command they move the card, see the Ticket menu.
    private func walk(_ direction: MoveCommandDirection) {
        let cards = drag.visible(ticket.status)
        guard let row = cards.firstIndex(where: { $0 === ticket }) else { return }
        switch direction {
        case .up where row > 0: walk(to: cards[row - 1])
        case .down where row + 1 < cards.count: walk(to: cards[row + 1])
        case .left: sideways(TicketStatus.allCases.reversed(), row)
        case .right: sideways(TicketStatus.allCases, row)
        default: break
        }
    }

    private func sideways(_ order: [TicketStatus], _ row: Int) {
        let next = order.drop { $0 != ticket.status }.dropFirst().map { drag.visible($0) }.first { !$0.isEmpty }
        if let next { walk(to: next[min(row, next.count - 1)]) }
    }

    /// An open panel comes along, so the card with the ring and the open ticket stay the same.
    private func walk(to card: Ticket) {
        ui.cardToFocus = card.id
        if ui.openTicketID != nil { ui.openTicketID = card.id }
    }
}

/// What VoiceOver says about a card. On its own, because it changes with every tick and the card does not.
private struct SpokenCard: ViewModifier {
    let ticket: Ticket
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken

    func body(content: Content) -> some View {
        let live = isSpoken && ticket.status.isActive ? ". \([ticket.question?.text, ticket.question?.permission?.subject].compactMap(\.self).joined(separator: " ").nonEmpty ?? ticket.liveLine)" : ""
        content.accessibilityLabel("\(ticket.key), \(ticket.title). \(ticket.status.name), \(ticket.priority.name) priority\(live)")
    }
}

/// Shows which card has the keyboard and which one is open. Reads that by itself, so the card does not.
private struct CardEdge: View {
    let ticket: Ticket
    let isFocused: Bool
    @Environment(UIState.self) private var ui
    @Environment(Factory.self) private var factory

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Theme.cardRadius)
        if isFocused {
            shape.strokeBorder(Theme.color(.review), lineWidth: 2)
        } else if ui.openTicketID == ticket.id, ticket.question == nil, [nil, .merge].contains(factory.need(of: ticket)) {
            shape.strokeBorder(Theme.ink3, lineWidth: 1)
        }
    }
}

/// Everything that can be done to a ticket, for its card's context menu.
struct TicketMenu: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        Button("Open") { ui.openTicketID = ticket.id }
        Divider()
        if factory.canStart(ticket) { Button(factory.need(of: ticket)?.startName ?? (ticket.stage == .queued ? "Try now" : "Start agent")) { factory.start(ticket.id) } }
        if factory.canStop(ticket) {
            Button(ticket.stage == .queued ? "Leave the queue" : ticket.status == .review ? "Stop the review" : "Stop agent") { factory.stop(ticket.id) }
        }
        if factory.canBringUpToDate(ticket) { Button("Bring it up to date") { factory.bringUpToDate(ticket.id) } }
        if ticket.status == .review { Button("Approve and merge") { ui.askToMerge(ticket) } }
        if factory.canClose(ticket) { Button("Done, close it") { factory.closeTicket(ticket.id) } }
        if ticket.place != nil, ticket.additions + ticket.deletions > 0 { Button("Show the change") { ui.sheet = .change(ticket.id) } }
        if factory.canCompact(ticket) { Button("Compact now") { factory.compact(ticket.id) } }
        Menu("Move to") {
            StatusItems(ticket: ticket)
        }
        Divider()
        Picker("Priority", selection: edited(\.priority)) {
            ForEach(Priority.allCases.reversed(), id: \.self) { Text($0.name).tag($0) }
        }
        Picker("Agent", selection: edited(\.agentID)) {
            Text("Anyone free").tag(String?.none)
            ForEach(factory.agents.filter { $0.role == .worker }) { Text($0.name).tag(Optional($0.id)) }
        }
        .disabled(!factory.canReassign(ticket))
        if factory.usesClaude(ticket) {
            Picker("Model", selection: edited(\.brain.model)) {
                Text("Default (\(factory.inherited(by: ticket).modelName))").tag(ClaudeModel?.none)
                ForEach(ClaudeModel.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
            Picker("Thinking", selection: edited(\.brain.thinking)) {
                Text("Default (\(factory.inherited(by: ticket).thinkingName))").tag(Thinking?.none)
                ForEach(Thinking.allCases, id: \.self) { Text($0.name).tag(Optional($0)) }
            }
        }
        Divider()
        Button("Copy key") { Clipboard.copy(ticket.key) }
        if let request = ticket.pullRequest { Button("Open pull request #\(request.number)") { Finder.openPage(request.url) } }
        if let place = ticket.place {
            Button("Copy branch name") { Clipboard.copy(place.branch) }
            Button("Show folder in Finder") { Finder.show(place.folder) }
        }
        Divider()
        Button("Delete ticket", role: .destructive) { ui.confirmation = .deleteTicket(ticket.id) }
    }

    private func edited<Value>(_ path: ReferenceWritableKeyPath<Ticket, Value>) -> Binding<Value> {
        factory.binding(ticket, path)
    }
}

extension Factory {
    /// Edits go through the engine, so they are saved and reach a run that is under way.
    func binding<Value>(_ ticket: Ticket, _ path: ReferenceWritableKeyPath<Ticket, Value>) -> Binding<Value> {
        Binding { ticket[keyPath: path] } set: { value in self.edit(ticket) { $0[keyPath: path] = value } }
    }

    func binding<Value>(_ path: WritableKeyPath<FactorySettings, Value>) -> Binding<Value> {
        Binding { self.settings[keyPath: path] } set: { value in self.updateSettings { $0[keyPath: path] = value } }
    }

    /// The other CLIs choose their own model.
    func usesClaude(_ ticket: Ticket) -> Bool { performer(of: ticket).map { $0.cli == .claude } ?? true }
}

enum Clipboard {
    static func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
