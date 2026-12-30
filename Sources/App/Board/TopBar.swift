import SwiftUI

struct TopBar: View {
    static let height: CGFloat = 52
    /// The empty stretch between the search field and the controls, where jellies may sit.
    private(set) static var gap = CGRect.zero

    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui
    @State private var width: CGFloat = 1184
    private static let needsYouWidth: CGFloat = 124

    var body: some View {
        // The button for what waits comes first, so everything else makes room for it
        let room = width - (factory.waitingForUser.isEmpty ? 0 : Self.needsYouWidth) - (factory.plan == nil ? 0 : 78) - (factory.settings.running ? 0 : 76)
        let isWide = room >= 1010
        HStack(spacing: 8) {
            Text(ui.page == .board ? "Board" : "Activity")
                .font(Theme.text(16, .bold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            if ui.page == .board { TicketSearch(isWide: room >= 860).frame(minWidth: 84, maxWidth: 210).padding(.leading, 4) }
            // Not a Spacer, because those cannot be measured without growing taller
            Color.clear.frame(height: 1).layoutPriority(-1)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { Self.gap = $0 }
            NeedsYou()
            if room >= 600 { WorkMeter(isWide: room >= 930) }
            PlanMeter()
            FlowControls(isWide: isWide, isTight: room < 740)
            DefaultBrain(isWide: isWide, isTight: room < 740)
            Button { ui.sheet = .newTicket } label: {
                HStack(spacing: 5) {
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold))
                    if room >= 860 { Text("New ticket") }
                }
            }
            .buttonStyle(SoftButton(tone: .primary))
            .help("New ticket (Command N)")
            .accessibilityLabel("New ticket")
        }
        .padding(.horizontal, 14)
        .frame(height: Self.height)
        .background(WindowHandle())
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}

private struct TicketSearch: View {
    let isWide: Bool
    @Environment(UIState.self) private var ui
    @FocusState private var isFocused: Bool

    var body: some View {
        @Bindable var ui = ui
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.ink3)
            TextField("Search tickets", text: $ui.query, prompt: Text(verbatim: ""))
                .hint(isWide ? "Search tickets" : "Search", isShown: ui.query.isEmpty)
                .textFieldStyle(.plain)
                .font(Theme.text(13))
                .foregroundStyle(Theme.ink)
                .focused($isFocused)
                .onExitCommand {
                    ui.query = ""
                    isFocused = false
                }
            if ui.query.isEmpty {
                if isWide { Keycap(keys: "\u{2318}F") }
            } else {
                Button { ui.query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(Theme.ink3) }
                    .buttonStyle(.plain)
                    .help("Clear search")
                    .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 9)
        .frame(height: 28)
        .background(Theme.lane, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(isFocused ? Theme.color(.review) : .clear, lineWidth: 1.5))
        .onChange(of: ui.searchRequests) { isFocused = true }
    }
}

private struct NeedsYou: View {
    @Environment(Factory.self) private var factory
    @Environment(UIState.self) private var ui

    var body: some View {
        let waiting = factory.waitingForUser
        if !waiting.isEmpty {
            Button { ui.showNext(of: waiting) } label: {
                Label(waiting.count == 1 ? "1 needs you" : "\(waiting.count) need you", systemImage: "hand.raised.fill")
            }
            .buttonStyle(SoftButton(tone: .warn))
            .fixedSize()
            .help("Open the tickets that wait for you, one after the other")
            .transition(.scale(scale: 0.9).combined(with: .opacity))
        }
    }
}

/// One bar per agent. The lead runs the floor rather than tickets, so it is not counted.
private struct WorkMeter: View {
    let isWide: Bool
    @Environment(Factory.self) private var factory

