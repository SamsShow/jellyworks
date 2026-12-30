import SwiftUI

/// Command K: type a few letters, press Return, be there.
struct JumpPalette: View {
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @State private var text = ""
    @State private var selected = 0
    /// Off the board, and only looked for by name.
    @State private var closed: [Ticket] = []
    @FocusState private var isFocused: Bool

    private enum Hit: Identifiable {
        case agent(Agent), ticket(Ticket)
        var id: String {
            switch self {
            case .agent(let agent): agent.id
            case .ticket(let ticket): ticket.id
            }
        }
    }

    var body: some View {
        let hits = hits
        ZStack(alignment: .top) {
            Color.black.opacity(0.45).onTapGesture { ui.isJumping = false }.accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(Theme.ink3)
                    TextField("Jump to", text: $text, prompt: Text(verbatim: ""))
                        .hint("Jump to a ticket or an agent", isShown: text.isEmpty)
                        .textFieldStyle(.plain)
                        .font(Theme.text(16))
                        .foregroundStyle(Theme.ink)
                        .focused($isFocused)
                        .onSubmit { if hits.indices.contains(selected) { go(hits[selected]) } }
                        .onKeyPress(.downArrow) { step(1, hits.count) }
                        .onKeyPress(.upArrow) { step(-1, hits.count) }
                }
                .padding(.horizontal, 16)
                .frame(height: 50)
                Theme.line.frame(height: 1)
                if hits.isEmpty {
                    Text("Nothing by that name").font(Theme.text(13)).foregroundStyle(Theme.ink3).frame(height: 64)
                } else {
                    VStack(spacing: 1) {
                        ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                            Button { go(hit) } label: { row(hit, isOn: index == selected) }
                                .buttonStyle(.plain)
                                .onHover { if $0 { selected = index } }
                        }
                    }
                    .padding(6)
                }
            }
            .frame(width: 520)
            .background(Theme.lane, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.raised))
            .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
            .padding(.top, 96)
        }
        .onAppear { isFocused = true }
        .onChange(of: text) {
            selected = 0
            let needle = text.trimmed
            closed = needle.count < 2 ? [] : factory.closedTickets(matching: needle)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityLabel("Jump to")
    }

    /// Agents first when they match by name, then tickets in the order of the board.
    private var hits: [Hit] {
        let needle = text.trimmingCharacters(in: .whitespaces)
        let agents = factory.agents.filter { needle.isEmpty || $0.name.localizedCaseInsensitiveContains(needle) }
        let order: [TicketStatus] = [.working, .review, .todo, .merged]
        let tickets = order.flatMap { factory.lane($0) }.filter { factory.matches($0, needle) }
        return agents.prefix(needle.isEmpty ? 3 : 4).map(Hit.agent) + tickets.prefix(needle.isEmpty ? 5 : 6).map(Hit.ticket) + closed.map(Hit.ticket)
    }

    private func step(_ by: Int, _ count: Int) -> KeyPress.Result {
        if count > 0 { selected = (selected + by + count) % count }
        return .handled
    }

    private func go(_ hit: Hit) {
        ui.isJumping = false
        switch hit {
        case .agent(let agent):
            if let id = agent.ticketID { ui.openTicketID = id } else { ui.sheet = .agent(agent.id) }
        case .ticket(let ticket) where factory.ticket(ticket.id) == nil: ui.sheet = .closed(ticket.id)
        case .ticket(let ticket):
            ui.page = .board
            ui.query = ""
            if let place = factory.lane(.merged).firstIndex(where: { $0 === ticket }) { ui.mergedLimit = max(ui.mergedLimit, place + 1) }
            ui.openTicketID = ticket.id
            ui.cardToFocus = ticket.id
        }
    }

    private func row(_ hit: Hit, isOn: Bool) -> some View {
        HStack(spacing: 10) {
            switch hit {
            case .agent(let agent):
                JellyFace(look: agent.look, size: 20)
                Text(agent.name).font(Theme.text(13, .medium)).foregroundStyle(Theme.ink)
                Text(factory.tag(for: agent)).font(Theme.text(12)).foregroundStyle(Theme.ink3)
            case .ticket(let ticket):
                StatusGlyph(status: ticket.status).frame(width: 20)
                Text(ticket.title).font(Theme.text(13, .medium)).foregroundStyle(Theme.ink)
                Spacer(minLength: 8)
                if factory.ticket(ticket.id) == nil { Text("Off the board").font(Theme.text(11)).foregroundStyle(Theme.ink3) }
                Text(ticket.key).font(Theme.mono(11)).foregroundStyle(Theme.ink3)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(isOn ? Theme.raised : .clear, in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
