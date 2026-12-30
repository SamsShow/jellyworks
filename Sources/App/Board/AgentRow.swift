import SwiftUI

struct AgentRow: View {
    let agent: Agent
    let isOpen: Bool
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 10) {
            AgentHome(agent: agent)
                .overlay(alignment: .bottomTrailing) {
                    if !isOpen { RailBadge(agent: agent).offset(x: 4, y: 4).accessibilityHidden(true) }
                }
            if isOpen {
                Button(action: open) {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 6) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(agent.name).font(Theme.text(13, .semibold)).foregroundStyle(Theme.ink)
                                if agent.status != .waiting { Text(factory.tag(for: agent)).font(Theme.text(11)).foregroundStyle(Theme.ink3) }
                            }
                            Spacer(minLength: 0)
                            AgentState(agent: agent)
                        }
                        .frame(height: 18)
                        AgentLine(agent: agent)
                    }
                    .lineLimit(1)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(hint)
            }
        }
        .padding(.leading, isOpen ? 4 : 0)
        .padding(.trailing, isOpen ? 10 : 0)
        .frame(height: 52)
        .background(background, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
        .onTapGesture(perform: open)
        .overlay {
            // On the rail there is no name to press, so the whole row is the button
            if !isOpen {
                Button(action: open) { Color.clear.contentShape(Rectangle()) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(spoken)
                    .accessibilityHint(hint)
                    .background { LiveTip { "\(agent.name), \(factory.tag(for: agent)). \(agent.activity)" } }
            }
        }
        .contextMenu { AgentMenu(agent: agent) }
    }

    private var hint: String { agent.ticketID == nil ? "Edits \(agent.name)" : "Opens the ticket" }

    private var spoken: String {
        let key = agent.ticketID.flatMap { factory.ticket($0)?.key }
        let state = switch agent.status {
        case .waiting: "needs you" + (key.map { " on \($0)" } ?? "")
        case .working: key.map { "at work on \($0)" } ?? "working"
        case .idle: "idle"
        }
        return "\(agent.name), \(factory.tag(for: agent)), \(state)"
    }

    private var background: Color {
        guard isOpen else { return .clear }
        return isHovered ? Theme.card : agent.ticketID == nil ? .clear : Theme.lane
    }

    private func open() {
        if let id = agent.ticketID { ui.openTicketID = id } else { ui.sheet = .agent(agent.id) }
    }
}

private struct AgentMenu: View {
    let agent: Agent
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        if let ticket = agent.ticketID.flatMap({ factory.ticket($0) }) {
            Button("Open ticket") { ui.openTicketID = ticket.id }
            if factory.hasRun(ticket) { Button("Stop agent") { factory.stop(ticket.id) } }
            Divider()
        }
        Button("Edit \(agent.name)") { ui.sheet = .agent(agent.id) }
    }
}

/// The box a jelly lives in. A ghost keeps its place while it is out.
private struct AgentHome: View {
    let agent: Agent
    @State private var isSleepy = false
    @State private var pokes = 0

    var body: some View {
        let isHome = Whereabouts.shared.agent(agent.id).place == .home
        let isResting = isHome && agent.status == .idle
        Group {
            if isHome {
                JellyView(look: agent.look, mood: mood, size: 40, watchesPointer: !isSleepy, seed: agent.id) { pokes += 1 }
            } else {
                JellyView(look: agent.look, size: 40, ghost: true, seed: agent.id)
            }
        }
        .frame(width: 44, height: 44)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 10))
        .spot(.home(agent.id))
        .accessibilityHidden(true)
        // Starts over when the jelly leaves, comes back or gets poked
        .task(id: Rest(isResting: isResting, pokes: pokes)) {
            isSleepy = false
            guard isResting, agent.role != .lead else { return }
            try? await Task.sleep(for: .seconds(45))
            if !Task.isCancelled { isSleepy = true }
        }
    }

    private struct Rest: Equatable {
        let isResting: Bool
        let pokes: Int
    }

    private var mood: JellyMood {
        if agent.status == .waiting { return .worried }
        return isSleepy ? .sleepy : .idle
    }
}

/// "JW-128 · Editing hooks/slack.ts", or what the agent is up to between runs.
private struct AgentLine: View {
    let agent: Agent
    @Environment(Factory.self) private var factory

    var body: some View {
        TickText {
            if let ticket = agent.ticketID.flatMap({ factory.ticket($0) }) {
                return [
                    TextPiece(text: ticket.key, size: 11, style: .mono),
                    TextPiece(text: " · \(ticket.stage?.isRunning == true ? ticket.liveLine : agent.activity)"),
                ]
            }
            let line = Playtime.shared.players.contains(agent.id) ? "Playing" : agent.activity.isEmpty ? "At home" : agent.activity
            return [TextPiece(text: line, color: Theme.ink3)]
        }
    }
}

/// Moving dots, "Needs you" or nothing much. Each has its own shape and words.
private struct AgentState: View {
    let agent: Agent
    @Environment(Factory.self) private var factory

    var body: some View {
        HStack(spacing: 6) {
            switch agent.status {
            case .waiting:
                Text("Needs you")
                    .font(Theme.text(11, .semibold))
                    .foregroundStyle(Theme.warn)
                    .padding(.horizontal, 7)
                    .frame(height: 18)
                    .background(Color(hex: 0x3B3022), in: Capsule())
            case .working:
                ContextRing { agent.ticketID.flatMap { factory.ticket($0)?.context } }
                DotMatrix(isMoving: factory.settings.running).help("Working").accessibilityLabel("Working")
            case .idle:
                // The second line already says when somebody plays or walks the floor
                if agent.role != .lead, !Playtime.shared.players.contains(agent.id) { Text("Idle").font(Theme.text(11)).foregroundStyle(Theme.ink3) }
            }
        }
        .fixedSize()
    }
}

/// The same three states on the narrow rail, where there is no room for words.
private struct RailBadge: View {
    let agent: Agent
    @Environment(Factory.self) private var factory

    var body: some View {
        switch agent.status {
        case .waiting:
            Image(systemName: "questionmark").font(.system(size: 10, weight: .heavy)).foregroundStyle(Theme.floor)
                .frame(width: 17, height: 17).background(Theme.warn, in: Circle())
                .overlay(Circle().strokeBorder(Theme.rail, lineWidth: 1.5))
        case .working:
            DotMatrix(isMoving: factory.settings.running)
                .padding(3).background(Theme.rail, in: RoundedRectangle(cornerRadius: 6))
        case .idle:
            EmptyView()
        }
    }
}
