import SwiftUI

/// Makes a new agent, or edits one when given it.
struct AgentSheet: View {
    let agent: Agent?
    @Environment(Factory.self) private var factory
    @Environment(Lobby.self) private var lobby
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var role: AgentRole
    @State private var brain: BrainOverride
    @State private var look: JellyLook
    @State private var isAskingToDelete = false
    @State private var refusal: String?

    init(agent: Agent?) {
        self.agent = agent
        _name = State(initialValue: agent?.name ?? "")
        _role = State(initialValue: agent?.role ?? .worker)
        _brain = State(initialValue: agent?.brain ?? BrainOverride())
        _look = State(initialValue: agent?.look ?? JellyLook.surprise(after: nil))
    }

    var body: some View {
        SheetFrame(title: agent.map { "Edit \($0.name)" } ?? "New agent", width: 640) {
            HStack(alignment: .top, spacing: 18) {
                LookPreview(look: $look, name: trimmed)
                VStack(alignment: .leading, spacing: 14) {
                    InputField(name: "Name", placeholder: "Name", text: $name)
                    Labeled("Role") {
                        Segmented("Role", AgentRole.allCases, $role, fills: true, title: \.name)
                        Text(role.about).font(Theme.text(12)).foregroundStyle(Theme.ink3)
                        if let agent, role != agent.role, let warning = gap(without: agent) {
                            Text(warning).font(Theme.text(12)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Labeled("Runs on") {
                        HStack(spacing: 7) {
                            Image(systemName: "terminal").font(.system(size: 11)).foregroundStyle(Theme.ink3)
                            Text("Claude").font(Theme.text(13, .medium)).foregroundStyle(Theme.ink)
                            if let note = claudeNote { Text(note).font(Theme.text(12)).foregroundStyle(lobby.clis.found?[.claude] == nil ? Theme.warn : Theme.ink3) }
                        }
                    }
                    BrainPickers(brain: $brain, inherited: Inherited(brain: factory.settings.brain))
                }
            }
            LookPickers(look: $look)
            if let refusal { Text(refusal).font(Theme.text(12)).foregroundStyle(Theme.bad) }
        } actions: {
            if let agent {
                Button("Delete agent") { isAskingToDelete = true }
                    .buttonStyle(SoftButton(tone: .danger))
                    .alert("Delete \(agent.name)?", isPresented: $isAskingToDelete) {
                        Button("Delete agent", role: .destructive) { remove(agent) }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text(["Any ticket \(agent.name) is on goes back to waiting for somebody else.", gap(without: agent)].compactMap(\.self).joined(separator: " "))
                    }
            }
            Spacer()
            Button("Cancel") { dismiss() }.buttonStyle(SoftButton(tone: .plain)).keyboardShortcut(.cancelAction)
            Button(agent == nil ? "Add agent" : "Save", action: save)
                .buttonStyle(SoftButton(tone: .primary))
                .keyboardShortcut(.defaultAction)
                .disabled(trimmed.isEmpty || isLastLead && role != .lead)
        }
        .task { await lobby.clis.look() }
    }

    /// What stops working when this agent is not there for its role any more.
    private func gap(without agent: Agent) -> String? {
        guard !factory.agents.contains(where: { $0 !== agent && $0.role == agent.role }) else { return nil }
        return switch agent.role {
        case .lead: "The board needs at least one lead, so \(agent.name) has to stay one."
        case .worker: "Nobody else writes code, so tickets will wait until there is another worker."
        case .reviewer: "Nobody else reviews, so finished work will wait until you approve it."
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var claudeNote: String? {
        guard let found = lobby.clis.found else { return nil }
        guard let claude = found[.claude] else { return "Not installed on this Mac" }
        return claude.version.map { "Version \($0)" }
    }

    private var isLastLead: Bool { agent.map { $0.role == .lead && gap(without: $0) != nil } ?? false }

    private func save() {
        guard !trimmed.isEmpty else { return }
        if let agent {
            factory.edit(agent) {
                $0.name = trimmed
                $0.role = role
                $0.cli = .claude
                $0.look = look
                $0.brain = brain
            }
        } else {
            factory.createAgent(name: trimmed, role: role, look: look, brain: brain)
        }
        dismiss()
    }

    private func remove(_ agent: Agent) {
        if factory.deleteAgent(agent.id) { dismiss() } else { refusal = gap(without: agent) }
    }
}

extension JellyLook {
    /// Different from the last one in every part, so the button never seems to do nothing.
    static func surprise(after last: JellyLook?) -> JellyLook {
        JellyLook(
            color: JellyColor.allCases.filter { $0 != last?.color }.randomElement() ?? .mint,
            shape: JellyShape.allCases.filter { $0 != last?.shape }.randomElement() ?? .gumdrop,
            accessory: JellyAccessory.allCases.filter { $0 != last?.accessory }.randomElement() ?? .none
        )
    }
}

private struct LookPreview: View {
    @Binding var look: JellyLook
    let name: String

    var body: some View {
        VStack(spacing: 10) {
            JellyView(look: look, size: 148, watchesPointer: true, seed: "preview", onPoke: {})
                .frame(width: 148, height: 160)
            Text(name.isEmpty ? "No name yet" : name)
                .font(Theme.text(14, .semibold))
                .foregroundStyle(name.isEmpty ? Theme.ink3 : Theme.ink)
                .lineLimit(1)
            Button { look = .surprise(after: look) } label: { Label("Surprise me", systemImage: "dice") }.buttonStyle(SoftButton())
        }
        .padding(16)
        .frame(width: 190)
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 14))
    }
}

private struct LookPickers: View {
    @Binding var look: JellyLook

    var body: some View {
        Labeled("Colour") {
            HStack(spacing: 8) {
                ForEach(JellyColor.allCases, id: \.self) { color in
                    let isOn = look.color == color
                    Button { look.color = color } label: {
                        Circle()
                            .fill(Color(nsColor: JellyPalette.colors(for: color).base))
                            .frame(width: 24, height: 24)
                            .padding(4)
                            .overlay { if isOn { Circle().strokeBorder(Theme.ink, lineWidth: 2) } }
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(color.name)
                    .accessibilityLabel(color.name)
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                }
            }
        }
        Labeled("Shape") {
            ChipFlow {
                ForEach(JellyShape.allCases, id: \.self) { shape in
                    option(shape.name, isOn: look.shape == shape, JellyLook(color: look.color, shape: shape, accessory: .none)) { look.shape = shape }
                }
            }
        }
        Labeled("Wears") {
            ChipFlow {
                ForEach(JellyAccessory.allCases, id: \.self) { accessory in
                    option(accessory.name, isOn: look.accessory == accessory, JellyLook(color: look.color, shape: look.shape, accessory: accessory)) {
                        look.accessory = accessory
                    }
                }
            }
        }
    }

    private func option(_ name: String, isOn: Bool, _ sample: JellyLook, pick: @escaping () -> Void) -> some View {
        Button(action: pick) {
            JellyView(look: sample, size: 36, seed: name)
                .allowsHitTesting(false)
                .frame(width: 47, height: 47)
                .background(isOn ? Theme.raised : Theme.rail, in: RoundedRectangle(cornerRadius: 11))
                .overlay { if isOn { RoundedRectangle(cornerRadius: 11).strokeBorder(Theme.ink2, lineWidth: 1.5) } }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
