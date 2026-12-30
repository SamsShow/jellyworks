import SwiftUI

/// Who is on it, how it is going, and the one thing you are most likely to want to do.
struct WorkStrip: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        let agent = lead
        let isHere = agent?.ticketID == ticket.id
        HStack(spacing: 14) {
            Group {
                if let agent {
                    let pose = isHere || ticket.status == .merged ? ticket.pose(of: agent) : (.idle, .none)
                    JellyView(look: agent.look, mood: pose.mood, prop: pose.prop, size: 96, watchesPointer: true, seed: agent.id)
                } else {
                    JellyView(look: JellyLook(color: .pebble, shape: .gumdrop, accessory: .none), size: 96, ghost: true)
                }
            }
            .frame(width: 96, height: 96)
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    Text(agent?.name ?? "Nobody yet").font(Theme.text(14, .semibold)).foregroundStyle(Theme.ink).fixedSize()
                    DiffCount(ticket: ticket)
                }
                if ticket.status.isActive {
                    // Without a run the line can be a whole sentence, for example why something is tried again later
                    if ticket.stage?.isRunning == true {
                        LiveLine(ticket: ticket, background: Theme.rail).padding(.top, 2)
                    } else {
                        Text(ticket.liveLine).font(Theme.text(12)).foregroundStyle(ticket.stage == .approved ? Theme.good : Theme.ink2)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).padding(.top, 2)
                    }
                    TicketProgress(ticket: ticket).padding(.top, 9)
                } else {
                    Text(resting(agent)).font(Theme.text(12)).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
                }
                MainAction(ticket: ticket).padding(.top, 12)
            }
        }
        .padding(12)
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
    }

    /// Whoever is at the card now, otherwise the worker it belongs to.
    private var lead: Agent? {
        let here = factory.agents.filter { $0.ticketID == ticket.id }
        return here.first { $0.id == ticket.reviewerID } ?? here.first ?? ticket.agentID.flatMap { factory.agent($0) }
    }

    private func resting(_ agent: Agent?) -> String {
        if ticket.status == .merged { return ticket.mergedAt.map { "Merged \(Words.ago($0, now: Date()))" } ?? "Merged" }
        if ticket.stage == .fetching { return "On the way over" }
        if factory.parked.contains(ticket.id) {
            return ticket.additions > 0 ? "Waits until you start it. The work so far is kept." : "Waits until you start it"
        }
        if agent != nil { return "Ready to start" }
        return factory.settings.autopilot ? "The first free agent takes it" : "Start an agent when you are ready"
    }
}

private struct MainAction: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        // What waits for the user has its own box with its own buttons
        if factory.need(of: ticket) == nil {
            HStack(spacing: 6) {
                switch ticket.status {
                case .merged:
                    Button { ui.moveToTop(ticket, .todo, in: factory) } label: { Label("Reopen", systemImage: "arrow.counterclockwise") }.buttonStyle(SoftButton())
                case .review:
                    if factory.canApprove(ticket) {
                        Button { ui.askToMerge(ticket) } label: { Label("Approve and merge", systemImage: "checkmark") }.buttonStyle(SoftButton(tone: .primary))
                    }
                    // The longer name does not fit next to the other button
                    if factory.canStop(ticket) { stop("Stop").accessibilityLabel("Stop the review") }
                case .todo, .working:
                    if ticket.stage == .queued {
                        Button("Leave the queue") { factory.stop(ticket.id) }.buttonStyle(SoftButton())
                    } else if factory.canStop(ticket) {
                        stop("Stop agent")
                    } else if factory.canStart(ticket) {
                        Button { factory.start(ticket.id) } label: { Label("Start agent", systemImage: "play.fill") }.buttonStyle(SoftButton(tone: .primary))
                    }
                }
            }
        }
    }

    private func stop(_ name: String) -> some View {
        Button { factory.stop(ticket.id) } label: { Label(name, systemImage: "stop.fill") }.buttonStyle(SoftButton())
    }
}

