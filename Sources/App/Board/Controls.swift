import SwiftUI

// MARK: - Buttons

struct SoftButton: ButtonStyle {
    enum Tone { case primary, normal, plain, warn, danger }
    var tone = Tone.normal
    var height: CGFloat = 28

    func makeBody(configuration: Configuration) -> some View {
        Face(configuration: configuration, tone: tone, height: height)
    }

    private struct Face: View {
        let configuration: Configuration
        let tone: Tone
        let height: CGFloat
        @Environment(\.isEnabled) private var isEnabled
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .modifier(SoftFace(tone: tone, height: height, isHovered: isHovered, isPressed: configuration.isPressed))
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { isHovered = $0 && isEnabled }
        }
    }
}

/// How a button looks, for `SoftButton` and for `SafeButton`.
struct SoftFace: ViewModifier {
    let tone: SoftButton.Tone
    let height: CGFloat
    let isHovered: Bool
    let isPressed: Bool

    func body(content: Content) -> some View {
        content
            .font(Theme.text(12, .semibold))
            .lineLimit(1)
            .foregroundStyle(ink)
            .padding(.horizontal, 11)
            .frame(minHeight: height)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
            .scaleEffect(isPressed ? 0.97 : 1)
            .animation(Theme.quick, value: isPressed)
    }

    private var ink: Color {
        switch tone {
        case .primary: Theme.floor
        case .normal: Theme.ink
        case .plain: isHovered ? Theme.ink : Theme.ink2
        case .warn: Theme.warn
        case .danger: Theme.bad
        }
    }

    private var fill: Color {
        switch tone {
        case .primary: isHovered ? .white : Theme.ink
        case .normal: isHovered ? Color(hex: 0x383544) : Theme.raised
        case .plain: isHovered ? Theme.card : .clear
        case .warn: Theme.warn.opacity(isHovered ? 0.22 : 0.14)
        case .danger: Theme.bad.opacity(isHovered ? 0.2 : 0.12)
        }
    }
}

/// A square button with only a picture. The name is its tooltip and what VoiceOver reads.
struct IconButton: View {
    let name: String
    let symbol: String
    var size: CGFloat = 28
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).frame(width: size, height: size)
        }
        .buttonStyle(Quiet())
        .help(name)
        .accessibilityLabel(name)
    }

    private struct Quiet: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }

        private struct Face: View {
            let configuration: Configuration
            @State private var isHovered = false
            var body: some View {
                configuration.label
                    .foregroundStyle(isHovered ? Theme.ink : Theme.ink2)
                    .background(isHovered ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 7))
                    .contentShape(RoundedRectangle(cornerRadius: 7))
                    .scaleEffect(configuration.isPressed ? 0.92 : 1)
                    .animation(Theme.quick, value: configuration.isPressed)
                    .onHover { isHovered = $0 }
            }
        }
    }
}

// MARK: - Choices

/// A row of choices where one is picked. Used for roles, priorities and ways to merge.
struct Segmented<Value: Hashable, Label: View>: View {
    let name: String
    let options: [Value]
    @Binding var value: Value
    var height: CGFloat = 28
    var fills = false
    var title: (Value) -> String
    @ViewBuilder var label: (Value) -> Label

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.self) { option in
                let isOn = option == value
                Button { value = option } label: {
                    label(option)
                        .font(Theme.text(12, isOn ? .semibold : .medium))
                        .lineLimit(1)
                        .foregroundStyle(isOn ? Theme.ink : Theme.ink2)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: fills ? .infinity : nil, minHeight: height - 4)
                        .background(isOn ? Color(hex: 0x3A3746) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(title(option))
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(name)
    }
}

extension Segmented where Label == Text {
    init(_ name: String, _ options: [Value], _ value: Binding<Value>, height: CGFloat = 28, fills: Bool = false, title: @escaping (Value) -> String) {
        self.init(name: name, options: options, value: value, height: height, fills: fills, title: title) { Text(title($0)) }
    }
}

/// A pop-up menu that looks like the rest of the app and lists its choices natively.
struct PickMenu<Items: View>: View {
    /// Small word before the value, for example "Model". Dropped where space is short.
    var caption: String?
    let value: String
    /// Quiet word after the value, for example where a default comes from.
    var note: String?
    let help: String
    var fills = false
    @ViewBuilder let items: Items

