import SwiftUI

/// The settings window: one page for the open project, one for everything the projects share.
struct SettingsView: View {
    @Environment(Lobby.self) private var lobby

    var body: some View {
        @Bindable var lobby = lobby
        VStack(alignment: .leading, spacing: 18) {
            if let factory = lobby.session?.factory {
                Segmented("Settings for", [.project, .everybody], $lobby.settingsPage, fills: true) {
                    $0 == .project ? factory.project.name : "All projects"
                }
                switch lobby.settingsPage {
                case .project:
                    // The list of memory can be long
                    AtMost(height: max(400, (NSScreen.main?.visibleFrame.height ?? 800) - 140)) {
                        ScrollView { ProjectPage() }.scrollBounceBehavior(.basedOnSize).scrollIndicators(.never)
                    }
                    .environment(factory).id(factory.project.id)
                case .everybody: SharedPage()
                }
            } else {
                SharedPage()
            }
        }
        .padding(22)
        .frame(width: 540)
        .background(Theme.floor)
        .preferredColorScheme(.dark)
        .environment(\.isInWindow, true)
    }
}

/// Counts for this project only.
private struct ProjectPage: View {
    @Environment(Lobby.self) private var lobby
    @Environment(Factory.self) private var factory

    var body: some View {
        let project = factory.project, settings = factory.settings
        VStack(alignment: .leading, spacing: 18) {
            SettingsGroup("Project") {
                SettingsRow("Name", project.root.short, isPath: true) {
                    SavedField(name: "Name", placeholder: project.root.lastPathComponent, value: project.name, isRequired: true) { name in save { $0.name = name } }.frame(width: 210)
                }
                SettingsRow("Work starts from", "New tickets branch off here, and finished ones are merged into it.") {
                    BasePicker(project: project, value: Binding { project.baseBranch } set: { base in save { $0.baseBranch = base } }).frame(width: 210)
                }
                SettingsRow("Get a new copy ready", ProjectWords.setup) {
                    SavedField(name: "Setup command", placeholder: "For example npm ci", value: project.setupCommand ?? "", isCode: true) { command in
                        save { $0.setupCommand = command.isEmpty ? nil : command }
                    }
                    .frame(width: 210)
                }
                SettingsRow("Check before a review", ProjectWords.check) {
                    SavedField(name: "Check command", placeholder: "For example npm test", value: project.checkCommand ?? "", isCode: true) { command in
                        save { $0.checkCommand = command.isEmpty ? nil : command }
                    }
                    .frame(width: 210)
                }
            }
            SettingsGroup("The floor") {
                SettingsRow("Autopilot", "The lead hands out To do tickets by itself. Every run uses your Claude plan.") {
                    Toggle("", isOn: factory.binding(\.autopilot)).toggleStyle(SmallSwitch()).accessibilityLabel("Autopilot")
                }
                SettingsRow("At the same time", "How many workers autopilot keeps busy. More of them use up your Claude plan sooner. Tickets you start yourself run on top of that.") {
                    PickMenu(value: "\(settings.maxParallel)", help: "How many workers autopilot keeps busy") {
                        Choices(options: Array(1...8), value: factory.binding(\.maxParallel)) { "\($0)" }
                    }
                }
                let own = factory.agents.filter { $0.brain != BrainOverride() }
                if !own.isEmpty {
                    SettingsRow("Models of their own", "\(own.map(\.name).formatted()) \(own.count == 1 ? "does" : "do") not follow the default model and thinking.") {
                        Button("Use the default") { factory.useDefaultForEverybody() }.buttonStyle(SoftButton())
                    }
                }
            }
            SettingsGroup("Safety") {
                SettingsRow("Approve commands by itself", ProjectWords.commands) {
                    Toggle("", isOn: Binding { project.approvesCommands == true } set: { isOn in save { $0.approvesCommands = isOn ? true : nil } })
                        .toggleStyle(SmallSwitch()).accessibilityLabel("Approve agents' commands by itself")
                }
                SettingsRow("Servers on this Mac", ProjectWords.localServers) {
                    Toggle("", isOn: Binding { project.allowsLocalServers != false } set: { isOn in save { $0.allowsLocalServers = isOn } })
                        .toggleStyle(SmallSwitch()).accessibilityLabel("Agents can reach servers on this Mac")
                }
                if settings.knownOpenBase == project.baseBranch {
                    SettingsRow("\(project.baseBranch) without protection", "You let pull requests go out although GitHub does not protect \(project.baseBranch).") {
                        Button("Ask me again") { factory.updateSettings { $0.knownOpenBase = nil } }.buttonStyle(SoftButton())
                    }
                }
            }
            SettingsGroup("What agents work with") { ProjectFacts(project: project) }
        }
    }

