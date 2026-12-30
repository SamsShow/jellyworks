import SwiftUI

struct BoardView: View {
    private static let laneMinimum: CGFloat = 206
    private static let spacing: CGFloat = 8
    private static let margin: CGFloat = 12

    var body: some View {
        GeometryReader { box in
            let lanes = CGFloat(TicketStatus.allCases.count)
            let free = box.size.width - 2 * Self.margin - (lanes - 1) * Self.spacing
            let width = max(Self.laneMinimum, free / lanes)
            ScrollView(.horizontal) {
                HStack(spacing: Self.spacing) {
                    ForEach(TicketStatus.allCases, id: \.self) { LaneView(status: $0).frame(width: width) }
                }
                .padding(.horizontal, Self.margin)
                .padding(.bottom, Self.margin)
                .frame(height: box.size.height)
            }
            .scrollIndicators(.never)
            .scrollDisabled(width > Self.laneMinimum)
        }
    }
}

struct LaneView: View {
    static let headerHeight: CGFloat = 38
    let status: TicketStatus

    var body: some View {
        VStack(spacing: 0) {
            LaneHeader(status: status)
            LaneCards(status: status)
        }
        .background(Theme.lane, in: RoundedRectangle(cornerRadius: Theme.laneRadius))
        .overlay { LaneGlow(status: status) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(status.name)
    }
}

/// The edge that lights up under a held card.
private struct LaneGlow: View {
    let status: TicketStatus
    @Environment(CardDrag.self) private var drag
    @Environment(Factory.self) private var factory

    /// Dark over a lane the card cannot go to.
    private var isOpen: Bool {
        guard drag.target?.status == status, let held = drag.held else { return false }
        return held.status == status || factory.canGo(held, to: status)
    }

    var body: some View {
        RoundedRectangle(cornerRadius: Theme.laneRadius)
            .strokeBorder(Theme.color(status).opacity(isOpen ? 0.5 : 0), lineWidth: 1.5)
            .animation(Theme.quick, value: drag.target?.status)
            .allowsHitTesting(false)
    }
}

private struct LaneHeader: View {
    let status: TicketStatus
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @Environment(CardDrag.self) private var drag

    var body: some View {
        HStack(spacing: 7) {
            StatusGlyph(status: status)
            Text(status.name).font(Theme.text(13, .semibold)).foregroundStyle(Theme.ink)
            RollingNumber(value: count, size: 13, color: Theme.ink3)
            Spacer(minLength: 0)
            if let held = drag.held, drag.target?.status == status {
                let isOpen = held.status == status || factory.canGo(held, to: status)
                Text(factory.dropHint(held, over: status))
                    .font(Theme.text(11, .medium))
                    .foregroundStyle(!isOpen ? Theme.warn : status == .todo ? Theme.ink2 : Theme.color(status))
                    .lineLimit(1)
                    .padding(.trailing, 6)
            } else if status == .todo {
                IconButton(name: "New ticket", symbol: "plus", size: 24) { ui.sheet = .newTicket }
            }
        }
        .lineLimit(1)
        .padding(.leading, 13)
        .padding(.trailing, 7)
        .frame(height: LaneView.headerHeight)
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
    }

    private var count: Int {
        if !ui.query.isEmpty { return factory.lane(status).count { factory.matches($0, ui.query) } }
        return status == .merged ? factory.mergedTotal : factory.lane(status).count
    }
}

private struct LaneCards: View {
    let status: TicketStatus
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @Environment(CardDrag.self) private var drag

