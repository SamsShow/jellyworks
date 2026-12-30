import SwiftUI

/// Everything drawn on a card, from the ticket alone. The stage uses the same drawing for a
/// card in the air, so this has no place, no seat and no gestures.
struct CardFace: View {
    private static let sides: CGFloat = 11
    private static let ends: CGFloat = 8
    private static let titleLine: CGFloat = 16
    /// Room for three lines of why it waits, or for one line and both meters, so a card keeps its height through a run.
    private static let liveHeight: CGFloat = 56

    let ticket: Ticket
    var isHovered = false
    // Optional, so the stage can draw a card outside the window's environment
    @Environment(Factory.self) private var factory: Factory?

    var body: some View {
        let isActive = ticket.status.isActive, need = factory?.need(of: ticket)
        VStack(alignment: .leading, spacing: 0) {
            CardTop(ticket: ticket)
            Text(ticket.title)
                .font(Theme.text(13, .medium))
                .foregroundStyle(ticket.status == .merged ? Theme.ink2 : Theme.ink)
                .lineLimit(2)
                .padding(.top, 3)
            if let question = asked {
                AskSpace(question: question) { GeometryReader { CardAsk(ticket: ticket, question: question, width: $0.size.width) } }
            } else if isActive {
                CardLive(ticket: ticket, need: need).frame(height: Self.liveHeight, alignment: .top)
            }
            Spacer(minLength: 6)
            CardLabels(ticket: ticket)
                .padding(.trailing, isActive ? Seat.side : 0)
                .frame(height: 19)
        }
        .padding(.horizontal, Self.sides)
        .padding(.vertical, Self.ends)
        // Never wider than its lane, whatever is written on it
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .topLeading)
        .background(isHovered ? Theme.cardHover : Theme.card, in: RoundedRectangle(cornerRadius: Theme.cardRadius))
        .overlay {
            if asked != nil || need != nil {
                RoundedRectangle(cornerRadius: Theme.cardRadius)
                    .strokeBorder(need == .merge ? Theme.good.opacity(0.45) : Theme.warn.opacity(0.75), lineWidth: need == .merge ? 1 : 1.5)
            }
        }
    }

    private var asked: Question? { Self.asked(ticket) }

    private static func asked(_ ticket: Ticket) -> Question? { ticket.status.isActive ? ticket.question : nil }

    // MARK: Height

    /// How tall the drawing above is. The lanes place cards by this, without drawing them first.
    static func height(of ticket: Ticket, width: CGFloat) -> CGFloat {
        let lines: CGFloat = titleWidth(ticket.title) > width - 2 * sides ? 2 : 1
        let live = asked(ticket).map { CardAsk.height(of: $0, width: width - 2 * sides) } ?? (ticket.status.isActive ? liveHeight : 0)
        return 2 * ends + 15 + 3 + lines * titleLine + live + 6 + 19
    }

    /// How far the title reaches from the card's left edge.
    static func titleEnd(of ticket: Ticket, width: CGFloat) -> CGFloat { min(width, sides + titleWidth(ticket.title)) }

    private static var measured: [String: CGFloat] = [:]
    private static let titleFont = Theme.nsText(13, .medium)

    /// On one line.
    private static func titleWidth(_ title: String) -> CGFloat {
        if let known = measured[title] { return known }
        if measured.count > 2000 { measured.removeAll() }
        let width = (title as NSString).size(withAttributes: [.font: titleFont]).width
        measured[title] = width
        return width
    }
}

private struct CardTop: View {
    let ticket: Ticket

    var body: some View {
        HStack(spacing: 6) {
            StatusGlyph(status: ticket.status, size: 13)
            Text(ticket.key).font(Theme.mono(11)).foregroundStyle(Theme.ink3).fixedSize()
            if ticket.status.isActive { DiffCount(ticket: ticket) } else { Spacer(minLength: 0) }
            ModelTag(ticket: ticket)
        }
        .frame(height: 15)
    }
}

/// The labels in full where there is room. Otherwise the first one, or none, and dots for the rest.
private struct CardLabels: View {
    let ticket: Ticket

    var body: some View {
        if ticket.labels.count < 2 {
            row(full: ticket.labels.count)
        } else {
            ViewThatFits(in: .horizontal) {
                row(full: ticket.labels.count)
                row(full: 1)
                row(full: 0)
            }
        }
    }

    private func row(full: Int) -> some View {
        HStack(spacing: 6) {
            PriorityGlyph(priority: ticket.priority)
            ForEach(ticket.labels.prefix(full), id: \.self) { LabelPill(label: $0) }
            if full < ticket.labels.count {
                HStack(spacing: 4) {
                    ForEach(ticket.labels.dropFirst(full), id: \.self) { LabelDot(label: $0) }
                }
                .help(ticket.labels.map(\.name).joined(separator: ", "))
            }
            if ticket.status == .merged { DiffCount(ticket: ticket).frame(minWidth: 62) } else { Spacer(minLength: 0) }
        }
    }
}

