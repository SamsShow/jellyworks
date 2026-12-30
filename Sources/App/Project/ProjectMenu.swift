import SwiftUI

/// The open project, at the top of the sidebar, and the way to every other one.
struct ProjectMenu: View {
    let isOpen: Bool
    @Environment(Lobby.self) private var lobby
    @Environment(Factory.self) private var factory
    @Environment(\.openSettings) private var openSettings
    @State private var isHovered = false

    var body: some View {
        let project = factory.project
        Menu { items(project) } label: {
            HStack(spacing: 10) {
                ProjectTile(project: project, side: isOpen ? 30 : 34)
                if isOpen {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(project.name).font(Theme.text(14, .bold)).foregroundStyle(Theme.ink)
                        Text(project.gitHub ?? "On this Mac").font(Theme.text(11)).foregroundStyle(Theme.ink3).truncationMode(.middle)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.ink3)
                }
            }
            .lineLimit(1)
            .padding(.horizontal, isOpen ? 8 : 4)
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(isHovered ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .onHover { isHovered = $0 }
        .help("\(project.name), \(project.root.short)")
        .accessibilityLabel("Project")
        .accessibilityValue(project.name)
    }

    @ViewBuilder private func items(_ project: Project) -> some View {
        RecentProjects()
        Divider()
        Button("Choose a folder") { lobby.chooseFolder() }
        Divider()
        Button("Project settings") {
            lobby.settingsPage = .project
            openSettings()
        }
        Button("Show in Finder") { Finder.show(project.root) }
        Divider()
        Button("Forget \(project.name)") { lobby.askToForget(project) }
    }
}

/// The projects as menu items, with a check mark on the open one.
struct RecentProjects: View {
    private static let most = 10
    @Environment(Lobby.self) private var lobby

    var body: some View { items(lobby) }

    /// The menu bar has no environment, so it hands the lobby over itself.
    static func list(_ lobby: Lobby) -> some View { RecentProjects().items(lobby) }

    private func items(_ lobby: Lobby) -> some View {
        let projects = Array(lobby.store.projects.prefix(Self.most))
        return ForEach(projects) { project in
            let isTwin = projects.contains { $0.id != project.id && $0.name == project.name }
            Toggle(isTwin ? "\(project.name), \(project.root.deletingLastPathComponent().short)" : project.name, isOn: Binding {
                lobby.session?.factory.project.id == project.id
            } set: { _ in lobby.open(project) })
        }
    }
}
