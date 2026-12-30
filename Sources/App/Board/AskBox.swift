import SwiftUI

/// The agent asked something. Comes first in the panel, because nothing else moves until it is answered.
struct QuestionBox: View {
    let ticket: Ticket
    let question: Question
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        WaitBox(title: "\(asker) needs you", tone: Theme.warn, back: Theme.warnBack) {
            Text(question.text).font(Theme.text(15, .medium)).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            if let permission = question.permission {
                CodeBox(text: permission.subject)
                HStack(spacing: 8) {
                    SafeButton(name: "Allow", tone: .primary, height: 30, subject: ticket.id + permission.subject) { answer(isAllowed: true) }
                    SafeButton(name: "Don't allow", height: 30, subject: ticket.id + permission.subject) { answer(isAllowed: false) }
                }
                if question.text == PermissionPolicy.commandQuestion, factory.project.approvesCommands != true {
                    Text("Asked too often? Settings has \"Approve commands by itself\" for this project.").font(Theme.text(12)).foregroundStyle(Theme.ink3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else if !question.options.isEmpty {
                ChipFlow(spacing: 6) {
                    ForEach(question.options, id: \.self) { option in
                        Button(option) { answer(option) }.buttonStyle(SoftButton(tone: .primary))
                    }
                }
            }
            HStack(alignment: .bottom, spacing: 6) {
                InputField(name: "Your own answer", placeholder: placeholder, text: $text, lines: 1...5)
                    .focused($isFocused)
                    .onSubmit(send)
                Button("Send", action: send).buttonStyle(SoftButton(height: 30)).disabled(text.trimmed.isEmpty)
            }
        }
        .accessibilityLabel("Question from \(asker)")
        .onChange(of: ui.ticketToAnswer, initial: true) { _, id in
            guard id == ticket.id else { return }
            isFocused = true
            ui.ticketToAnswer = nil
        }
    }

    private var asker: String {
        factory.agents.first { $0.ticketID == ticket.id && $0.status == .waiting }?.name ?? "Your agent"
    }

    private var placeholder: String {
        question.permission != nil ? "Or say no, and what to do instead" : question.options.isEmpty ? "Type your answer" : "Or type your own answer"
    }

    private func send() { if !text.trimmed.isEmpty { answer(text.trimmed) } }

    /// The box may still be on screen when the agent has moved on to another question.
    private func answer(_ words: String) { if ticket.question == question { factory.answer(ticket.id, words) } }
    private func answer(isAllowed: Bool) { if ticket.question == question { factory.answer(ticket.id, isAllowed: isAllowed) } }
}

/// Nobody goes on with this ticket until the user has decided something.
struct NeedBox: View {
    let ticket: Ticket
    let need: Need
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        let base = factory.project.baseBranch
        let isReady = need == .merge
        // The card's line knows more about a pull request than the need does
        let title = isReady ? ticket.statusLine ?? need.title(base: base) : isAboutBase ? OpenBaseWords.title(base) : need.title(base: base)
        WaitBox(title: title, tone: isReady ? Theme.good : Theme.warn, back: isReady ? Theme.goodBack : Theme.warnBack) {
            Text(isAboutBase ? OpenBaseWords.reason(base) : need.reason(base: base).trimmed).font(Theme.text(13)).foregroundStyle(Theme.ink).lineSpacing(1)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            switch need {
            case .checkFails(let output), .checkIsBroken(let output): if !output.trimmed.isEmpty { CodeBox(text: output.trimmed, height: 180) }
            case .startsOnServer(let files): CodeBox(text: files.joined(separator: "\n"), height: 140)
            default: EmptyView()
            }
            ChipFlow(spacing: 8) { actions }
        }
    }

    /// The question is about the project on GitHub and not about this change.
    private var isAboutBase: Bool { factory.flow(ticket).asksAboutBase == true }

    @ViewBuilder private var actions: some View {
        let canUpdate = factory.canBringUpToDate(ticket)
        if need == .merge { merge(.primary) }
        if need.isRefusal {
            if let request = ticket.pullRequest { Button("Open it on GitHub") { Finder.openPage(request.url) }.buttonStyle(SoftButton(tone: .primary)) }
            merge(ticket.pullRequest == nil ? .primary : .normal)
        }
        if case .startsOnServer = need {
            if isAboutBase { Button("I protected it, look again") { factory.lookAtBaseAgain(ticket.id) }.buttonStyle(SoftButton(tone: .primary)) }
            // A yes that counts: what it pushes can run with rights of its own
            SafeButton(name: isAboutBase ? "Go on without protection" : "Open the pull request", tone: isAboutBase ? .normal : .primary,
                       subject: "\(ticket.id) \(isAboutBase ? "base" : factory.flow(ticket).askedMark ?? "")") { factory.publishAnyway(ticket.id) }
        }
        if case .checkIsBroken = need {
            Button("Let the agent fix it") { factory.letAgentFixCheck(ticket.id) }.buttonStyle(SoftButton())
                .help("For a ticket that is about just this. The agent gets the output")
        }
        if factory.canSkipCheck(ticket) {
            Button("Go on without the check") { factory.skipCheck(ticket.id) }.buttonStyle(SoftButton())
                .help("For this ticket only. You are told again before you merge")
        }
        if canUpdate {
            Button("Bring it up to date") { factory.bringUpToDate(ticket.id) }.buttonStyle(SoftButton(tone: need == .merge || need.isRefusal ? .normal : .primary))
                .help("Merges the newest \(factory.project.baseBranch) into this ticket's branch")
        }
        if factory.canStart(ticket) {
            Button(need.startName) { factory.start(ticket.id) }.buttonStyle(SoftButton(tone: .primary))
        }
        if factory.canApprove(ticket) { merge(.normal) }
        if need == .closed || need == .conflict {
            Button("Ask GitHub again") { factory.checkGitHub() }.buttonStyle(SoftButton())
        }
        if factory.canClose(ticket) {
            Button("Done, close it") { factory.closeTicket(ticket.id) }.buttonStyle(SoftButton())
                .help("Takes it off the board. You can still find it with Jump to")
        }
        if ticket.additions + ticket.deletions > 0, ticket.place != nil {
            Button("Show the change") { ui.sheet = .change(ticket.id) }.buttonStyle(SoftButton())
        }
    }

    private func merge(_ tone: SoftButton.Tone) -> some View {
        Button { ui.askToMerge(ticket) } label: { Label("Approve and merge", systemImage: "checkmark") }.buttonStyle(SoftButton(tone: tone))
    }
}

/// The frame around whatever waits for the user.
private struct WaitBox<Content: View>: View {
    let title: String
    let tone: Color
    let back: Color
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.text(13, .semibold)).foregroundStyle(tone).fixedSize(horizontal: false, vertical: true).padding(.bottom, -4)
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(back, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(tone.opacity(0.5)))
        .accessibilityElement(children: .contain)
    }
}