/// What runs this ticket: the Claude model, or the name of another CLI. Not on finished work,
/// because that would show today's choice and not the one it was done with.
private struct ModelTag: View {
    let ticket: Ticket
    // Optional, so the stage can draw a card outside the window's environment
    @Environment(Factory.self) private var factory: Factory?

    var body: some View {
        if let name { Text(name).font(Theme.text(11)).foregroundStyle(Theme.ink3).fixedSize() }
    }

    private var name: String? {
        // Whoever sits on the small To do card would cover it
        guard let factory, ticket.stage != .fetching, ticket.status != .merged else { return nil }
        guard let agent = factory.performer(of: ticket) else { return ticket.brain.model?.name }
        return agent.cli == .claude ? factory.brain(for: ticket).model.name : agent.cli.name
    }
}

/// The part of an active card that ticks.
private struct CardLive: View {
    let ticket: Ticket
    let need: Need?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let need, need != .merge {
                // Nobody sits here meanwhile, so the words can have the whole card
                (Text("Needs you. ").fontWeight(.semibold) + Text(ticket.statusLine ?? ""))
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.warn)
                    .lineLimit(3)
                    .padding(.top, 2)
            } else if ticket.stage == .queued || ticket.stage == .checks {
                // Nobody is here, and the reason for that can be a whole sentence
                Text(ticket.liveLine).font(Theme.text(12)).foregroundStyle(Theme.ink2).lineLimit(3).padding(.top, 2)
            } else {
                // The seat is empty this high up, apart from the tip of a hat
                LiveLine(ticket: ticket).padding(.top, 2).padding(.trailing, Seat.side - 20)
                TicketProgress(ticket: ticket).padding(.top, 7).padding(.trailing, Seat.side)
            }
            // Between runs nobody can do anything about a full conversation
            if ticket.stage?.isRunning == true {
                HStack(spacing: 5) {
                    Meter { ticket.context.map { ($0.fraction, contextColor($0.fraction)) } }.frame(width: 30, height: 3)
                    TickText(height: 14) { ticket.context.map { [Self.note($0)] } ?? [] }
                }
                .padding(.top, 6).padding(.trailing, Seat.side)
            } else if need == .merge, let request = ticket.pullRequest {
                Text(verbatim: "Pull request #\(request.number)").font(Theme.text(11)).foregroundStyle(Theme.ink3).lineLimit(1).padding(.top, 6)
            }
        }
    }

    private static func note(_ context: ContextUse) -> TextPiece {
        TextPiece(text: context.isCompacting ? "Compacting" : "\(Words.percent(context.fraction)) context", size: 11, style: .digits,
                  color: contextColor(context.fraction))
    }
}

/// "Editing hooks/slack.ts", with a slow sweep while somebody is busy.
struct LiveLine: View {
    let ticket: Ticket
    var background: Color = Theme.card
    @Environment(Factory.self) private var factory: Factory?
    @Environment(\.isInWindow) private var isInWindow

    var body: some View {
        TickText { [TextPiece(text: ticket.liveLine, color: ticket.stage == .approved ? Theme.good : Theme.ink2)] }
            .overlay {
                if isInWindow {
                    Sweep(isMoving: ticket.stage?.isRunning == true && factory?.settings.running == true, background: background)
                }
            }
    }
}

struct TicketProgress: View {
    let ticket: Ticket
    @Environment(\.accessibilityVoiceOverEnabled) private var isSpoken

    var body: some View {
        Meter { (ticket.progress, ticket.stage == .approved ? Theme.good : Theme.color(ticket.status)) }
            .frame(height: 3)
            .accessibilityElement()
            .accessibilityLabel("Progress")
            .accessibilityValue(isSpoken ? Words.percent(ticket.progress) : "")
    }
}

/// Where agents sit on a card. A worker and a reviewer can overlap for a moment, so they fan out.
struct Seat: View {
    static let side: CGFloat = 72
    /// Between the seat and the card's right edge. A waved flag needs some of it.
    static let margin: CGFloat = 11
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        let seated = Whereabouts.shared.card(ticket.id).seated.compactMap { factory.agent($0) }
        ZStack {
            ForEach(seated) { agent in
                let behind = seated.count - 1 - (seated.firstIndex { $0 === agent } ?? 0)
                let pose = ticket.pose(of: agent)
                JellyView(look: agent.look, mood: pose.mood, prop: pose.prop, size: Self.side, seed: agent.id)
                    .offset(x: CGFloat(behind) * -24)
            }
        }
        .frame(width: Self.side, height: Self.side)
        .padding(.trailing, Self.margin)
        .padding(.bottom, 6)
        .allowsHitTesting(false)
    }
}

extension Ticket {
    func pose(of agent: Agent) -> (mood: JellyMood, prop: JellyProp) {
        if status == .merged { return Stage.approved.pose }
        // A worker who has not left yet should not pick up the reviewer's magnifier
        if stage == .reviewing, agent.role == .worker { return Stage.checks.pose }
        return stage?.pose ?? (.idle, .none)
    }
}