    var body: some View {
        let crew = factory.agents.filter { $0.role != .lead }.map(\.status)
        let working = crew.count { $0 == .working }
        let waiting = crew.count { $0 == .waiting }
        HStack(spacing: 7) {
            HStack(spacing: 2) {
                ForEach(crew.indices, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(index < working ? Theme.color(.working) : index < working + waiting ? Theme.warn : Theme.raised)
                        .frame(width: 4, height: 14)
                }
            }
            if isWide {
                HStack(spacing: 0) {
                    RollingNumber(value: working, size: 12, color: Theme.ink2)
                    Text(" of \(crew.count) working")
                }
                .font(Theme.text(12))
                .foregroundStyle(Theme.ink2)
                .fixedSize()
            }
        }
        .padding(.horizontal, 4)
        .help("\(working) of \(crew.count) agents working")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(working) of \(crew.count) agents working")
    }
}

/// How much of the Claude plan is used, as of the last run.
private struct PlanMeter: View {
    @Environment(Factory.self) private var factory

    var body: some View {
        if let plan = factory.plan {
            let isHigh = plan.fraction >= 0.8 || plan.isPaidExtra
            HStack(spacing: 4) {
                if plan.isPaidExtra { Image(systemName: "creditcard.fill").font(.system(size: 10)) }
                Text("Plan \(Words.percent(plan.fraction))").monospacedDigit()
            }
            .font(Theme.text(12, isHigh ? .semibold : .regular))
            .foregroundStyle(isHigh ? Theme.warn : Theme.ink2)
            .fixedSize()
            .help(plan.isPaidExtra ? "Your Claude plan is used up, and runs are paid for as extra usage now" : "How much of your Claude plan is used, as Claude last said. Of the hours and the week, the fuller one counts")
        }
    }
}

/// How the floor runs: pause, autopilot and how many at once.
private struct FlowControls: View {
    let isWide: Bool
    let isTight: Bool
    @Environment(Factory.self) private var factory

    var body: some View {
        let settings = factory.settings
        HStack(spacing: 8) {
            if settings.running {
                IconButton(name: "Pause (Space). Agents at work finish their ticket", symbol: "pause.fill") { factory.updateSettings { $0.running = false } }
            } else {
                Button { factory.updateSettings { $0.running = true } } label: { Label(isTight ? "Paused" : "Paused. Resume", systemImage: "play.fill") }
                    .buttonStyle(SoftButton(tone: .warn))
                    .help("Nobody starts anything new. Resume (Space)")
            }
            Toggle(isOn: factory.binding(\.autopilot)) {
                if isTight { Label("Autopilot", systemImage: "airplane").labelStyle(.iconOnly) } else { Text("Autopilot") }
            }
            .toggleStyle(SmallSwitch())
            .help("Autopilot: the lead hands out To do tickets by itself. Every run uses your Claude plan")
            PickMenu(value: isWide ? "\(settings.maxParallel) at once" : "\(settings.maxParallel)", help: "How many workers autopilot keeps busy. Every run uses your Claude plan. Tickets you start yourself run on top") {
                Choices(options: Array(1...8), value: factory.binding(\.maxParallel)) { $0 == 1 ? "1 at once" : "\($0) at once" }
            }
        }
        .fixedSize()
    }
}

/// The app's default model and thinking. Agents and tickets can choose their own.
private struct DefaultBrain: View {
    let isWide: Bool
    let isTight: Bool
    @Environment(Lobby.self) private var lobby

    var body: some View {
        let brain = lobby.brain
        HStack(spacing: 6) {
            PickMenu(caption: isTight ? nil : "Model", value: brain.model.name, help: "Default model") {
                Choices(options: ClaudeModel.allCases, value: lobby.brain(\.model)) { "\($0.name): \($0.about)" }
            }
            PickMenu(caption: isTight ? nil : isWide ? "Thinking" : "Think", value: brain.thinking.name, help: "Default thinking") {
                Choices(options: Thinking.allCases, value: lobby.brain(\.thinking), title: \.name)
            }
        }
        .fixedSize()
    }
}
