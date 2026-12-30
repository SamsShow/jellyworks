import SwiftUI

/// The menu bar. `WindowWatch` has it refreshed before a shortcut is looked up.
struct MenuBar: Commands {
    let lobby: Lobby

    var body: some Commands {
        let factory = lobby.session?.factory, ui = lobby.session?.ui
        let isCalm = !lobby.isCovered && lobby.closing == nil
        let isFree = isCalm && ui?.isCovered == false
        let open = isFree ? ui?.openTicketID.flatMap { factory?.ticket($0) } : nil
        let focused = isFree && ui?.page == .board ? ui?.focusedCardID.flatMap { factory?.ticket($0) } : nil
        let ticket = open ?? focused
        // The keys that move or delete a card mean the one with the ring, and never one while another is open
        let card = open == nil || open === focused ? focused : nil

        CommandGroup(replacing: .newItem) {
            Group {
                Button("New Ticket") { ui?.sheet = .newTicket }.keyboardShortcut("n")
                Button("New Agent") { ui?.sheet = .agent(nil) }.keyboardShortcut("n", modifiers: [.command, .shift])
            }
            .disabled(!isFree)
            Divider()
            Group {
                Button("Choose a Folder") { lobby.chooseFolder() }.keyboardShortcut("o")
                Menu("Recent Projects") { RecentProjects.list(lobby) }.disabled(lobby.store.projects.isEmpty)
            }
            .disabled(!isCalm || ui?.isCovered == true)
        }
        CommandGroup(after: .textEditing) {
            Divider()
            Group {
                Button("Search Tickets") { ui?.search() }.keyboardShortcut("f")
                Button("Jump To") { ui?.isJumping = true }.keyboardShortcut("k")
            }
            .disabled(!isFree)
        }
        CommandGroup(replacing: .sidebar) {
            Group {
                Button("Board") { ui?.page = .board }.keyboardShortcut("1")
                Button("Activity") { ui?.page = .activity }.keyboardShortcut("2")
                Divider()
                Button(ui?.isSidebarOpen == false ? "Show Names in Sidebar" : "Hide Names in Sidebar") { ui?.toggleSidebar() }
                    .keyboardShortcut("s", modifiers: [.command, .control])
            }
            .disabled(!isFree)
        }
        CommandMenu("Ticket") {
            Button("Open") { ui?.openTicketID = card?.id }.disabled(card == nil)
            Button("Next That Needs You") { factory.map { ui?.showNext(of: $0.waitingForUser) } }
                .keyboardShortcut("u")
                .disabled(!isFree || factory?.waitingForUser.isEmpty != false)
            Divider()
            Button("Start Agent") { ticket.map { factory?.start($0.id) } }
                .keyboardShortcut("r")
                .disabled(ticket.flatMap { factory?.canStart($0) } != true)
            Button(ticket?.stage == .queued ? "Leave the Queue" : "Stop Agent") { ticket.map { factory?.stop($0.id) } }
                .keyboardShortcut(".")
                .disabled(ticket.flatMap { factory?.canStop($0) } != true)
            // Opens the question and does nothing else
            Button("Approve and Merge") { ticket.map { ui?.askToMerge($0) } }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(ticket?.status != .review)
            Button("Bring Up to Date") { ticket.map { factory?.bringUpToDate($0.id) } }
                .disabled(ticket.flatMap { factory?.canBringUpToDate($0) } != true)
            Button("Compact Now") { ticket.map { factory?.compact($0.id) } }
                .keyboardShortcut("k", modifiers: [.command, .shift])
                .disabled(ticket.flatMap { factory?.canCompact($0) } != true)
            Divider()
            // Only with a card focused, so these keys still move the cursor while somebody is typing
            Group {
                move("Move Up", .up, .upArrow, card)
                move("Move Down", .down, .downArrow, card)
                move("Move Left", .left, .leftArrow, card)
                move("Move Right", .right, .rightArrow, card)
                Divider()
                Button("Delete Ticket") { card.map { ui?.confirmation = .deleteTicket($0.id) } }.keyboardShortcut(.delete)
            }
            .disabled(card == nil)
        }
        CommandMenu("Floor") {
            if let factory {
                Button(factory.settings.running ? "Pause" : "Resume") { factory.updateSettings { $0.running.toggle() } }
                    .keyboardShortcut(.space, modifiers: [])
                Toggle("Autopilot", isOn: factory.binding(\.autopilot)).keyboardShortcut("a", modifiers: [.command, .shift])
                Picker("Autopilot Keeps Busy", selection: factory.binding(\.maxParallel)) {
                    ForEach(1...8, id: \.self) { Text("\($0)").tag($0) }
                }
                Divider()
            }
            Picker("Default Model", selection: lobby.brain(\.model)) {
                ForEach(ClaudeModel.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            Picker("Default Thinking", selection: lobby.brain(\.thinking)) {
                ForEach(Thinking.allCases, id: \.self) { Text($0.name).tag($0) }
            }
        }
    }

    private func move(_ name: String, _ direction: MoveCommandDirection, _ key: KeyEquivalent, _ ticket: Ticket?) -> some View {
        Button(name) {
            guard let ticket, let session = lobby.session else { return }
            session.ui.step(ticket, direction, in: session.factory)
            // In a new lane it is a new view, so the keyboard has to be handed over
            session.ui.cardToFocus = ticket.id
        }
        .keyboardShortcut(key)
    }
}
