import SwiftUI

/// Slides over the right side of the board. The board stays usable next to it.
struct PanelHost: View {
    static let width: CGFloat = 420
    private static let shadeWidth: CGFloat = 40
    /// A still picture of a shadow. A real one would be blurred again whenever something in the panel moves.
    private static let shade = LinearGradient(
        stops: [0, 0.25, 0.5, 0.75, 1].map { .init(color: .black.opacity(0.34 * $0 * $0), location: $0) }, startPoint: .leading, endPoint: .trailing)
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        let ticket = ui.openTicketID.flatMap { factory.ticket($0) }
        ZStack(alignment: .trailing) {
            Color.clear.allowsHitTesting(false)
            if let ticket {
                // A new identity per ticket, so drafts and scrolling never leak from one to the next
                TicketPanel(ticket: ticket)
                    .id(ticket.id)
                    .frame(width: Self.width)
                    .background(Theme.lane)
                    .overlay(alignment: .leading) { Theme.line.frame(width: 1) }
                    .overlay(alignment: .leading) { Self.shade.frame(width: Self.shadeWidth).offset(x: -Self.shadeWidth).allowsHitTesting(false) }
                    .transition(.move(edge: .trailing))
            }
        }
        .clipped()
        .animation(Theme.appear, value: ticket == nil)
    }
}

struct TicketPanel: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @State private var position = ScrollPosition()
    @State private var isAtEnd = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Theme.line.frame(height: 1)
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    EditableText(name: "Title", placeholder: "Title", value: ticket.title, isRequired: true, font: Theme.text(17, .semibold), color: Theme.ink) { text in
                        factory.edit(ticket) { $0.title = text }
                    }
                    .padding(.bottom, -14)
                    // Above the description, which can be long
                    if ticket.stage == .waiting, let question = ticket.question {
                        // A new identity per question, so words meant for one never answer the next
                        QuestionBox(ticket: ticket, question: question).id([question.text, question.permission?.subject ?? ""]).padding(.top, 12)
                    } else if let need = factory.need(of: ticket) {
                        NeedBox(ticket: ticket, need: need).padding(.top, 12)
                    }
                    EditableText(name: "Description", placeholder: "Add a description", value: ticket.details, isLong: true, font: Theme.text(13), color: Theme.ink2) { text in
                        factory.edit(ticket) { $0.details = text }
                    }
                    LimitNote(ticket: ticket)
                    WorkStrip(ticket: ticket)
                    TalkBox(ticket: ticket)
                    SummarySection(ticket: ticket)
                    if ticket.status == .review, factory.need(of: ticket) == nil, ticket.place != nil, ticket.additions + ticket.deletions > 0 {
                        Button("Show the change") { ui.sheet = .change(ticket.id) }.buttonStyle(SoftButton())
                    }
                    PullRequestSection(ticket: ticket)
                    ClaudeSection(ticket: ticket)
                    Labeled("Labels") { LabelPicker(value: ticket.labels) { labels in factory.edit(ticket) { $0.labels = labels } } }
                    Labeled("Priority") { PriorityPicker(value: factory.binding(ticket, \.priority)) }
                    Labeled("Agent") {
                        let isLocked = !factory.canReassign(ticket)
                        AgentPicker(value: ticket.agentID, isLocked: isLocked) { id in factory.edit(ticket) { $0.agentID = id } }
                        if isLocked, ticket.status != .merged {
                            Text("Stays the same while the ticket is on the move.").font(Theme.text(11)).foregroundStyle(Theme.ink3)
                        }
                    }
                    WorkspaceSection(ticket: ticket)
                    Labeled("Activity") { Timeline(ticketID: ticket.id) { if isAtEnd { position.scrollTo(edge: .bottom) } } }
                }
                .padding(.horizontal, 18)
                .padding(.top, 14)
                .padding(.bottom, 24)
            }
            .scrollPosition($position)
            .scrollIndicators(.never)
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y > 0 && $0.contentSize.height - $0.visibleRect.maxY < 24 } action: { _, now in isAtEnd = now }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(ticket.key), \(ticket.title)")
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(ticket.key).font(Theme.mono(12)).foregroundStyle(Theme.ink2).textSelection(.enabled)
            Menu {
                StatusItems(ticket: ticket)
            } label: {
                HStack(spacing: 6) {
                    StatusGlyph(status: ticket.status, size: 13)
                    Text(ticket.status.name).font(Theme.text(12, .semibold)).foregroundStyle(Theme.ink)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.ink3)
                }
                .padding(.horizontal, 9)
                .frame(height: 26)
                .background(Theme.card, in: Capsule())
                .contentShape(Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Move this ticket")
            .accessibilityLabel("Status")
            .accessibilityValue(ticket.status.name)
            Spacer()
            IconButton(name: "Delete ticket", symbol: "trash") { ui.confirmation = .deleteTicket(ticket.id) }
            IconButton(name: "Close (Escape)", symbol: "xmark") { ui.openTicketID = nil }
        }
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .frame(height: 44)
    }
}

/// The lanes as menu items. Those the ticket cannot go to are grey, and Merged opens the question.
struct StatusItems: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        ForEach(TicketStatus.allCases, id: \.self) { status in
            Toggle(status.name, isOn: Binding { ticket.status == status } set: { _ in ui.moveToTop(ticket, status, in: factory) })
                .disabled(ticket.status != status && !factory.canGo(ticket, to: status))
        }
    }
}

extension Notification.Name {
    /// The app is about to quit. Whoever has unsaved text should save it now.
    static let saveDrafts = Notification.Name("saveDrafts")
}

/// Text that turns into its own editor. Saves when it loses the keyboard, goes away or the app quits. Escape puts it back.
struct EditableText: View {
    let name: String
    let placeholder: String
    let value: String
    var isRequired = false
    /// Return makes a new line. Otherwise it is the end of the edit.
    var isLong = false
    let font: Font
    let color: Color
    let onSave: (String) -> Void

    @State private var draft = ""
    @State private var isHovered = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(name, text: $draft, prompt: Text(verbatim: ""), axis: .vertical)
            .hint(placeholder, isShown: draft.isEmpty)
            .textFieldStyle(.plain)
            .font(font)
            .foregroundStyle(color)
            .focused($isFocused)
            .onSubmit { isFocused = false }
            .returnAddsLine(isLong)
            .onExitCommand {
                draft = value
                isFocused = false
            }
            .onChange(of: isFocused) { _, now in if !now { save() } }
            // Another ticket can take this one's place before the focus has had time to change
            .onDisappear(perform: save)
            .onReceive(NotificationCenter.default.publisher(for: .saveDrafts)) { _ in save() }
            .onChange(of: value, initial: true) { if !isFocused { draft = value } }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(isFocused || isHovered ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(isFocused ? Theme.color(.review) : .clear, lineWidth: 1.5))
            .padding(.horizontal, -7)
            .onHover { isHovered = $0 }
            .accessibilityLabel(name)
    }

    private func save() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if isRequired, text.isEmpty { draft = value } else if text != value { onSave(text) }
    }
}
