import AppKit
import SwiftUI

/// The part of a card that waits for an answer: what the agent asks, and the buttons for it.
///
/// Its height is worked out from the words alone, because the lanes place cards without drawing them first.
struct CardAsk: View {
    private static let line: CGFloat = 15
    private static let codeLine: CGFloat = 14
    private static let codeInset: CGFloat = 8
    private static let gap: CGFloat = 6
    /// Beside the agent, who sits in the corner below.
    private static let buttons: CGFloat = 50
    private static let mostLines = 4

    let ticket: Ticket
    let question: Question
    let width: CGFloat
    @Environment(Factory.self) private var factory: Factory?
    @Environment(UIState.self) private var ui: UIState?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            (Text("Needs you. ").fontWeight(.semibold) + Text(question.text))
                .font(Theme.text(12))
                .foregroundStyle(Theme.warn)
                .lineLimit(Self.mostLines)
                .frame(height: CGFloat(Self.lines(of: question, width)) * Self.line, alignment: .topLeading)
                .help(question.text)
            if let permission = question.permission { code(permission.subject) }
            actions.padding(.top, Self.gap).frame(height: Self.gap + Self.buttons, alignment: .top)
        }
        .padding(.top, 2)
    }

    private func code(_ subject: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(Self.shown(subject, width).enumerated()), id: \.offset) { _, line in
                Text(verbatim: line).lineLimit(1).frame(height: Self.codeLine)
            }
        }
        .font(Theme.mono(11))
        .foregroundStyle(Theme.ink)
        .padding(.horizontal, Self.codeInset).padding(.vertical, 5)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.floor, in: RoundedRectangle(cornerRadius: 6))
        .padding(.top, Self.gap)
    }

    @ViewBuilder private var actions: some View {
        let room = width - Seat.side
        if let permission = question.permission {
            // Nobody should allow what they cannot read to the end
            if Self.fits(permission.subject, width) {
                let layout = room >= 160 ? AnyLayout(HStackLayout(spacing: 6)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                layout {
                    SafeButton(name: "Allow", tone: .primary, height: 23, subject: ticket.id + permission.subject) { answer(isAllowed: true) }
                    SafeButton(name: "Don't allow", height: 23, subject: ticket.id + permission.subject) { answer(isAllowed: false) }
                }
            } else {
                Button("Read it all") { ui?.openTicketID = ticket.id }.buttonStyle(SoftButton(tone: .warn, height: 24)).focusable(false)
            }
        } else if question.options.isEmpty {
            Button("Answer", action: write).buttonStyle(SoftButton(tone: .warn, height: 24)).focusable(false)
        } else {
            Menu {
                ForEach(question.options, id: \.self) { option in Button(option) { answer(option) } }
                Divider()
                Button("Write an answer", action: write)
            } label: {
                HStack(spacing: 5) {
                    Text("Answer")
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
                }
                .modifier(SoftFace(tone: .warn, height: 24, isHovered: false, isPressed: false))
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .focusable(false)
        }
    }

    // The agent may have moved on to another question by now
    private func answer(_ words: String) { if ticket.question == question { factory?.answer(ticket.id, words) } }
    private func answer(isAllowed: Bool) { if ticket.question == question { factory?.answer(ticket.id, isAllowed: isAllowed) } }

    private func write() {
        ui?.openTicketID = ticket.id
        ui?.ticketToAnswer = ticket.id
    }

    // MARK: Measuring

    /// Also what the lane reckons with.
    static func height(of question: Question, width: CGFloat) -> CGFloat {
        let code = question.permission.map { gap + 10 + CGFloat(shown($0.subject, width).count) * codeLine } ?? 0
        return 2 + CGFloat(lines(of: question, width)) * line + code + gap + buttons
    }

    private static var counted: [String: Int] = [:]
    private static let font = Theme.nsText(12), bold = Theme.nsText(12, .semibold)

    private static func lines(of question: Question, _ width: CGFloat) -> Int {
        let key = "\(Int(width)) \(question.text)"
        if let known = counted[key] { return known }
        if counted.count > 500 { counted.removeAll() }
        let text = NSMutableAttributedString(string: "Needs you. ", attributes: [.font: bold])
        text.append(NSAttributedString(string: question.text, attributes: [.font: font]))
        // A point narrower than it is, so a line that only just fits never needs one more on the card
        let box = text.boundingRect(with: CGSize(width: width - 1, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        let count = min(mostLines, max(1, Int((box.height / line).rounded())))
        counted[key] = count
        return count
    }

    private static let digit = ("0" as NSString).size(withAttributes: [.font: Theme.nsMono(11)]).width

    /// Broken here and not by the text system, so that it is known in advance what is in each line. Between words where
    /// that works. Nothing is left out. nil for signs that may be wider than others.
    private static func broken(_ subject: String, _ width: CGFloat) -> [String]? {
        guard subject.unicodeScalars.allSatisfy({ $0 == "\n" || (32...126).contains($0.value) }) else { return nil }
        let most = max(8, Int((width - 2 * codeInset) / digit))
        return subject.split(separator: "\n", omittingEmptySubsequences: false).flatMap { line -> [String] in
            var rest = line, parts: [String] = []
            repeat {
                var part = rest.prefix(most)
                if part.count < rest.count, rest[part.endIndex] != " ", let space = part.lastIndex(of: " "), space > part.startIndex {
                    part = rest[...space]
                }
                parts.append(String(part))
                rest = rest[part.endIndex...]
            } while !rest.isEmpty
            return parts
        }
    }

    static func fits(_ subject: String, _ width: CGFloat) -> Bool { broken(subject, width).map { $0.count <= mostLines } ?? false }

    private static func shown(_ subject: String, _ width: CGFloat) -> [String] {
        let lines = broken(subject, width) ?? subject.split(separator: "\n").map(String.init)
        return Array(lines.prefix(mostLines))
    }
}

/// As high as the question needs at the width it is given.
struct AskSpace: Layout {
    let question: Question

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 220
        // SwiftUI does not promise it, but layout is always on the main thread here
        return CGSize(width: width, height: MainActor.assumeIsolated { CardAsk.height(of: question, width: width) })
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for view in subviews { view.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size)) }
    }
}
