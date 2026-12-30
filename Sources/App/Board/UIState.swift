import Observation
import SwiftUI

/// What the window is showing. Nothing here is saved, and nothing here is about the work itself.
@Observable final class UIState {
    enum Page: Hashable { case board, activity }

    enum Sheet: Identifiable, Hashable {
        case newTicket
        /// nil makes a new agent.
        case agent(String?)
        /// Asks whether to merge this ticket.
        case merge(String)
        /// What a ticket has changed.
        case change(String)
        /// One that is off the board, to look at.
        case closed(String)
        var id: Self { self }
    }

    enum Confirmation: Identifiable, Hashable {
        case deleteTicket(String)
        var id: Self { self }
    }

    var page = Page.board
    var openTicketID: String?
    var sheet: Sheet?
    var confirmation: Confirmation?
    /// Filters the board.
    var query = ""
    var isJumping = false
    /// Goes up when the search field should take the keyboard.
    var searchRequests = 0
    /// The ticket whose panel should take the keyboard for an answer.
    var ticketToAnswer: String?
    /// The card with the keyboard, so the menu commands know what they act on.
    var focusedCardID: String?
    /// A card that should get the keyboard as soon as its lane has drawn it.
    var cardToFocus: String?

    /// nil follows the window: names when there is room, a narrow rail when there is not.
    var sidebarChoice: Bool?
    var hasRoomForSidebar = true
    var isSidebarOpen: Bool { sidebarChoice ?? hasRoomForSidebar }

    /// Something is in front of the board, so nothing behind it should answer to the keyboard.
    var isCovered: Bool { sheet != nil || confirmation != nil || isJumping }

    /// How much of Merged is drawn.
    var mergedLimit = 30

    func toggleSidebar() { sidebarChoice = !isSidebarOpen }

    /// Leads to what waits for the user, one after the other.
    func showNext(of waiting: [Ticket]) {
        let place = waiting.firstIndex { $0.id == openTicketID }.map { ($0 + 1) % waiting.count } ?? 0
        if waiting.indices.contains(place) { openTicketID = waiting[place].id }
    }

    /// Every way of moving a card by hand ends here. Merged is a question and not a move, and a card that
    /// cannot go somewhere stays where it is.
    func move(_ ticket: Ticket, to status: TicketStatus, before: String? = nil, in factory: Factory) {
        if status == .merged, ticket.status != .merged { askToMerge(ticket) } else { factory.move(ticket.id, to: status, before: before) }
    }

    /// Opens the dialog and does nothing else.
    func askToMerge(_ ticket: Ticket) {
        if ticket.status == .review { sheet = .merge(ticket.id) }
    }

    /// Moving with buttons and menus puts the card on top, where it can be seen arriving.
    func moveToTop(_ ticket: Ticket, _ status: TicketStatus, in factory: Factory) {
        move(ticket, to: status, before: factory.lane(status).first { $0.id != ticket.id }?.id, in: factory)
    }

    func search() {
        page = .board
        searchRequests += 1
    }
}

extension UIState {
    /// One step inside a lane, or to the top of the next one.
    func step(_ ticket: Ticket, _ direction: MoveCommandDirection, in factory: Factory) {
        let lanes = TicketStatus.allCases
        let ids = factory.lane(ticket.status).map(\.id)
        guard let row = ids.firstIndex(of: ticket.id), let column = lanes.firstIndex(of: ticket.status) else { return }
        switch direction {
        case .up where row > 0:
            factory.move(ticket.id, to: ticket.status, before: ids[row - 1])
        case .down where row < ids.count - 1:
            factory.move(ticket.id, to: ticket.status, before: row + 2 < ids.count ? ids[row + 2] : nil)
        case .left where column > 0:
            moveToTop(ticket, lanes[column - 1], in: factory)
        case .right where column < lanes.count - 1:
            moveToTop(ticket, lanes[column + 1], in: factory)
        default:
            break
        }
    }
}

extension Factory {
    /// Whether the user could take the card there by hand. For Merged that means that the dialog would open.
    func canGo(_ ticket: Ticket, to status: TicketStatus) -> Bool {
        guard ticket.status != status else { return false }
        return status == .merged ? ticket.status == .review && !merging.contains(ticket.id) : refusal(ticket.id, to: status) == nil
    }

    /// Somebody is on it, or on the way. After a review it can be queued with the reviewer still next to it.
    func hasRun(_ ticket: Ticket) -> Bool { ticket.stage == .fetching || ticket.stage?.isRunning == true }

    func canCompact(_ ticket: Ticket) -> Bool {
        ticket.stage?.isRunning == true && ticket.context.map { !$0.isCompacting && $0.used > 0 } == true
    }
}
