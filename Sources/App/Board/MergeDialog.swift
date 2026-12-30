import SwiftUI

/// The only place where anything gets merged, and only by the one button in it.
///
/// Dragging a card to Merged, Approve and merge, and the shortcut all open this and do nothing else. A ticket
/// nobody has approved can be approved here first. That opens its pull request, and then this asks again.
struct MergeDialog: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @Environment(Lobby.self) private var lobby
    @Environment(\.dismiss) private var dismiss
    @State private var method = MergeMethod.squash
    @State private var showsChange = false

    var body: some View {
        let request = factory.mergeRequest(for: ticket.id)
        SheetFrame(title: request.map { "Merge into \($0.base)?" } ?? "Not ready to merge", width: showsChange ? 780 : 500) {
            subject
            if let request {
                facts(request)
                warnings(request)
                Labeled("How") {
                    Segmented("How to merge", MergeMethod.allCases, $method, fills: true, title: \.name)
                    Text(method.about).font(Theme.text(12)).foregroundStyle(Theme.ink3)
                }
            } else {
                obstacle
            }
            if showsChange {
                if let request, request.head != factory.flow(ticket).head {
                    Text("Commits that are only on GitHub are not in here.").font(Theme.text(12)).foregroundStyle(Theme.warn)
                }
                ChangeView(ticket: ticket, height: 280)
            }
        } actions: {
            if ticket.place != nil, ticket.additions + ticket.deletions > 0 {
                Button(showsChange ? "Hide the change" : "Show the change") { showsChange.toggle() }.buttonStyle(SoftButton(tone: .plain, height: 30))
            }
            Spacer()
            Button(request == nil && !factory.canApprove(ticket) ? "Close" : "Cancel") { dismiss() }
                .buttonStyle(SoftButton(tone: .plain, height: 30)).keyboardShortcut(.cancelAction)
            if let request {
                // No key presses this, and it starts over when anything it says yes to changes
                SafeButton(name: method.action, symbol: "arrow.triangle.merge", tone: .primary, height: 30, subject: Self.identity(of: request)) {
                    lobby.remember(method, for: factory.project)
                    factory.merge(with: MergeDesk.userSaidYes(to: request, method: method))
                    dismiss()
                }
            } else if factory.canApprove(ticket) {
                SafeButton(name: "Approve it", symbol: "checkmark", tone: .primary, height: 30, subject: ticket.id) { factory.approve(ticket.id) }
            }
        }
        .onAppear { method = lobby.method(for: factory.project) }
        // What GitHub said last can be a minute old
        .task { factory.checkGitHub() }
    }

    /// What the user looks at when saying yes. Not how it is merged, because that is chosen right here.
    private static func identity(of request: MergeRequest) -> String {
        [request.ticketID, request.branch, request.base, request.head, "\(request.pullRequest?.number ?? 0)", "\(request.pullRequest?.checks.rawValue ?? "")",
         "\(request.pullRequest?.isMergeable == false)", request.pullRequest?.decision ?? "", "\(request.pullRequest?.isDraft == true)"].joined(separator: "\n")
    }

    private var subject: some View {
        HStack(spacing: 12) {
            if let worker = ticket.agentID.flatMap({ factory.agent($0) }) { JellyView(look: worker.look, mood: .idle, size: 48, seed: "merge") }
            VStack(alignment: .leading, spacing: 2) {
                Text(ticket.title).font(Theme.text(14, .semibold)).foregroundStyle(Theme.ink).lineLimit(2)
                Text(ticket.key).font(Theme.mono(11)).foregroundStyle(Theme.ink3)
            }
            Spacer(minLength: 0)
        }
        .padding(.top, -4)
    }

    private func facts(_ request: MergeRequest) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let pull = request.pullRequest {
                row("Pull request") {
                    Button { Finder.openPage(pull.url) } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: "#\(pull.number)").fontWeight(.semibold)
                            Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                        }
                        .foregroundStyle(Theme.color(.review)).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(pull.url.absoluteString)
                }
            } else {
                row("Where") { Text("On this Mac. There is no GitHub for this project.") }
            }
            row("Branch") { Text(request.branch).font(Theme.mono(12)).lineLimit(1).truncationMode(.middle).help(request.branch) }
            row("Into") { Text(request.base).font(Theme.mono(12)).fontWeight(.semibold) }
            row("Commit") { Text(request.head.prefix(10)).font(Theme.mono(12)) }
            row("Size") { size(request.size) }
            if let pull = request.pullRequest {
                row("Checks") { CheckLine(checks: pull.checks) }
                row("Conflicts") {
                    switch pull.isMergeable {
                    case true: FactLine(symbol: "checkmark.circle.fill", text: "None", color: Theme.good)
                    case false: FactLine(symbol: "exclamationmark.triangle.fill", text: "Conflicts with \(request.base)", color: Theme.bad)
                    default: FactLine(symbol: "clock.fill", text: "GitHub is still working it out", color: Theme.ink2)
                    }
                }
                if let decision = pull.decisionName { row("Review") { Text(decision) } }
            }
        }
        .padding(.vertical, 6)
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private func row(_ name: String, @ViewBuilder value: () -> some View) -> some View {
        HStack(spacing: 10) {
            Text(name).foregroundStyle(Theme.ink3).frame(width: 92, alignment: .leading)
            value().foregroundStyle(Theme.ink)
            Spacer(minLength: 0)
        }
        .font(Theme.text(12.5))
        .padding(.horizontal, 14)
        .frame(height: 26)
        .accessibilityElement(children: .combine)
    }

    private func size(_ size: DiffSize) -> some View {
        HStack(spacing: 8) {
            Text(size.files.of("file"))
            Text(verbatim: "+\(size.additions)").font(Theme.mono(12)).foregroundStyle(Theme.good)
            Text(verbatim: "\u{2212}\(size.deletions)").font(Theme.mono(12)).foregroundStyle(Theme.bad)
        }
    }

    @ViewBuilder private func warnings(_ request: MergeRequest) -> some View {
        let words = factory.warnings(for: request)
        if !words.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(words, id: \.self) { text in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 11))
                        Text(text).font(Theme.text(12.5, .medium)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .foregroundStyle(Theme.warn)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.warnBack, in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private var obstacle: some View {
        let isBusy = factory.need(of: ticket) == nil && !factory.canApprove(ticket) && ticket.status == .review
        return HStack(spacing: 10) {
            if isBusy { DotMatrix(isMoving: true) }
            VStack(alignment: .leading, spacing: 3) {
                Text(factory.mergeRefusal(for: ticket.id) ?? "").font(Theme.text(13, .medium)).foregroundStyle(Theme.ink)
                Text(advice(isBusy)).font(Theme.text(12.5)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    private func advice(_ isBusy: Bool) -> String {
        if factory.canApprove(ticket) {
            let next = factory.project.gitHub == nil ? "" : " Its pull request is opened then."
            return "You can approve it yourself instead of a reviewer.\(next) Merging is a question of its own after that."
        }
        return isBusy ? "This asks you as soon as it is ready. You can also close it and come back." : "The open ticket says what to do about it."
    }
}
