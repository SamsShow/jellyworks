import AppKit
import Observation
import SwiftUI

// How the board, the characters and the flight stage meet without knowing about each other.

// MARK: - Spots: places on screen that something can fly to

enum Spot: Hashable {
    /// The jelly's box in the sidebar, by agent id.
    case home(String)
    /// The jelly's box on a card, by ticket id. Present on every card.
    case seat(String)
    /// The whole card, by ticket id.
    case card(String)
    /// The visible part of a lane.
    case lane(TicketStatus)
}

/// Finds a spot's rectangle at the moment it is asked for, so nothing is published while scrolling.
final class Spots {
    static let shared = Spots()
    private struct Weak { weak var view: NSView? }
    /// Newest last. SwiftUI may keep an old view next to the new one for a moment, so a spot can have two.
    private var views: [Spot: [Weak]] = [:]

    func register(_ view: NSView, as spot: Spot) {
        forget(view, as: spot)
        views[spot, default: []].append(Weak(view: view))
    }

    func forget(_ view: NSView, as spot: Spot) {
        views[spot]?.removeAll { $0.view == nil || $0.view === view }
        if views[spot]?.isEmpty == true { views[spot] = nil }
    }

    /// nil when the spot is not in the window right now, for example a card scrolled far away.
    /// `fits` tells a card in its new lane from the one that is on its way out of the old lane.
    func rect(_ spot: Spot, in target: NSView, where fits: (CGRect) -> Bool = { _ in true }) -> CGRect? {
        for view in (views[spot] ?? []).reversed().compactMap(\.view) where view.window != nil && view.window === target.window {
            let rect = view.convert(view.bounds, to: target)
            if !rect.isEmpty, fits(rect) { return rect }
        }
        return nil
    }
}

private struct SpotProbe: NSViewRepresentable {
    let spot: Spot

    final class Probe: NSView {
        var spot: Spot?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        if let old = view.spot, old != spot { Spots.shared.forget(view, as: old) }
        view.spot = spot
        Spots.shared.register(view, as: spot)
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        if let spot = view.spot { Spots.shared.forget(view, as: spot) }
    }
}

extension View {
    func spot(_ spot: Spot) -> some View { background(SpotProbe(spot: spot)) }
}

// MARK: - Whereabouts: where each jelly is drawn right now

enum Place: Equatable {
    case home
    case seat(String)
    /// In the flight overlay. The board draws nothing for this agent.
    case air
}

/// Written by the flight stage, read by the board. One observable object per agent and per
/// card, so a landing redraws only what it touches.
final class Whereabouts {
    static let shared = Whereabouts()

    @Observable final class AgentSpot { var place: Place = .home }
    @Observable final class CardState {
        /// Agents sitting on this card. Two for a moment when one takes over from another.
        var seated: [String] = []
        /// The card is in the overlay. The real one keeps its space but is invisible.
        var isCarried = false
        /// Goes up by one each time the card lands, to trigger its bounce.
        var landings = 0
    }

    private var agents: [String: AgentSpot] = [:]
    private var cards: [String: CardState] = [:]

    func agent(_ id: String) -> AgentSpot {
        if let spot = agents[id] { return spot }
        let spot = AgentSpot()
        agents[id] = spot
        return spot
    }

    func card(_ id: String) -> CardState {
        if let card = cards[id] { return card }
        let card = CardState()
        cards[id] = card
        return card
    }

    func move(_ agentID: String, to place: Place) {
        let spot = agent(agentID)
        guard spot.place != place else { return }
        if case .seat(let old) = spot.place { card(old).seated.removeAll { $0 == agentID } }
        if case .seat(let new) = place { card(new).seated.append(agentID) }
        spot.place = place
    }

    func forget(agent id: String) {
        move(id, to: .home)
        agents[id] = nil
    }

    func forget(card id: String) { cards[id] = nil }

    /// For another project. Its crew can have the same ids, and nobody of the old one is still out.
    func startOver() {
        agents.removeAll()
        cards.removeAll()
    }
}

// MARK: - Characters

enum JellyMood: Equatable, CaseIterable {
    case idle        // awake, blinking, looking around
    case sleepy      // eyes closed, slow breathing, a drifting z
    case happy       // arched closed eyes, used in flight
    case focused     // eyes down on the work
    case curious     // one eye bigger, for reviewers
    case worried     // waiting on the user, with a small "?" bubble
    case celebrate   // arms up, hop
}

enum JellyProp: Equatable, CaseIterable { case none, laptop, magnifier, wrench, pencil, clipboard, flag }

extension Stage {
    /// What a seated jelly looks like at this point of a run.
    var pose: (mood: JellyMood, prop: JellyProp) {
        switch self {
        case .queued, .fetching, .checks: (.idle, .none)
        case .planning: (.focused, .clipboard)
        case .editing: (.focused, .laptop)
        case .testing: (.focused, .wrench)
        case .openingPR: (.happy, .pencil)
        case .reviewing: (.curious, .magnifier)
        case .approved: (.celebrate, .flag)
        case .waiting: (.worried, .none)
        }
    }
}