    var body: some View {
        let cards = drag.visible(status)
        let gap = drag.target?.status == status ? drag.target?.index : nil
        LaneList(
            status: status, cards: cards, words: cards.flatMap { [$0.title, $0.question?.text, $0.question?.permission?.subject] }, held: drag.held, gap: gap, gapHeight: drag.size.height,
            reveal: ui.cardToFocus, drag: drag
        ) { ticket in
            // A card is a small world of its own, so the environment has to be handed over
            CardView(ticket: ticket)
                .environment(factory).environment(ui).environment(drag)
                .environment(\.isInWindow, true)
                .contentTransition(.identity)
        } footer: {
            if status == .merged, factory.lane(.merged).count > ui.mergedLimit {
                Button("Show more") { ui.mergedLimit += 30 }.buttonStyle(SoftButton(tone: .plain))
            }
        }
        .spot(.lane(status))
        .overlay(alignment: .top) {
            if cards.isEmpty, gap == nil {
                if status == .todo, ui.query.isEmpty, factory.isUntouched { FirstTicket() } else { EmptyLane(status: status, isFiltered: !ui.query.isEmpty) }
            }
        }
        .overlay(alignment: .bottom) {
            LinearGradient(colors: [Theme.lane.opacity(0), Theme.lane], startPoint: .top, endPoint: .bottom)
                .frame(height: 30)
                .allowsHitTesting(false)
        }
        // Also below, where a card would stick out of the lane's round corners
        .padding([.horizontal, .bottom], 6)
    }
}

private extension Factory {
    /// A new board. Nobody has written a ticket yet, or all of them are deleted.
    var isUntouched: Bool { TicketStatus.allCases.allSatisfy { lane($0).isEmpty } }
}

/// In To do of a board without any tickets.
private struct FirstTicket: View {
    @Environment(UIState.self) private var ui
    @Environment(Factory.self) private var factory

    var body: some View {
        VStack(spacing: 0) {
            JellyView(look: JellyLook(color: .mint, shape: .gumdrop, accessory: .sprout), prop: .pencil, size: 84, watchesPointer: true, seed: "first") {}
            Text("What should we build?").font(Theme.text(15, .semibold)).foregroundStyle(Theme.ink).padding(.top, 14)
            Text("Write a ticket for \(factory.project.name) and start an agent.")
                .font(Theme.text(12)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 5)
            Button { ui.sheet = .newTicket } label: { Label("New ticket", systemImage: "plus") }.buttonStyle(SoftButton(tone: .primary, height: 32)).padding(.top, 15)
        }
        .padding(.horizontal, 16)
        .padding(.top, 48)
    }
}

private struct EmptyLane: View {
    let status: TicketStatus
    let isFiltered: Bool
    @Environment(Factory.self) private var factory

    var body: some View {
        if isFiltered {
            Text("No matching tickets").font(Theme.text(12)).foregroundStyle(Theme.ink3).padding(.top, 34)
        } else {
            VStack(spacing: 2) {
                JellyView(look: look, mood: .sleepy, size: 60, seed: status.rawValue)
                Text(title).font(Theme.text(13, .medium)).foregroundStyle(Theme.ink2).padding(.top, 8)
                Text(message).font(Theme.text(12)).foregroundStyle(Theme.ink3).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 20)
            .padding(.top, 54)
            .accessibilityElement(children: .combine)
        }
    }

    private var look: JellyLook {
        switch status {
        case .todo: JellyLook(color: .biscuit, shape: .bun, accessory: .none)
        case .working: JellyLook(color: .peach, shape: .gumdrop, accessory: .none)
        case .review: JellyLook(color: .berry, shape: .drop, accessory: .none)
        case .merged: JellyLook(color: .grape, shape: .bean, accessory: .none)
        }
    }

    private var title: String {
        switch status {
        case .todo: "All clear"
        case .working: "Quiet in here"
        case .review: "Nothing to review"
        case .merged: "Nothing merged yet"
        }
    }

    private var message: String {
        switch status {
        case .todo: factory.settings.autopilot ? "Add a ticket and somebody will pick it up." : "Add a ticket, then start an agent."
        case .working: "Drag a ticket here to start an agent on it."
        case .review: "Finished work waits here for a second look."
        case .merged: "Only you can merge. The first one gets confetti."
        }
    }
}
