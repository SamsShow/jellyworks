import Observation

/// The four lanes. The order of a lane is the order of its array.
final class Board {
    @Observable fileprivate final class Lane { var tickets: [Ticket] = [] }
    @Observable fileprivate final class Directory { var tickets: [String: Ticket] = [:] }

    private let lanes = Dictionary(uniqueKeysWithValues: TicketStatus.allCases.map { ($0, Lane()) })
    private let directory = Directory()

    /// Observed per lane, so a change in one does not redraw the others.
    subscript(status: TicketStatus) -> [Ticket] { lanes[status]!.tickets }

    func ticket(_ id: String) -> Ticket? { directory.tickets[id] }

    /// The place of `before`, or the end when it is not in the lane.
    func index(of before: String?, in status: TicketStatus) -> Int {
        let tickets = self[status]
        return tickets.firstIndex { $0.id == before } ?? tickets.count
    }

    func insert(_ ticket: Ticket, at index: Int) {
        directory.tickets[ticket.id] = ticket
        lanes[ticket.status]!.tickets.insert(ticket, at: index)
    }

    func remove(_ ticket: Ticket) {
        directory.tickets[ticket.id] = nil
        lanes[ticket.status]!.tickets.removeAll { $0 === ticket }
    }

    func transfer(_ ticket: Ticket, to status: TicketStatus, at index: Int) {
        lanes[ticket.status]!.tickets.removeAll { $0 === ticket }
        ticket.status = status
        lanes[status]!.tickets.insert(ticket, at: index)
    }

    /// Written in one go, so the lane never shows a gap in between.
    func reorder(_ ticket: Ticket, before: String?) {
        guard before != ticket.id else { return }
        var tickets = self[ticket.status].filter { $0 !== ticket }
        tickets.insert(ticket, at: tickets.firstIndex { $0.id == before } ?? tickets.count)
        lanes[ticket.status]!.tickets = tickets
    }

    /// Takes the oldest merged tickets off the board and returns them.
    func trimMerged(to limit: Int) -> [Ticket] {
        let old = Array(self[.merged].dropFirst(limit))
        guard !old.isEmpty else { return [] }
        lanes[.merged]!.tickets.removeLast(old.count)
        for ticket in old { directory.tickets[ticket.id] = nil }
        return old
    }

    func replaceAll(_ tickets: [TicketStatus: [Ticket]]) {
        for (status, lane) in lanes { lane.tickets = tickets[status] ?? [] }
        directory.tickets = Dictionary(uniqueKeysWithValues: tickets.values.joined().map { ($0.id, $0) })
    }
}
