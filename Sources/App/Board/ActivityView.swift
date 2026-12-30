import SwiftUI

extension Activity.Kind {
    var symbol: String {
        switch self {
        case .created: "sparkle"
        case .moved: "arrow.right"
        case .started: "play.fill"
        case .stopped: "stop.fill"
        case .edit: "pencil"
        case .command: "terminal"
        case .note: "text.bubble"
        case .question: "questionmark.circle.fill"
        case .answer: "arrowshape.turn.up.left.fill"
        case .review: "eye"
        case .merged: "arrow.triangle.merge"
        case .compacted: "arrow.down.right.and.arrow.up.left"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    var tone: Color {
        switch self {
        case .started: Theme.color(.working)
        case .question: Theme.warn
        case .answer, .review: Theme.color(.review)
        case .merged: Theme.color(.merged)
        case .error: Theme.bad
        case .created, .moved, .stopped, .edit, .command, .note, .compacted: Theme.ink3
        }
    }

    var isCode: Bool { self == .edit || self == .command }
}

/// "3m ago" that stays true while it is on screen. One slow timer for the whole history, not one per line.
struct Minutes<Content: View>: View {
    @ViewBuilder let content: (Date) -> Content
    @State private var now = Date()

    var body: some View {
        content(now).task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(10))
            }
        }
    }
}

private struct EntryText: View {
    let entry: Activity
    var body: some View {
        Text(entry.text)
            .font(entry.kind.isCode ? Theme.mono(11) : Theme.text(12))
            .foregroundStyle(Theme.ink2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - One ticket

struct Timeline: View {
    let ticketID: String
    let onGrow: () -> Void
    @Environment(Factory.self) private var factory

    var body: some View {
        let entries = factory.activity(for: ticketID)
        if entries.isEmpty {
            Text("Nothing has happened yet.").font(Theme.text(12)).foregroundStyle(Theme.ink3)
        } else {
            Minutes { now in
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(entries) { entry in
                        line(entry, isLast: entry.id == entries.last?.id, now: now)
                    }
                }
            }
            .onChange(of: entries.last?.id) { onGrow() }
        }
    }

    private func line(_ entry: Activity, isLast: Bool, now: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: entry.kind.symbol)
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(entry.kind.tone)
                .frame(width: 16)
            VStack(alignment: .leading, spacing: 1) {
                HStack(alignment: .firstTextBaseline) {
                    Text(factory.name(of: entry.actor)).font(Theme.text(12, .semibold)).foregroundStyle(Theme.ink)
                    Spacer(minLength: 0)
                    Text(Words.ago(entry.at, now: now)).font(Theme.text(11)).monospacedDigit().foregroundStyle(Theme.ink3)
                }
                EntryText(entry: entry)
            }
        }
        .padding(.bottom, 10)
        .background(alignment: .topLeading) {
            if !isLast { Theme.line.frame(width: 1).padding(.leading, 7.5).padding(.top, 19).padding(.bottom, 1) }
        }
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Everything

struct ActivityView: View {
    @Environment(Factory.self) private var factory
    @State private var agentID: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            filters.padding(.horizontal, 16).padding(.vertical, 8)
            Feed(agentID: agentID)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var filters: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                chip(nil, "Everyone") { EmptyView() }
                ForEach(factory.agents) { agent in
                    chip(agent.id, agent.name) { JellyFace(look: agent.look, size: 18) }
                }
            }
        }
        .scrollIndicators(.never)
        .accessibilityLabel("Show activity from")
    }

    private func chip(_ id: String?, _ name: String, @ViewBuilder face: () -> some View) -> some View {
        let isOn = id == agentID
        return Button { agentID = id } label: {
            HStack(spacing: 5) {
                face()
                Text(name).font(Theme.text(12, .medium)).foregroundStyle(isOn ? Theme.ink : Theme.ink2)
            }
            .padding(.horizontal, 9)
            .frame(height: 28)
            .background(isOn ? Theme.raised : Theme.lane, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Looks for new entries once a second. A busy floor writes a dozen in that time, and showing each one
/// by itself costs as much as showing them all.
private struct Feed: View {
    let agentID: String?
    @Environment(Factory.self) private var factory
    /// nil until the first look, so that the empty page does not flash up.
    @State private var entries: [Activity]?

    var body: some View {
        content.task(id: agentID) {
            while !Task.isCancelled {
                let latest = factory.activity.reversed().filter { agentID == nil || $0.actor == .agent(agentID ?? "") }
                if entries?.map(\.id) != latest.map(\.id) { entries = latest }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    @ViewBuilder private var content: some View {
        if entries?.isEmpty == true {
            VStack(spacing: 6) {
                JellyView(look: JellyLook(color: .mint, shape: .bun, accessory: .none), mood: .sleepy, size: 72, seed: "quiet")
                Text("Nothing to tell yet").font(Theme.text(13, .medium)).foregroundStyle(Theme.ink2)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            FeedList(entries: entries ?? [])
                .background(Theme.lane, in: RoundedRectangle(cornerRadius: Theme.laneRadius))
                .padding([.horizontal, .bottom], 12)
        }
    }
}
