import SwiftUI

/// The project, the crew and the way around. Closed, it stays as a narrow rail, so every jelly still has a home to fly to.
struct Sidebar: View {
    static let openWidth: CGFloat = 256
    static let railWidth: CGFloat = 76

    @Environment(UIState.self) private var ui

    var body: some View {
        let isOpen = ui.isSidebarOpen
        VStack(spacing: 0) {
            top(isOpen)
            ProjectMenu(isOpen: isOpen).padding(.horizontal, isOpen ? 10 : 16).padding(.bottom, 8)
            VStack(spacing: 2) {
                SearchRow(isOpen: isOpen).padding(.bottom, 6)
                PageRow(page: .board, name: "Board", symbol: "rectangle.split.3x1", isOpen: isOpen)
                PageRow(page: .activity, name: "Activity", symbol: "waveform.path.ecg", isOpen: isOpen)
            }
            .padding(.horizontal, 10)
            crewTitle(isOpen)
            Crew(isOpen: isOpen)
            TroubleNote(isOpen: isOpen)
        }
        .frame(width: isOpen ? Self.openWidth : Self.railWidth)
        .background(Theme.rail)
        .overlay(alignment: .trailing) { Theme.line.frame(width: 1) }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Sidebar")
    }

    /// Leaves room for the traffic lights.
    private func top(_ isOpen: Bool) -> some View {
        HStack {
            Spacer()
            if isOpen { toggle(isOpen) }
        }
        .padding(.trailing, 10)
        .frame(height: 40)
        .background(WindowHandle())
    }

    private func toggle(_ isOpen: Bool) -> some View {
        IconButton(name: isOpen ? "Hide names (Control Command S)" : "Show names (Control Command S)", symbol: "sidebar.left", size: 26) {
            ui.toggleSidebar()
        }
    }

    @ViewBuilder private func crewTitle(_ isOpen: Bool) -> some View {
        let add = IconButton(name: "New agent", symbol: "plus", size: 24) { ui.sheet = .agent(nil) }
        if isOpen {
            HStack {
                Text("AGENTS").font(Theme.text(11, .semibold)).kerning(0.6).foregroundStyle(Theme.ink3).accessibilityAddTraits(.isHeader)
                Spacer()
                add
            }
            .padding(.leading, 18)
            .padding(.trailing, 12)
            .padding(.top, 14)
            .padding(.bottom, 4)
        } else {
            VStack(spacing: 2) {
                toggle(isOpen)
                add
            }
            .padding(.vertical, 6)
        }
    }
}

/// An empty stretch of window that moves it when dragged, like a title bar.
struct WindowHandle: View {
    var body: some View { Color.clear.contentShape(Rectangle()).gesture(WindowDragGesture()) }
}

private struct SearchRow: View {
    let isOpen: Bool
    @Environment(UIState.self) private var ui

    var body: some View {
        Button { ui.isJumping = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium))
                if isOpen {
                    Text("Jump to").font(Theme.text(13))
                    Spacer()
                    Keycap(keys: "\u{2318}K")
                }
            }
            .foregroundStyle(Theme.ink3)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 30)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Jump to a ticket or an agent (Command K)")
        .accessibilityLabel("Jump to a ticket or an agent")
    }
}

private struct PageRow: View {
    let page: UIState.Page
    let name: String
    let symbol: String
    let isOpen: Bool
    @Environment(UIState.self) private var ui
    @State private var isHovered = false

    var body: some View {
        let isOn = ui.page == page
        Button { ui.page = page } label: {
            HStack(spacing: 9) {
                Image(systemName: symbol).font(.system(size: 12, weight: .medium)).frame(width: 16)
                if isOpen {
                    Text(name).font(Theme.text(13, isOn ? .semibold : .medium))
                    Spacer()
                }
            }
            .foregroundStyle(isOn ? Theme.ink : Theme.ink2)
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 28)
            .background(isOn ? Theme.card : isHovered ? Theme.lane : .clear, in: RoundedRectangle(cornerRadius: Theme.controlRadius))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

private struct Crew: View {
    let isOpen: Bool
    @Environment(Factory.self) private var factory

    var body: some View {
        ScrollView {
            // Not lazy: a jelly needs its home on screen before it can fly back to it
            VStack(spacing: 2) {
                ForEach(factory.agents) { AgentRow(agent: $0, isOpen: isOpen).transition(.opacity) }
            }
            .padding(.horizontal, isOpen ? 8 : 0)
            .padding(.bottom, 10)
            // The full width of the rail, or the badges at the jellies' corners would be cut off
            .frame(maxWidth: .infinity)
            .animation(Theme.reflow, value: factory.agents.map(\.id))
        }
        .scrollIndicators(.never)
    }
}

/// Only there when something keeps every agent from working.
private struct TroubleNote: View {
    let isOpen: Bool
    @Environment(Lobby.self) private var lobby
    @Environment(Factory.self) private var factory

    var body: some View {
        if let (symbol, title, words) = trouble {
            VStack(alignment: .leading, spacing: 3) {
                Theme.line.frame(height: 1).padding(.bottom, 8)
                if isOpen {
                    Label(title, systemImage: symbol).font(Theme.text(12, .semibold)).foregroundStyle(Theme.warn).padding(.horizontal, 18)
                    Text(words).font(Theme.text(11)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 18).padding(.bottom, factory.trouble == nil ? 12 : 6)
                    if factory.trouble != nil {
                        Button("Try again", action: tryAgain).buttonStyle(SoftButton()).padding(.horizontal, 18).padding(.bottom, 12)
                    }
                } else {
                    Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.warn).frame(maxWidth: .infinity, minHeight: 28)
                        .padding(.bottom, 8).help("\(title). \(words)").accessibilityLabel("\(title). \(words)")
                }
            }
        }
    }

    private func tryAgain() {
        factory.tryClaudeAgain()
        Task { await lobby.clis.look() }
    }

    private var trouble: (String, String, String)? {
        if let found = lobby.clis.found, found[.claude] == nil {
            return ("exclamationmark.triangle.fill", "Claude Code is missing", "Agents need it. Install it from claude.com/claude-code.")
        }
        if let words = factory.trouble { return ("exclamationmark.triangle.fill", "Agents cannot work", words) }
        if factory.isLimited, let until = factory.limitedUntil {
            return ("hourglass", "Plan limit reached", "Work goes on by itself \(Words.moment(until, now: Date())).")
        }
        return lobby.store.problem.map { ("exclamationmark.triangle.fill", "Not saved", $0) }
    }
}