/// Model, thinking and how full the conversation is.
struct ClaudeSection: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("CLAUDE").font(Theme.text(11, .semibold)).kerning(0.6).foregroundStyle(Theme.ink3).accessibilityAddTraits(.isHeader)
            if let agent = factory.performer(of: ticket), agent.cli != .claude {
                Text("\(agent.name) runs \(agent.cli.name), which chooses its own model."
                    + (factory.canReassign(ticket) ? " Give the ticket to a Claude agent to pick one here." : ""))
                    .font(Theme.text(12))
                    .foregroundStyle(Theme.ink2)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                BrainPickers(brain: factory.binding(ticket, \.brain), inherited: factory.inherited(by: ticket))
            }
            Spending(ticket: ticket)
            if ticket.status == .merged {
                Text("Counts for the next run, if you reopen the ticket.").font(Theme.text(11)).foregroundStyle(Theme.ink3)
            } else {
                ContextControls(ticket: ticket)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
    }
}

/// What the ticket has cost of the plan so far.
private struct Spending: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        let state = factory.flow(ticket)
        if state.runs > 0 {
            HStack {
                Text("Used so far").font(Theme.text(12, .semibold)).foregroundStyle(Theme.ink2)
                Spacer()
                Text(state.tokens > 0 ? "\(state.runs.of("run")), \(Words.tokens(state.tokens)) tokens" : state.runs.of("run")).font(Theme.text(12)).monospacedDigit().foregroundStyle(Theme.ink)
            }
            .help("Tokens read and written by the agents on this ticket, without what came from Claude's cache")
        }
    }
}

private struct ContextControls: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text("Context").font(Theme.text(12, .semibold)).foregroundStyle(Theme.ink2)
                Spacer()
                if let context = ticket.context {
                    Text(Words.context(context)).font(Theme.text(12)).monospacedDigit().foregroundStyle(Theme.ink)
                }
            }
            if let context = ticket.context {
                Meter(mark: factory.settings.brain.compactAt) { ticket.context.map { ($0.fraction, contextColor($0.fraction)) } }.frame(height: 6)
                HStack(spacing: 8) {
                    Text(note(context)).font(Theme.text(11)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    if context.isCompacting {
                        HStack(spacing: 7) {
                            DotMatrix(isMoving: factory.settings.running)
                            Text("Compacting").font(Theme.text(12, .medium)).foregroundStyle(Theme.ink2)
                        }
                        .frame(height: 28)
                    } else {
                        Button("Compact now") { factory.compact(ticket.id) }
                            .buttonStyle(SoftButton())
                            .disabled(!factory.canCompact(ticket))
                            .help("Summarises the conversation so far to free up room, then carries on")
                    }
                }
            } else {
                Text("Fills up once an agent starts reading and writing.").font(Theme.text(12)).foregroundStyle(Theme.ink3)
            }
        }
    }

    private func note(_ context: ContextUse) -> String {
        if context.isCompacting { return "Summarising the conversation so far." }
        if context.compactions > 0, let last = factory.activity(for: ticket.id).last(where: { $0.kind == .compacted }) { return last.text }
        guard let limit = factory.settings.brain.compactAt else { return "Compacts only when you ask." }
        return "Compacts by itself at \(Words.percent(limit))."
    }
}

/// The worker's own words about what it did.
struct SummarySection: View {
    let ticket: Ticket

