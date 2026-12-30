import SwiftUI

/// The first thing anybody sees, and what is left when no project is open: the crew, waiting for a place to work.
struct WelcomeView: View {
    /// A folder is held over the window.
    let isTargeted: Bool
    @Environment(Lobby.self) private var lobby

    var body: some View {
        ZStack {
            EmptyLanes()
            VStack(spacing: 0) {
                WaitingCrew(isExcited: isTargeted).padding(.bottom, -9).zIndex(1)
                VStack(spacing: 0) {
                    invitation
                    if !lobby.store.projects.isEmpty { recent }
                }
                .frame(width: 480)
                .background(Theme.lane, in: RoundedRectangle(cornerRadius: 18))
                .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(isTargeted ? Theme.color(.review) : Theme.line, lineWidth: isTargeted ? 2 : 1))
            }
            .padding(.top, 12)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(WindowHandle())
    }

    private var invitation: some View {
        VStack(spacing: 0) {
            Text(isTargeted ? "Drop it here" : "Where do we work?")
                .font(Theme.text(24, .bold)).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            Text("Choose a project's folder. The jellies work on it with Claude, every ticket in its own copy. They open pull requests, and you merge.")
                .font(Theme.text(13)).foregroundStyle(Theme.ink2).multilineTextAlignment(.center).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 8).padding(.horizontal, 12)
            Button { lobby.chooseFolder() } label: {
                Label("Choose a folder", systemImage: "folder").font(Theme.text(14, .semibold)).padding(.horizontal, 10)
            }
            .buttonStyle(SoftButton(tone: .primary, height: 38))
            .help("Choose a folder (Command O)")
            .padding(.top, 18)
            Text("or drop one on this window").font(Theme.text(12)).foregroundStyle(Theme.ink3).padding(.top, 9)
            if let problem = lobby.store.problem {
                Text(problem).font(Theme.text(12)).foregroundStyle(Theme.warn).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            }
        }
        .padding(.horizontal, 28).padding(.top, 30).padding(.bottom, 24)
        .frame(maxWidth: .infinity)
    }

    private var recent: some View {
        VStack(alignment: .leading, spacing: 0) {
            Theme.line.frame(height: 1)
            Text("RECENT").font(Theme.text(11, .semibold)).kerning(0.6).foregroundStyle(Theme.ink3)
                .padding(.leading, 20).padding(.top, 13).padding(.bottom, 5).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 1) {
                    ForEach(lobby.store.projects) { RecentRow(project: $0) }
                }
                .padding(.horizontal, 8).padding(.bottom, 10)
            }
            .scrollIndicators(.never)
            .frame(height: min(CGFloat(lobby.store.projects.count) * 47 + 10, 212))
        }
    }
}

private struct RecentRow: View {
    let project: Project
    @Environment(Lobby.self) private var lobby
    @State private var isHovered = false

    var body: some View {
        let isMissing = lobby.store.isMissing(project)
        Button { lobby.open(project) } label: {
            HStack(spacing: 11) {
                ProjectTile(project: project, side: 30).opacity(isMissing ? 0.45 : 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(project.name).font(Theme.text(13, .semibold)).foregroundStyle(isMissing ? Theme.ink2 : Theme.ink)
                    Text(isMissing ? "Not there right now: \(project.root.short)" : project.root.short)
                        .font(Theme.text(12)).foregroundStyle(Theme.ink3).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if isHovered { Image(systemName: "arrow.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.ink3) }
            }
            .lineLimit(1)
            .padding(.horizontal, 12).frame(height: 46)
            .background(isHovered ? Theme.card : .clear, in: RoundedRectangle(cornerRadius: 10))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Show in Finder") { Finder.show(project.root) }.disabled(isMissing)
            Button("Forget it") { lobby.askToForget(project) }
        }
    }
}

/// Four lanes with nothing in them, far in the back.
private struct EmptyLanes: View {
    var body: some View {
        HStack(spacing: 10) {
            ForEach(0..<4, id: \.self) { _ in
                RoundedRectangle(cornerRadius: Theme.laneRadius)
                    .fill(LinearGradient(colors: [Theme.lane.opacity(0.75), Theme.lane.opacity(0.1)], startPoint: .top, endPoint: .bottom))
            }
        }
        .padding(.horizontal, 14).padding(.top, 52).padding(.bottom, 14)
        .accessibilityHidden(true)
    }
}

/// Five of the crew on the edge of the panel. They watch the pointer, and now and then one cannot keep still.
private struct WaitingCrew: View {
    let isExcited: Bool
    @State private var hops = [0, 0, 0, 0, 0]
    @State private var airborne: Int?

    private static let looks = [
        JellyLook(color: .cherry, shape: .drop, accessory: .sprout),
        JellyLook(color: .mint, shape: .bean, accessory: .headphones),
        JellyLook(color: .lemon, shape: .cube, accessory: .cap),
        JellyLook(color: .grape, shape: .gumdrop, accessory: .antenna),
        JellyLook(color: .berry, shape: .bun, accessory: .star),
    ]
    private static let sizes: [CGFloat] = [70, 80, 92, 80, 70]

    var body: some View {
        HStack(alignment: .bottom, spacing: 5) {
            ForEach(Self.looks.indices, id: \.self) { index in
                JellyView(look: Self.looks[index], mood: isExcited ? .celebrate : airborne == index ? .happy : .idle, size: Self.sizes[index],
                          watchesPointer: true, seed: "welcome \(index)") { hop(index) }
                    .keyframeAnimator(initialValue: Hop(), trigger: hops[index]) { jelly, hop in
                        jelly.scaleEffect(x: 2 - hop.height, y: hop.height, anchor: .bottom).offset(y: -hop.rise)
                    } keyframes: { _ in
                        KeyframeTrack(\.rise) {
                            LinearKeyframe(0, duration: 0.12)
                            CubicKeyframe(34, duration: 0.24)
                            CubicKeyframe(0, duration: 0.22)
                        }
                        KeyframeTrack(\.height) {
                            CubicKeyframe(0.86, duration: 0.12)
                            CubicKeyframe(1.07, duration: 0.2)
                            CubicKeyframe(1, duration: 0.24)
                            CubicKeyframe(0.9, duration: 0.08)
                            SpringKeyframe(1, duration: 0.4, spring: .bouncy)
                        }
                    }
            }
        }
        .task(id: isExcited) {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(isExcited ? 0.35 : .random(in: 1.4...3)))
                if !Task.isCancelled { hop(.random(in: 0..<Self.looks.count)) }
            }
        }
    }

    private struct Hop {
        var rise: CGFloat = 0
        var height: CGFloat = 1
    }

    private func hop(_ index: Int) {
        guard !Theme.reduceMotion, airborne != index else { return }
        hops[index] += 1
        airborne = index
        Task {
            try? await Task.sleep(for: .seconds(0.7))
            if airborne == index { airborne = nil }
        }
    }
}

/// The first letter on a colour that stays the same for a project.
struct ProjectTile: View {
    let project: Project
    var side: CGFloat = 28

    var body: some View {
        let colors = JellyColor.allCases
        // Not hashValue, which is another one at every start
        let color = colors[project.id.utf8.reduce(0) { ($0 &* 31 &+ Int($1)) & 0xFFFF } % colors.count]
        Text(project.name.prefix(1).uppercased())
            .font(Theme.text(side * 0.5, .bold))
            .foregroundStyle(Theme.floor)
            .frame(width: side, height: side)
            .background(Color(nsColor: JellyPalette.colors(for: color).base), in: RoundedRectangle(cornerRadius: side * 0.28))
            .accessibilityHidden(true)
    }
}
