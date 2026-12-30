import SwiftUI

/// The frame every sheet shares: a title, a scrolling middle and buttons that stay in reach.
struct SheetFrame<Content: View, Actions: View>: View {
    let title: String
    let width: CGFloat
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title).font(Theme.text(17, .bold)).foregroundStyle(Theme.ink).padding(.bottom, 16).accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 14) { content }
            HStack(spacing: 8) { actions }.padding(.top, 20)
        }
        .padding(22)
        .frame(width: width)
        .background(Theme.lane)
        .preferredColorScheme(.dark)
    }
}

struct NewTicketSheet: View {
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var details = ""
    @State private var labels: [TicketLabel] = [.feature]
    @State private var priority = Priority.medium
    @State private var agentID: String?
    @State private var brain = BrainOverride()
    @FocusState private var isTitleFocused: Bool

    var body: some View {
        SheetFrame(title: "New ticket", width: 520) {
            InputField(name: "Title", placeholder: "What needs doing?", text: $title)
                .focused($isTitleFocused)
                .onSubmit { create(starting: false) }
            InputField(name: "Description", placeholder: "What the agent should know, and when it is done", text: $details, lines: 3...6)
            Labeled("Labels") { LabelPicker(value: labels) { labels = $0 } }
            Labeled("Priority") { PriorityPicker(value: $priority) }
            Labeled("Agent") { AgentPicker(value: agentID) { agentID = $0 } }
            BrainPickers(brain: $brain, inherited: factory.inherited(from: agentID))
        } actions: {
            Button("Cancel") { dismiss() }.buttonStyle(SoftButton(tone: .plain)).keyboardShortcut(.cancelAction)
            Spacer()
            Button("Create") { create(starting: false) }.buttonStyle(SoftButton()).disabled(trimmed.isEmpty)
            Button { create(starting: true) } label: {
                HStack(spacing: 7) {
                    Text("Create and start")
                    Text("\u{2318}\u{21A9}").font(Theme.text(11)).opacity(0.6)
                }
            }
            .buttonStyle(SoftButton(tone: .primary))
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(trimmed.isEmpty)
        }
        .onAppear { isTitleFocused = true }
    }

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func create(starting: Bool) {
        guard !trimmed.isEmpty else { return }
        let text = details.trimmingCharacters(in: .whitespacesAndNewlines)
        let ticket = factory.createTicket(title: trimmed, details: text, labels: labels, priority: priority, agentID: agentID, brain: brain)
        if starting { factory.start(ticket.id, with: agentID) }
        ui.query = ""
        dismiss()
    }
}