    var body: some View {
        // While somebody works on it again, it is about the round before
        if ticket.status == .review || ticket.status == .merged || ticket.stage == nil, let summary = ticket.summary?.trimmed, !summary.isEmpty {
            Labeled("What was done") {
                Text(summary).font(Theme.text(13)).foregroundStyle(Theme.ink).lineSpacing(1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// What GitHub last said about the pull request.
struct PullRequestSection: View {
    let ticket: Ticket
    @Environment(Factory.self) private var factory

    var body: some View {
        if let request = ticket.pullRequest {
            Labeled("Pull request") {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Image(systemName: "arrow.triangle.pull").font(.system(size: 12)).foregroundStyle(Theme.ink3).frame(width: 14)
                        Button { Finder.openPage(request.url) } label: {
                            HStack(spacing: 5) {
                                Text(verbatim: "#\(request.number)").fontWeight(.semibold)
                                Image(systemName: "arrow.up.right").font(.system(size: 9, weight: .bold))
                            }
                            .font(Theme.text(13)).foregroundStyle(Theme.color(.review)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(request.url.absoluteString)
                        .accessibilityLabel("Open pull request \(request.number) in the browser")
                        Text(request.stateName).font(Theme.text(12)).foregroundStyle(Theme.ink2)
                        Spacer(minLength: 0)
                        if ticket.status != .merged {
                            IconButton(name: "Ask GitHub again", symbol: "arrow.clockwise", size: 26) { factory.checkGitHub() }
                        }
                        CopyButton(name: "Copy the link", text: request.url.absoluteString)
                    }
                    .padding(.leading, 11).padding(.trailing, 4).frame(height: 36)
                    if request.state == .open {
                        Theme.line.frame(height: 1)
                        VStack(alignment: .leading, spacing: 5) {
                            CheckLine(checks: request.checks)
                            if let decision = request.decisionName {
                                FactLine(symbol: "person.fill.checkmark", text: decision, color: request.decision == "CHANGES_REQUESTED" ? Theme.warn : Theme.ink2)
                            }
                            if request.isMergeable == false {
                                FactLine(symbol: "exclamationmark.triangle.fill", text: "Conflicts with \(factory.project.baseBranch)", color: Theme.warn)
                            }
                        }
                        .padding(.horizontal, 11).padding(.vertical, 9)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .background(Theme.rail, in: RoundedRectangle(cornerRadius: 10))
            }
        }
    }
}

struct CheckLine: View {
    let checks: PullRequest.Checks

    var body: some View {
        switch checks {
        case .none: FactLine(symbol: "minus.circle", text: checks.name, color: Theme.ink2)
        case .running: FactLine(symbol: "clock.fill", text: checks.name, color: Theme.warn)
        case .passed: FactLine(symbol: "checkmark.circle.fill", text: checks.name, color: Theme.good)
        case .failed: FactLine(symbol: "xmark.circle.fill", text: checks.name, color: Theme.bad)
        }
    }
}

struct FactLine: View {
    let symbol: String
    let text: String
    let color: Color

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(color).frame(width: 14)
            Text(text).font(Theme.text(12, .medium)).foregroundStyle(color)
        }
    }
}

/// The ticket's own branch and copy of the project.
struct WorkspaceSection: View {
    let ticket: Ticket

    var body: some View {
        Labeled("Branch and folder") {
            if let place = ticket.place {
                VStack(spacing: 0) {
                    row("arrow.triangle.branch", place.branch) { CopyButton(name: "Copy the branch name", text: place.branch) }
                    Theme.line.frame(height: 1)
                    row("folder", place.folder.short) {
                        IconButton(name: "Show in Finder", symbol: "magnifyingglass", size: 26) { Finder.show(place.folder) }
                        IconButton(name: "Open in Terminal", symbol: "terminal", size: 26) { Finder.openTerminal(in: place.folder) }
                        CopyButton(name: "Copy the path", text: place.folder.path)
                    }
                }
                .background(Theme.rail, in: RoundedRectangle(cornerRadius: 10))
            } else {
                Text(ticket.status == .merged ? "Tidied up after the merge." : "Gets a branch and a copy of the project of its own when an agent starts.")
                    .font(Theme.text(12)).foregroundStyle(Theme.ink2)
            }
        }
    }

    private func row(_ symbol: String, _ name: String, @ViewBuilder buttons: () -> some View) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.ink3).frame(width: 14)
            Text(name).font(Theme.mono(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
            Spacer(minLength: 0)
            HStack(spacing: 0) { buttons() }
        }
        .padding(.leading, 11)
        .padding(.trailing, 4)
        .frame(height: 34)
    }
}

/// Turns into a check for a moment, so you know it worked.
private struct CopyButton: View {
    let name: String
    let text: String
    @State private var copies = 0
    @State private var isDone = false

    var body: some View {
        IconButton(name: isDone ? "Copied" : name, symbol: isDone ? "checkmark" : "doc.on.doc", size: 26) {
            Clipboard.copy(text)
            copies += 1
        }
        .task(id: copies) {
            guard copies > 0 else { return }
            isDone = true
            try? await Task.sleep(for: .seconds(1.4))
            if !Task.isCancelled { isDone = false }
        }
    }
}
