import SwiftUI

/// Where a project's work starts and where its pull requests go.
struct BasePicker: View {
    let project: Project
    @Binding var value: String
    @Environment(Lobby.self) private var lobby
    @State private var branches: [String] = []

    var body: some View {
        PickMenu(value: value, help: "Branch that work starts from", fills: true) {
            Choices(options: branches.contains(value) ? branches : [value] + branches, value: $value) { $0 }
        }
        .task(id: project.root) { branches = await lobby.lookups.branches(project) }
    }
}

/// What the sheet for a new project and the settings both say.
enum ProjectWords {
    static let setup = "Runs once in every ticket's own copy of the project, with your logins, before an agent gets it. Copies come without installed packages and files like .env. Empty skips it."
    static let check = "Runs in the ticket's copy whenever an agent is done, without network. If it fails, the agent puts it right. Empty skips it."
    static let localServers = "Agents can start a server for their tests, and reach whatever else runs on this Mac: databases, browser tools, test chains. Off closes all of it, also for the check command. Counts from an agent's next run."
    static let commands = "Agents' commands go through without asking you. They run in the sandbox either way. New websites still ask, and pushing and merging stay closed to agents."
}

/// Everything the user may want to know before agents work here: GitHub, Claude, and what Claude will read.
struct ProjectFacts: View {
    let project: Project
    @Environment(Lobby.self) private var lobby
    @State private var gitHubProblem: String?
    @State private var hasAskedGitHub = false
    @State private var memory: ClaudeMemory?
    @State private var obstacle: String?
    @State private var round = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            gitHub
            line
            claude
            line
            MemoryList(memory: memory, obstacle: obstacle)
        }
        .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
        .task(id: "\(project.gitHub ?? "") \(round)") {
            hasAskedGitHub = false
            gitHubProblem = await lobby.lookups.gitHubProblem(project)
            hasAskedGitHub = true
        }
        .task(id: project.root) {
            let root = project.root
            (memory, obstacle) = await Task.detached { (ClaudeMemory.find(root: root), ProjectSettings.obstacle(root: root, worktree: root)) }.value
        }
        .task { await lobby.clis.look() }
    }

    private var line: some View { Theme.line.frame(height: 1).padding(.leading, 40) }

    @ViewBuilder private var gitHub: some View {
        if let name = project.gitHub {
            let words = gitHubProblem ?? (hasAskedGitHub ? "Agents' work becomes pull requests here. Only you merge them. For a second lock, protect \(project.baseBranch) in the repository's settings on GitHub." : "Asking GitHub")
            FactRow(symbol: gitHubProblem == nil ? "arrow.triangle.pull" : "exclamationmark.triangle.fill", title: name, words: words, isBad: gitHubProblem != nil) {
                if gitHubProblem != nil { Button("Check again") { round += 1 }.buttonStyle(SoftButton()) }
            }
        } else if let host = project.otherHost {
            FactRow(symbol: "server.rack", title: "On \(host)", words: "Pull requests only work with GitHub so far. Finished work is merged into \(project.baseBranch) on this Mac, after you say yes, and you push it yourself.") {}
        } else {
            FactRow(symbol: "desktopcomputer", title: "Not on GitHub", words: "Finished work is merged into \(project.baseBranch) on this Mac, after you say yes.") {}
        }
    }

    @ViewBuilder private var claude: some View {
        if let found = lobby.clis.found {
            if let claude = found[.claude] {
                FactRow(symbol: "terminal", title: "Claude Code" + (claude.version.map { " \($0)" } ?? ""), words: "Agents run on your Claude plan, in a sandbox and without your hooks. \(project.allowsLocalServers == false ? "Servers on this Mac are closed to them." : "They can reach servers that run on this Mac.")") {}
            } else {
                FactRow(symbol: "exclamationmark.triangle.fill", title: "Claude Code is not installed", words: "Agents need it. Install it from claude.com/claude-code.", isBad: true) {}
            }
        } else {
            FactRow(symbol: "terminal", title: "Claude Code", words: "Looking for it") {}
        }
    }
}

struct FactRow<Control: View>: View {
    let symbol: String
    let title: String
    let words: String
    var isBad = false
    @ViewBuilder let control: Control

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(isBad ? Theme.warn : Theme.ink3).frame(width: 18)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(Theme.text(13, .medium)).foregroundStyle(isBad ? Theme.warn : Theme.ink).textSelection(.enabled)
                Text(words).font(Theme.text(12)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
    }
}

/// What Claude has read before it starts on a ticket. Names and counts only.
struct MemoryList: View {
    /// nil while it is being looked up.
    let memory: ClaudeMemory?
    /// Why the project's own Claude settings are left out.
    let obstacle: String?

    var body: some View {
        FactRow(symbol: "brain", title: title, words: words) {}
        if let memory, !memory.instructions.isEmpty || !memory.folders.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(memory.instructions, id: \.path) { row($0.short, "") }
                ForEach(memory.folders) { row("Notes saved for \($0.savedFor.short)", $0.notes.of("note")) }
            }
            .padding(.leading, 40).padding(.trailing, 14).padding(.bottom, 11)
        }
        if let obstacle {
            Text("This project's own Claude settings are left out for agents, because \(obstacle). Its instructions are read all the same.")
                .font(Theme.text(12)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 40).padding(.trailing, 14).padding(.bottom, 11)
        }
    }

    private var title: String {
        guard let memory else { return "Memory" }
        let notes = memory.folders.reduce(0) { $0 + $1.notes }
        let parts = [(notes, "note"), (memory.instructions.count, "instruction file")].filter { $0.0 > 0 }.map { $0.0.of($0.1) }
        return parts.isEmpty ? "No memory yet" : parts.joined(separator: " and ")
    }

    private var words: String {
        guard let memory else { return "Looking for what Claude knows" }
        return memory.folders.isEmpty && memory.instructions.isEmpty ? "Claude has saved nothing for this folder or the ones above it."
            : "Agents know what Claude knows here in your Terminal."
    }

    private func row(_ name: String, _ count: String) -> some View {
        HStack(spacing: 8) {
            Text(name).truncationMode(.middle)
            Spacer(minLength: 8)
            Text(count).foregroundStyle(Theme.ink3).fixedSize()
        }
        .font(Theme.text(12)).foregroundStyle(Theme.ink2).lineLimit(1)
    }
}
