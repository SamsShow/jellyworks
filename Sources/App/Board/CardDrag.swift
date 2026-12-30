import AppKit
import Observation
import SwiftUI

/// Picking a card up, aiming it at a place in a lane and letting it glide in.
///
/// A gesture on the card only starts the drag. From there the window's own mouse events drive
/// it, so it goes on wherever the pointer is and whatever happens to the card's view.
/// All points are from the window's top left corner.
@Observable final class CardDrag {
    struct Target: Equatable {
        var status: TicketStatus
        /// Place among the lane's other visible cards.
        var index: Int
    }

    /// The card in the user's hand. Its place in the lane is closed while this is set.
    private(set) var held: Ticket?
    private(set) var target: Target?
    /// The card being drawn above the board: held, or gliding into place after the drop.
    private(set) var floating: Ticket?
    private(set) var origin = CGPoint.zero
    private(set) var size = CGSize.zero
    private(set) var tilt = 0.0
    private(set) var isLifted = false

    /// The lanes on screen. They know where everything is.
    @ObservationIgnored var lanes: [TicketStatus: LaneScroll] = [:]
    /// Cards that agents are carrying. The lanes ask while they are updated, so it must not be observed.
    @ObservationIgnored var carried: Set<String> = []

    @ObservationIgnored private let factory: Factory
    @ObservationIgnored private let ui: UIState
    @ObservationIgnored private var home: Target?
    @ObservationIgnored private var grab = CGSize.zero
    @ObservationIgnored private var pointer = CGPoint.zero
    @ObservationIgnored private var speed = 0.0
    @ObservationIgnored private var monitor: Any?
    @ObservationIgnored private var loop: Task<Void, Never>?

    init(factory: Factory, ui: UIState) {
        self.factory = factory
        self.ui = ui
    }

    func visible(_ status: TicketStatus) -> [Ticket] {
        let all = factory.lane(status).filter { factory.matches($0, ui.query) }
        return status == .merged ? Array(all.prefix(ui.mergedLimit)) : all
    }

    /// SwiftUI does not tell a view that is taken away that it lost the keyboard, and the menus would go on acting on its ticket.
    func loseFocus(_ ticketID: String) {
        if ui.focusedCardID == ticketID { ui.focusedCardID = nil }
    }

    // MARK: Hand

