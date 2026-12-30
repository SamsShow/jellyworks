import SwiftUI

/// What the folder turned out to be, and the one thing to decide about it.
struct FoundSheet: View {
    @Environment(Lobby.self) private var lobby

    var body: some View {
        switch lobby.found {
        case .repository(let project): OpenSheet(project: project).id(project.id)
        case .several(let folder, let inside): SeveralSheet(folder: folder, inside: inside)
        case .plain(let plain): PlainSheet(plain: plain)
        case .problem(let folder, let words): ProblemSheet(folder: folder, words: words)
        // On its way out
        case nil: Color.clear.frame(width: 1, height: 1)
        }
    }
}

/// A repository nobody has opened here before.
private struct OpenSheet: View {
    let project: Project
    @Environment(Lobby.self) private var lobby
    @State private var name: String
    @State private var base: String
    @State private var setup: String
    @State private var check: String
    @State private var isLocalOpen: Bool

    init(project: Project) {
        self.project = project
        _name = State(initialValue: project.name)
        _base = State(initialValue: project.baseBranch)
        _setup = State(initialValue: project.setupCommand ?? "")
        _check = State(initialValue: project.checkCommand ?? "")
        _isLocalOpen = State(initialValue: project.allowsLocalServers != false)
    }

    var body: some View {
        SheetFrame(title: "Open \(project.name)", width: 560) {
            Text(project.root.short + (lobby.hasOldBoard(project) ? ". You had this one open before, and its board comes back." : ""))
                .font(Theme.text(12)).foregroundStyle(Theme.ink3).textSelection(.enabled).padding(.top, -12)
            HStack(alignment: .top, spacing: 14) {
                InputField(name: "Name", placeholder: project.name, text: $name).labeled("Name")
                BasePicker(project: project, value: $base).labeled("Work starts from")
            }
            Labeled("Get a new copy ready") {
                InputField(name: "Setup command", placeholder: "For example npm ci", text: $setup, isCode: true)
                hint(ProjectWords.setup)
            }
            Labeled("Check before a review") {
                InputField(name: "Check command", placeholder: "For example npm test", text: $check, isCode: true)
                hint(ProjectWords.check)
            }
            Labeled("Servers on this Mac") {
                Toggle(isOn: $isLocalOpen) { Text("Agents can reach them") }.toggleStyle(SmallSwitch())
                hint(ProjectWords.localServers)
            }
            ProjectFacts(project: chosen)
        } actions: {
            Spacer()
            Button("Cancel") { lobby.found = nil }.buttonStyle(SoftButton(tone: .plain)).keyboardShortcut(.cancelAction)
            Button("Open project", action: open).buttonStyle(SoftButton(tone: .primary)).keyboardShortcut(.defaultAction)
        }
    }

    private func hint(_ text: String) -> some View {
        Text(text).font(Theme.text(12)).foregroundStyle(Theme.ink3).fixedSize(horizontal: false, vertical: true)
    }

    private var chosen: Project {
        var chosen = project
        chosen.name = name.trimmed.isEmpty ? project.name : name.trimmed
        chosen.baseBranch = base
        chosen.setupCommand = setup.trimmed.isEmpty ? nil : setup.trimmed
        chosen.checkCommand = check.trimmed.isEmpty ? nil : check.trimmed
        chosen.allowsLocalServers = isLocalOpen ? nil : false
        return chosen
    }

    private func open() { lobby.add(chosen) }
}

/// A folder of projects, such as ~/Projects.
private struct SeveralSheet: View {
    let folder: URL
    let inside: [URL]
    @Environment(Lobby.self) private var lobby
    @State private var query = ""

    var body: some View {
        let hits = inside.filter { query.trimmed.isEmpty || $0.lastPathComponent.localizedCaseInsensitiveContains(query.trimmed) }
        SheetFrame(title: "Which project?", width: 440) {
            Text("\(folder.short) has \(inside.count.of("project")) in it. Each one has a board of its own.")
                .font(Theme.text(13)).foregroundStyle(Theme.ink2).padding(.top, -8)
            if inside.count > 8 { InputField(name: "Search", placeholder: "Search", text: $query) }
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(hits, id: \.self) { FolderRow(folder: $0) }
                    if hits.isEmpty { Text("Nothing by that name").font(Theme.text(13)).foregroundStyle(Theme.ink3).padding(.top, 20) }
                }
                .padding(6)
            }
            .frame(height: min(CGFloat(inside.count) * 37 + 12, 308))
            .background(Theme.rail, in: RoundedRectangle(cornerRadius: 12))
        } actions: {
            Button("Choose another folder") { lobby.chooseFolder() }.buttonStyle(SoftButton(tone: .plain))
            Spacer()
            Button("Cancel") { lobby.found = nil }.buttonStyle(SoftButton()).keyboardShortcut(.cancelAction)
        }
    }
}

private struct FolderRow: View {
    let folder: URL
    @Environment(Lobby.self) private var lobby
    @State private var isHovered = false

