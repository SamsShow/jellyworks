import SwiftUI

/// A ticket's change, file by file, to read before saying yes to it.
struct ChangeView: View {
    /// Lines beyond this are not drawn. Whoever wants all of a change that large reads it in an editor or on GitHub.
    private static let mostLines = 6000
    let ticket: Ticket
    var height: CGFloat
    @Environment(Factory.self) private var factory
    @State private var change: DiffText?
    @State private var problem: String?

    var body: some View {
        Group {
            if let change {
                if change.files.isEmpty { note("There is no change in it.") } else { files(change) }
            } else if let problem {
                note("The change could not be read. \(problem)")
            } else {
                DotMatrix(isMoving: true).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(height: height)
        .background(Theme.floor, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.line))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        // Read again when there is a new commit
        .task(id: factory.flow(ticket).head) {
            do { (change, problem) = (try await factory.change(of: ticket), nil) } catch { if !Task.isCancelled { problem = error.words } }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(Theme.text(12.5)).foregroundStyle(Theme.ink2).padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private struct Row: Identifiable {
        enum What { case file(DiffText.File), line(DiffText.Line) }
        var id: Int
        var what: What
    }

    private func rows(_ change: DiffText) -> [Row] {
        var rows: [Row] = []
        for file in change.files {
            guard rows.count < Self.mostLines else { break }
            rows.append(Row(id: rows.count, what: .file(file)))
            for line in file.lines.prefix(Self.mostLines - rows.count) { rows.append(Row(id: rows.count, what: .line(line))) }
        }
        return rows
    }

    private func files(_ change: DiffText) -> some View {
        let rows = rows(change), isCut = change.isCut || rows.count >= Self.mostLines
        return ScrollView(.vertical) {
            // Lazy, because a change can have thousands of lines
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    switch row.what {
                    case .file(let file): title(file)
                    case .line(let line): self.line(line)
                    }
                }
                if isCut { Text("The change goes on. Read the rest in its folder or on GitHub.").font(Theme.text(12)).foregroundStyle(Theme.warn).padding(12) }
            }
            .textSelection(.enabled)
            .padding(.bottom, 8)
        }
        .accessibilityLabel("The change, \(change.files.count.of("file"))")
    }

    private func title(_ file: DiffText.File) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: file.name).font(Theme.mono(12)).fontWeight(.semibold).foregroundStyle(ServerFiles.contains(file.name) ? Theme.warn : Theme.ink)
                .lineLimit(1).truncationMode(.head)
            Spacer(minLength: 8)
            Text(verbatim: "+\(file.added)").font(Theme.mono(11)).foregroundStyle(Theme.good)
            Text(verbatim: "\u{2212}\(file.removed)").font(Theme.mono(11)).foregroundStyle(Theme.bad)
        }
        .padding(.horizontal, 12).frame(height: 30).background(Theme.card).padding(.top, 8)
    }

    private func line(_ line: DiffText.Line) -> some View {
        let (sign, color, back): (String, Color, Color) = switch line.kind {
        case .added: ("+", Theme.good, Theme.good.opacity(0.1))
        case .removed: ("\u{2212}", Theme.bad, Theme.bad.opacity(0.1))
        case .same: (" ", Theme.ink2, .clear)
        case .place, .note: (" ", Theme.ink3, .clear)
        }
        return HStack(alignment: .top, spacing: 6) {
            Text(verbatim: sign).foregroundStyle(color).frame(width: 9)
            // A line without an end, as in packed files, would hold up drawing
            Text(verbatim: String(line.text.prefix(600))).foregroundStyle(line.kind == .same ? Theme.ink2 : line.kind == .added || line.kind == .removed ? Theme.ink : Theme.ink3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Theme.mono(11))
        .padding(.horizontal, 8).padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(back)
    }
}

struct ChangeSheet: View {
    let ticket: Ticket
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: "What \(ticket.key) changes", width: 860) {
            Text(ticket.title).font(Theme.text(13)).foregroundStyle(Theme.ink2).padding(.top, -10)
            ChangeView(ticket: ticket, height: 520)
        } actions: {
            if let place = ticket.place { Button("Show folder in Finder") { Finder.show(place.folder) }.buttonStyle(SoftButton(tone: .plain)) }
            Spacer()
            Button("Close") { dismiss() }.buttonStyle(SoftButton()).keyboardShortcut(.cancelAction)
        }
    }
}

/// A ticket that was closed, or merged long ago.
struct ClosedSheet: View {
    let ticket: Ticket
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetFrame(title: ticket.title, width: 520) {
            Text(ticket.mergedAt.map { "\(ticket.key), merged \(Words.ago($0, now: Date()))" } ?? "\(ticket.key), closed").font(Theme.text(12)).foregroundStyle(Theme.ink3).padding(.top, -12)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if !ticket.details.isEmpty { words(ticket.details) }
                    if let summary = ticket.summary?.trimmed, !summary.isEmpty { Labeled("What was done") { words(summary) } }
                    Labeled("Activity") { Timeline(ticketID: ticket.id) {} }
                }
            }
            .frame(height: 340)
        } actions: {
            if let request = ticket.pullRequest { Button("Open pull request #\(request.number)") { Finder.openPage(request.url) }.buttonStyle(SoftButton(tone: .plain)) }
            Spacer()
            Button("Close") { dismiss() }.buttonStyle(SoftButton()).keyboardShortcut(.cancelAction)
        }
    }

    private func words(_ text: String) -> some View {
        Text(text).font(Theme.text(13)).foregroundStyle(Theme.ink).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}