/// A command, an address or output, exactly as it is. Without a height it shows all of it, however long.
struct CodeBox: View {
    let text: String
    var height: CGFloat?

    var body: some View {
        Group {
            if let height, text.count(where: \.isNewline) > 9 {
                ScrollView { words }.defaultScrollAnchor(.bottom).frame(height: height)
            } else {
                words
            }
        }
        .background(Theme.floor, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
    }

    private var words: some View {
        Text(verbatim: text).font(Theme.mono(12)).foregroundStyle(Theme.ink).textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 10).padding(.vertical, 8)
    }
}

/// The plan's limit is reached, so this ticket stands still although nothing is wrong with it.
struct LimitNote: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        if factory.isLimited, let until = factory.limitedUntil, factory.need(of: ticket) == nil, [.queued, .checks].contains(ticket.stage) {
            HStack(spacing: 10) {
                Image(systemName: "hourglass").font(.system(size: 13)).foregroundStyle(Theme.warn)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Your Claude plan's limit is reached").font(Theme.text(13, .medium)).foregroundStyle(Theme.ink)
                    Text("Work goes on by itself \(Words.moment(until, now: Date())).").font(Theme.text(12)).foregroundStyle(Theme.ink2)
                }
                Spacer(minLength: 0)
                if factory.canStart(ticket) { Button("Try now") { factory.start(ticket.id) }.buttonStyle(SoftButton()) }
            }
            .padding(12)
            .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

/// Words for whoever works on this. A running worker hears them at its next step. Otherwise they send the ticket back.
struct TalkBox: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @State private var text = ""

    var body: some View {
        if isOpen {
            let worker = listener
            Labeled(worker.map { "Tell \($0.name) something" } ?? "Send it back with notes") {
                HStack(alignment: .bottom, spacing: 6) {
                    InputField(name: worker == nil ? "Notes" : "Message", placeholder: worker == nil ? "What should be different?" : "Read at the next step",
                               text: $text, lines: 1...6)
                        .onSubmit(send)
                    Button(worker == nil ? "Send back" : "Send", action: send).buttonStyle(SoftButton(height: 30)).disabled(text.trimmed.isEmpty)
                }
            }
        }
    }

    /// A question has a field of its own, and a ticket nobody has worked on has its description.
    private var isOpen: Bool {
        ticket.status != .merged && ticket.question == nil && ticket.place != nil && ticket.stage != .fetching
            && factory.refusal(ticket.id, to: .working) == nil
    }

    private var listener: Agent? {
        guard ticket.status == .working, ticket.stage?.isRunning == true else { return nil }
        return factory.performer(of: ticket)
    }

    private func send() {
        guard !text.trimmed.isEmpty else { return }
        factory.sendBack(ticket.id, notes: text)
        text = ""
    }
}