    var body: some View {
        Button { lobby.look(at: folder) } label: {
            HStack(spacing: 9) {
                Image(systemName: "folder").font(.system(size: 12)).foregroundStyle(Theme.ink3).frame(width: 18)
                Text(folder.lastPathComponent).font(Theme.text(13, .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                Spacer(minLength: 0)
                if lobby.looking == folder { DotMatrix(isMoving: true) }
            }
            .padding(.horizontal, 10).frame(height: 36)
            .background(isHovered ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

/// No git here yet.
private struct PlainSheet: View {
    private static let shown = 6
    let plain: PlainFolder
    @Environment(Lobby.self) private var lobby
    @State private var leavesSecrets = true
    @State private var leavesHeavy = true
    @State private var isWorking = false
    @State private var problem: String?

    var body: some View {
        SheetFrame(title: "\(plain.folder.lastPathComponent) has no git yet", width: 480) {
            words("Every ticket gets its own branch and its own copy of the project, and that takes git. Setting it up makes a first commit on this Mac. Nothing is sent anywhere.")
                .padding(.top, -8)
            fact("doc.on.doc", plain.files == 0 ? "The folder is empty, so the first commit is too" : "\(committed.of("file")) in the first commit", Theme.ink)
            if !plain.heavy.isEmpty { heavy }
            if !secretFiles.isEmpty { secrets }
            if let problem { Text(problem).font(Theme.text(12)).foregroundStyle(Theme.bad).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
        } actions: {
            if isWorking {
                DotMatrix(isMoving: true)
                Text("Setting up git").font(Theme.text(12, .medium)).foregroundStyle(Theme.ink2)
            }
            Spacer()
            Button("Cancel") { lobby.found = nil }.buttonStyle(SoftButton(tone: .plain)).keyboardShortcut(.cancelAction).disabled(isWorking)
            Button("Set up git", action: setUp).buttonStyle(SoftButton(tone: .primary)).disabled(isWorking)
        }
        .interactiveDismissDisabled(isWorking)
    }

    private var committed: Int { plain.committed(withoutSecrets: leavesSecrets, withoutHeavy: leavesHeavy) }
    /// What is left out as a folder needs no question of its own.
    private var secretFiles: [String] { plain.secrets(withoutHeavy: leavesHeavy) }

    private var heavy: some View {
        part("shippingbox", "Filled by tools, not by you", Theme.ink, Theme.rail,
             lines: plain.heavy.map { "\($0.path): \($0.files.of("file"))" }, isLeftOut: $leavesHeavy)
    }

    private var secrets: some View {
        part("key.fill", secretFiles.count == 1 ? "1 file looks like it holds a secret" : "\(secretFiles.count) files look like they hold secrets", Theme.warn, Theme.warnBack,
             lines: secretFiles, isLeftOut: $leavesSecrets)
    }

    private func part(_ symbol: String, _ title: String, _ color: Color, _ back: Color, lines: [String], isLeftOut: Binding<Bool>) -> some View {
        VStack(alignment: .leading, spacing: 9) {
            fact(symbol, title, color)
            VStack(alignment: .leading, spacing: 3) {
                ForEach(lines.prefix(Self.shown), id: \.self) {
                    Text($0).font(Theme.mono(11)).foregroundStyle(Theme.ink2).lineLimit(1).truncationMode(.middle)
                }
                if lines.count > Self.shown { Text("and \(lines.count - Self.shown) more").font(Theme.text(12)).foregroundStyle(Theme.ink3) }
            }
            .padding(.leading, 26)
            Toggle(isOn: isLeftOut) { Text("Keep them out of git") }.toggleStyle(SmallSwitch()).padding(.leading, 26)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(back, in: RoundedRectangle(cornerRadius: 12))
    }

    private func fact(_ symbol: String, _ text: String, _ color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(color).frame(width: 18)
            Text(text).font(Theme.text(13, .medium)).foregroundStyle(color)
        }
    }

    private func words(_ text: String) -> some View {
        Text(text).font(Theme.text(13)).foregroundStyle(Theme.ink2).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }

    private func setUp() {
        isWorking = true
        problem = nil
        Task {
            do {
                lobby.found = .repository(try await FolderInspector.setUp(plain, leavingOut: plain.leftOut(secrets: leavesSecrets, heavy: leavesHeavy)))
            } catch {
                problem = error.words
                isWorking = false
            }
        }
    }
}

private struct ProblemSheet: View {
    let folder: URL
    let words: String
    @Environment(Lobby.self) private var lobby

    var body: some View {
        SheetFrame(title: "This folder does not work", width: 440) {
            HStack(alignment: .top, spacing: 16) {
                JellyView(look: JellyLook(color: .peach, shape: .gumdrop, accessory: .none), mood: .worried, size: 72, seed: "problem").padding(.top, 6)
                VStack(alignment: .leading, spacing: 6) {
                    Text(words).font(Theme.text(13)).foregroundStyle(Theme.ink).lineSpacing(2).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    Text(folder.short).font(Theme.text(12)).foregroundStyle(Theme.ink3).lineLimit(2).truncationMode(.middle)
                }
            }
        } actions: {
            Spacer()
            Button("Cancel") { lobby.found = nil }.buttonStyle(SoftButton(tone: .plain)).keyboardShortcut(.cancelAction)
            Button("Choose another folder") { lobby.chooseFolder() }.buttonStyle(SoftButton(tone: .primary)).keyboardShortcut(.defaultAction)
        }
    }
}

extension View {
    /// The same small title over it as `Labeled`.
    func labeled(_ name: String) -> some View { Labeled(name) { self } }
}