    private func save(_ change: (inout Project) -> Void) {
        var project = factory.project
        change(&project)
        lobby.update(project)
    }
}

/// The same in every project.
private struct SharedPage: View {
    static let compactChoices: [Double?] = [nil, 0.6, 0.7, 0.8, 0.9]
    @Environment(Lobby.self) private var lobby
    @AppStorage(Playtime.key) private var isPlaytime = true

    var body: some View {
        let brain = lobby.brain
        SettingsGroup("Claude") {
            SettingsRow("Model", "Agents and tickets can choose their own.") {
                PickMenu(value: brain.model.name, help: "Default model") {
                    Choices(options: ClaudeModel.allCases, value: lobby.brain(\.model)) { "\($0.name): \($0.about)" }
                }
            }
            SettingsRow("Thinking", "How hard Claude thinks before it acts. Auto leaves that to Claude.") {
                PickMenu(value: brain.thinking.name, help: "Default thinking") {
                    Choices(options: Thinking.allCases, value: lobby.brain(\.thinking), title: \.name)
                }
            }
            SettingsRow("Compact by itself", "A long run fills up what Claude can keep in mind. Compacting swaps the conversation so far for a short summary, so the run can go on. Small details can get lost.") {
                PickMenu(value: compactName(brain.compactAt), help: "Compact by itself when the context is this full") {
                    Choices(options: Self.compactChoices, value: lobby.brain(\.compactAt), title: compactName)
                }
            }
        }
        SettingsGroup("Jellies") {
            SettingsRow("Let idle jellies play", "They hop around the board until there is work.") {
                Toggle("", isOn: $isPlaytime).toggleStyle(SmallSwitch()).accessibilityLabel("Let idle jellies play")
            }
        }
    }

    private func compactName(_ limit: Double?) -> String { limit.map { "At \(Words.percent($0))" } ?? "Off" }
}

// MARK: - Parts

/// As tall as what is in it, up to a limit. A scroll view alone takes any height it can get.
private struct AtMost: Layout {
    let height: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let size = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
        return CGSize(width: size.width, height: min(size.height, height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

private struct SettingsGroup<Rows: View>: View {
    let name: String
    @ViewBuilder let rows: Rows

    init(_ name: String, @ViewBuilder rows: () -> Rows) {
        self.name = name
        self.rows = rows()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(name).font(Theme.text(13, .semibold)).foregroundStyle(Theme.ink2).padding(.leading, 2).accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                Group(subviews: rows) { subviews in
                    ForEach(subviews) { row in
                        row
                        if row.id != subviews.last?.id { Theme.line.frame(height: 1).padding(.leading, 14) }
                    }
                }
            }
            .background(Theme.lane, in: RoundedRectangle(cornerRadius: 12))
        }
    }
}

private struct SettingsRow<Control: View>: View {
    let name: String
    let about: String
    let isPath: Bool
    @ViewBuilder let control: Control

    init(_ name: String, _ about: String, isPath: Bool = false, @ViewBuilder control: () -> Control) {
        self.name = name
        self.about = about
        self.isPath = isPath
        self.control = control()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(Theme.text(13, .medium)).foregroundStyle(Theme.ink)
                Text(about).font(Theme.text(12)).foregroundStyle(Theme.ink3)
                    .lineLimit(isPath ? 1 : nil).truncationMode(.middle).fixedSize(horizontal: false, vertical: true).help(isPath ? about : "")
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

/// A boxed field that saves when it loses the keyboard, goes away or Return is pressed.
private struct SavedField: View {
    let name: String
    let placeholder: String
    let value: String
    var isCode = false
    var isRequired = false
    let onSave: (String) -> Void
    @State private var draft = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        InputField(name: name, placeholder: placeholder, text: $draft, isCode: isCode)
            .focused($isFocused)
            .onSubmit(save)
            .onChange(of: isFocused) { _, now in if !now { save() } }
            .onDisappear(perform: save)
            .onReceive(NotificationCenter.default.publisher(for: .saveDrafts)) { _ in save() }
            .onChange(of: value, initial: true) { if !isFocused { draft = value } }
    }

    private func save() {
        if isRequired, draft.trimmed.isEmpty { draft = value } else if draft.trimmed != value { onSave(draft.trimmed) }
    }
}