    func start(_ ticket: Ticket, grabbedAt grip: CGPoint) {
        guard held == nil, floating == nil, let index = visible(ticket.status).firstIndex(where: { $0 === ticket }) else { return }
        let place = Target(status: ticket.status, index: index)
        guard let corner = corner(of: place, moving: ticket), let lane = lanes[ticket.status] else { return }
        home = place
        size = CGSize(width: lane.place.width, height: lane.height(of: ticket))
        origin = corner
        grab = CGSize(width: grip.x, height: grip.y)
        pointer = CGPoint(x: corner.x + grip.x, y: corner.y + grip.y)
        speed = 0
        tilt = 0
        held = ticket
        floating = ticket
        target = place
        withAnimation(Theme.appear) { isLifted = true }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDragged, .leftMouseUp]) { [weak self] event in
            guard let self, let content = event.window?.contentView else { return event }
            let place = event.locationInWindow
            self.move(to: CGPoint(x: place.x, y: content.bounds.height - place.y))
            if event.type == .leftMouseUp { self.drop() }
            return event
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                self?.tick()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    func move(to point: CGPoint) {
        guard held != nil else { return }
        speed = speed * 0.6 + Double(point.x - pointer.x) * 0.4
        pointer = point
        origin = CGPoint(x: point.x - grab.width, y: point.y - grab.height)
        aim()
    }

    func drop() {
        guard let ticket = held else { return }
        let landing = target
        // The gap closes and the card appears in the same frame, so no other card should move
        withTransaction(\.disablesAnimations, true) {
            // On Merged it is only a question, so the card goes back to its place
            if let landing, landing != home {
                ui.move(ticket, to: landing.status, before: neighbour(after: landing, moving: ticket), in: factory)
            }
            held = nil
            target = nil
        }
        glide(ticket)
    }

    func cancel() {
        guard let ticket = held else { return }
        withTransaction(\.disablesAnimations, true) {
            held = nil
            target = nil
        }
        glide(ticket)
    }

    /// Carries the drawn card to where the real one now is, then swaps them.
    private func glide(_ ticket: Ticket) {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        loop?.cancel()
        loop = nil
        home = nil
        let index = visible(ticket.status).firstIndex { $0 === ticket }
        let place = index.flatMap { corner(of: Target(status: ticket.status, index: $0), moving: ticket) }
        withAnimation(Theme.appear, completionCriteria: .logicallyComplete) {
            if let place { origin = place }
            tilt = 0
            isLifted = false
        } completion: {
            self.floating = nil
        }
    }

    // MARK: Aim

    /// Lean settles by itself and the lane under the card scrolls near its ends, both without new mouse events.
    private func tick() {
        speed *= 0.86
        let lean = Theme.reduceMotion ? 0 : min(9, max(-9, speed * 0.75))
        let next = tilt + (lean - tilt) * 0.22
        if abs(next - tilt) > 0.02 { tilt = next }

        guard let status = target?.status, let lane = lanes[status] else { return }
        let reach: CGFloat = 44, frame = lane.place
        let above = frame.minY + reach - pointer.y
        let below = pointer.y - (frame.maxY - reach)
        let push = above > 0 ? -above : max(0, below)
        guard push != 0 else { return }
        let offset = min(lane.limit, max(0, lane.offset + min(14, max(-14, push * 0.3))))
        guard offset != lane.offset else { return }
        lane.offset = offset
        aim()
    }

    private func aim() {
        guard let held else { return }
        let near = lanes.mapValues(\.place).min { away($0.value) < away($1.value) }
        // Further than this from every lane, a drop puts the card back
        guard let (status, frame) = near, away(frame) <= 48, let lane = lanes[status] else {
            if target != nil { target = nil }
            return
        }
        let y = origin.y - frame.minY - LaneScroll.top + lane.offset
        let tops = tops(of: visible(status).filter { $0 !== held }, in: lane)
        let index = tops.indices.min { abs(tops[$0] - y) < abs(tops[$1] - y) } ?? 0
        let next = Target(status: status, index: index)
        if target != next { target = next }
    }

    private func away(_ frame: CGRect) -> CGFloat { max(frame.minX - pointer.x, pointer.x - frame.maxX, 0) }

    /// The top of every place a card could go, the end included, as if no gap were open.
    private func tops(of cards: [Ticket], in lane: LaneScroll) -> [CGFloat] {
        cards.reduce(into: [0]) { tops, card in tops.append(tops[tops.count - 1] + lane.height(of: card) + LaneScroll.spacing) }
    }

    private func corner(of place: Target, moving ticket: Ticket) -> CGPoint? {
        guard let lane = lanes[place.status] else { return nil }
        let tops = tops(of: visible(place.status).filter { $0 !== ticket }, in: lane)
        let y = tops[min(place.index, tops.count - 1)]
        return CGPoint(x: lane.place.minX, y: lane.place.minY + LaneScroll.top + y - lane.offset)
    }

    /// The card that should follow. A filter or Show more can hide cards, so the end of what
    /// is visible is not always the end of the lane.
    private func neighbour(after place: Target, moving ticket: Ticket) -> String? {
        let shown = visible(place.status).filter { $0 !== ticket }
        if place.index < shown.count { return shown[place.index].id }
        let all = factory.lane(place.status).filter { $0 !== ticket }
        guard let last = shown.last, let at = all.firstIndex(where: { $0 === last }) else { return all.first?.id }
        return at + 1 < all.count ? all[at + 1].id : nil
    }
}

/// The card in the user's hand, above everything else in the window.
struct FloatingCard: View {
    @Environment(CardDrag.self) private var drag

    var body: some View {
        if let ticket = drag.floating {
            CardFace(ticket: ticket)
                .overlay(alignment: .bottomTrailing) { Seat(ticket: ticket) }
                .frame(width: drag.size.width)
                .fixedSize(horizontal: false, vertical: true)
                .shadow(color: .black.opacity(drag.isLifted ? 0.5 : 0), radius: 18, y: 12)
                .scaleEffect(drag.isLifted ? 1.03 : 1)
                .rotationEffect(.degrees(drag.tilt))
                .offset(x: drag.origin.x, y: drag.origin.y)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}
