import Foundation

/// Something the user should hear about while looking at something else.
struct AttentionItem: Equatable {
    /// The ticket it is about. nil when it is about all of them.
    var ticketID: String?
    var title: String
    var words: String
    /// Stands for this very reason. The same one is said once.
    var mark: String
}

extension Factory {
    /// What waits for the user right now, and what keeps everybody from working.
    var attention: [AttentionItem] {
        var items = waitingForUser.map { ticket in
            let words = ticket.question?.text ?? ticket.statusLine ?? "It waits for you"
            let asked = ticket.question.map { "\($0.text) \($0.permission?.subject ?? "")" } ?? need(of: ticket)?.kind ?? ""
            return AttentionItem(ticketID: ticket.id, title: "\(ticket.key): \(ticket.title)", words: words, mark: "\(ticket.id) \(asked)")
        }
        if let trouble { items.append(AttentionItem(title: "Agents cannot work", words: trouble, mark: "trouble \(trouble)")) }
        if let until = limitedUntil, isLimited {
            items.append(AttentionItem(title: "Your Claude plan's limit is reached", words: "Work goes on by itself \(until.formatted(date: .omitted, time: .shortened)).", mark: "limit"))
        }
        return items
    }
}

private extension Need {
    /// Without the words in it, which can change while the reason stays.
    var kind: String { String("\(self)".prefix { $0 != "(" }) }
}

/// Remembers what the user has been told, so that each thing is said once and again only when it comes back.
struct AttentionLog {
    private var known: Set<String>

    /// Whatever is there when a board opens is in plain sight.
    init(_ items: [AttentionItem]) { known = Set(items.map(\.mark)) }

    mutating func news(in items: [AttentionItem]) -> [AttentionItem] {
        let fresh = items.filter { !known.contains($0.mark) }
        known = Set(items.map(\.mark))
        return fresh
    }
}