    var body: some View {
        Menu { items } label: {
            HStack(spacing: 5) {
                if let caption { Text(caption).foregroundStyle(Theme.ink3) }
                Text(value).foregroundStyle(Theme.ink).fontWeight(.semibold).layoutPriority(1)
                if let note { Text(note).font(Theme.text(11)).foregroundStyle(Theme.ink3) }
                if fills { Spacer(minLength: 0) }
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(Theme.ink3)
            }
            .font(Theme.text(12))
            .lineLimit(1)
            .padding(.horizontal, 9)
            .frame(maxWidth: fills ? .infinity : nil, minHeight: 28)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .contentShape(RoundedRectangle(cornerRadius: Theme.controlRadius))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize(horizontal: !fills, vertical: true)
        .help(help)
        .accessibilityLabel(help)
        .accessibilityValue([value, note].compactMap(\.self).joined(separator: ", "))
    }
}

/// Menu items for one choice, with a check mark on the current one.
struct Choices<Value: Hashable>: View {
    let options: [Value]
    @Binding var value: Value
    let title: (Value) -> String

    var body: some View {
        Picker("", selection: $value) {
            ForEach(options, id: \.self) { Text(title($0)).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }
}

struct SmallSwitch: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 7) {
                configuration.label.font(Theme.text(12, .medium)).foregroundStyle(Theme.ink2)
                Capsule()
                    .fill(configuration.isOn ? Theme.good : Color(hex: 0x4A4656))
                    .frame(width: 28, height: 16)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle().fill(configuration.isOn ? Theme.floor : Theme.ink).padding(2)
                    }
                    .animation(Theme.appear, value: configuration.isOn)
            }
            .frame(minHeight: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

// MARK: - Fields

struct FieldBox: ViewModifier {
    let isFocused: Bool
    var fill: Color = Theme.card
    var isCode = false

    func body(content: Content) -> some View {
        content
            .textFieldStyle(.plain)
            .font(isCode ? Theme.mono(12) : Theme.text(13))
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(fill, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .overlay(RoundedRectangle(cornerRadius: Theme.controlRadius).strokeBorder(isFocused ? Theme.color(.review) : .clear, lineWidth: 1.5))
    }
}

extension View {
    /// A hint in an empty text field. The system's own ignores its colour until the field has the keyboard.
    func hint(_ text: String, isShown: Bool) -> some View {
        overlay(alignment: .topLeading) {
            if isShown { Text(text).foregroundStyle(Theme.ink3).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
        }
    }
}

extension View {
    /// Return makes a new line instead of ending the text. With Command it still belongs to the buttons.
    func returnAddsLine(_ isOn: Bool) -> some View {
        onKeyPress(keys: isOn ? [.return] : []) { press in
            guard press.modifiers.isEmpty, let editor = NSApp.currentEvent?.window?.firstResponder as? NSTextView else { return .ignored }
            editor.insertNewlineIgnoringFieldEditor(nil)
            return .handled
        }
    }
}

/// One line, or several, of plain text in a box.
struct InputField: View {
    let name: String
    let placeholder: String
    @Binding var text: String
    var lines: ClosedRange<Int> = 1...1
    var fill: Color = Theme.card
    var isCode = false
    @FocusState private var isFocused: Bool

    var body: some View {
        TextField(name, text: $text, prompt: Text(verbatim: ""), axis: lines.upperBound > 1 ? .vertical : .horizontal)
            .lineLimit(lines)
            .hint(placeholder, isShown: text.isEmpty)
            .focused($isFocused)
            .returnAddsLine(lines.upperBound > 1)
            .modifier(FieldBox(isFocused: isFocused, fill: fill, isCode: isCode))
            .accessibilityLabel(name)
    }
}

/// A small title over a control.
struct Labeled<Content: View>: View {
    let name: String
    @ViewBuilder let content: Content

    init(_ name: String, @ViewBuilder content: () -> Content) {
        self.name = name
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(Theme.text(12, .semibold)).foregroundStyle(Theme.ink2)
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct Keycap: View {
    let keys: String
    var body: some View { Text(keys).font(Theme.text(11, .medium)).foregroundStyle(Theme.ink3).accessibilityHidden(true) }
}

// MARK: - Ticket fields

struct LabelPicker: View {
    let value: [TicketLabel]
    let onChange: ([TicketLabel]) -> Void

    var body: some View {
        HStack(spacing: 6) {
            ForEach(TicketLabel.allCases, id: \.self) { label in
                let isOn = value.contains(label)
                Button {
                    onChange(isOn ? value.filter { $0 != label } : TicketLabel.allCases.filter { value.contains($0) || $0 == label })
                } label: {
                    HStack(spacing: 6) {
                        LabelDot(label: label)
                        Text(label.name)
                        if isOn { Image(systemName: "checkmark").font(.system(size: 9, weight: .bold)) }
                    }
                    .font(Theme.text(12, .medium))
                    .foregroundStyle(isOn ? Theme.ink : Theme.ink2)
                    .padding(.horizontal, 10)
                    .frame(height: 26)
                    .background(isOn ? Theme.raised : .clear, in: Capsule())
                    .overlay(Capsule(style: .circular).strokeBorder(isOn ? Theme.color(label).opacity(0.6) : Theme.raised))
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }
}

struct PriorityPicker: View {
    @Binding var value: Priority

    var body: some View {
        Segmented(name: "Priority", options: Priority.allCases, value: $value, fills: true, title: \.name) { priority in
            HStack(spacing: 5) {
                PriorityGlyph(priority: priority)
                Text(priority.name)
            }
        }
    }
}

/// "Anyone free" and then the crew, each with a small portrait.
struct AgentPicker: View {
    let value: String?
    var isLocked = false
    let onChange: (String?) -> Void
    @Environment(Factory.self) private var factory

    var body: some View {
        ChipFlow(spacing: 6) {
            chip(nil, name: "Anyone free") {
                Image(systemName: "sparkles").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.ink3).frame(width: 18, height: 18)
            }
            ForEach(factory.agents.filter { $0.role == .worker }) { agent in
                chip(agent.id, name: agent.name) { JellyFace(look: agent.look, size: 18) }
            }
        }
        .disabled(isLocked)
        .opacity(isLocked ? 0.55 : 1)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Agent")
    }

    private func chip(_ id: String?, name: String, @ViewBuilder face: () -> some View) -> some View {
        let isOn = id == value
        return Button { onChange(id) } label: {
            HStack(spacing: 5) {
                face()
                Text(name).font(Theme.text(12, .medium)).foregroundStyle(isOn ? Theme.ink : Theme.ink2)
            }
            .padding(.leading, 5)
            .padding(.trailing, 10)
            .frame(height: 28)
            .background(isOn ? Theme.raised : .clear, in: Capsule())
            .overlay(Capsule(style: .circular).strokeBorder(isOn ? Theme.ink3 : Theme.raised))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Lays chips out in lines, like words.
struct ChipFlow: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let spots = place(subviews, width: proposal.width ?? .infinity)
        return CGSize(width: proposal.width ?? spots.map(\.maxX).max() ?? 0, height: spots.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, spot) in zip(subviews, place(subviews, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + spot.minX, y: bounds.minY + spot.minY), proposal: ProposedViewSize(spot.size))
        }
    }

    private func place(_ views: Subviews, width: CGFloat) -> [CGRect] {
        var x: CGFloat = 0, y: CGFloat = 0, tallest: CGFloat = 0
        return views.map { view in
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += tallest + spacing
                tallest = 0
            }
            defer {
                x += size.width + spacing
                tallest = max(tallest, size.height)
            }
            return CGRect(origin: CGPoint(x: x, y: y), size: size)
        }
    }
}

// MARK: - Claude choices

/// Model and thinking. Left alone they follow the default, and say what that is right now.
struct BrainPickers: View {
    @Binding var brain: BrainOverride
    let inherited: Inherited

    var body: some View {
        HStack(spacing: 10) {
            Labeled("Model") {
                PickMenu(value: brain.model?.name ?? inherited.modelName, note: brain.model == nil ? inherited.modelSource : nil, help: "Model", fills: true) {
                    Choices(options: [nil] + ClaudeModel.allCases.map(Optional.some), value: $brain.model) { model in
                        model.map { "\($0.name): \($0.about)" } ?? "\(inherited.modelSource.capitalizedFirst) (\(inherited.modelName))"
                    }
                }
            }
            Labeled("Thinking") {
                PickMenu(value: brain.thinking?.name ?? inherited.thinkingName, note: brain.thinking == nil ? inherited.thinkingSource : nil, help: "Thinking", fills: true) {
                    Choices(options: [nil] + Thinking.allCases.map(Optional.some), value: $brain.thinking) { level in
                        level?.name ?? "\(inherited.thinkingSource.capitalizedFirst) (\(inherited.thinkingName))"
                    }
                }
            }
        }
    }
}

private extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
