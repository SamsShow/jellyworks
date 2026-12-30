import AppKit
import UserNotifications

/// Calls the user back when something waits for them while they look at another app: a count on the Dock icon, one bounce,
/// and a notification that leads to the ticket. Each reason is said once.
final class Bell: NSObject {
    private let lobby: Lobby
    /// Notifications need a real app bundle. A bare binary would crash on asking for them.
    private let center = Bundle.main.bundleIdentifier == nil ? nil : UNUserNotificationCenter.current()
    private var projectID: String?
    private var log = AttentionLog([])
    private var shown: Set<String> = []

    init(lobby: Lobby) {
        self.lobby = lobby
        super.init()
        center?.delegate = self
        listen()
    }

    /// Looks once, and again whenever something it has looked at changes. That works without a window on screen.
    private func listen() {
        let (project, items) = withObservationTracking {
            let factory = lobby.session?.factory
            return (factory?.project.id, factory?.attention ?? [])
        } onChange: { [weak self] in
            Task { @MainActor in self?.listen() }
        }
        if project != projectID {
            projectID = project
            log = AttentionLog(items)
            // Now, while the user is here, and not when the first agent already waits. macOS asks only once
            if project != nil { center?.requestAuthorization(options: [.alert, .badge, .sound]) { _, _ in } }
        }
        let news = log.news(in: items)
        NSApp.dockTile.badgeLabel = items.isEmpty ? nil : "\(items.count)"

        let over = shown.subtracting(items.map(\.mark))
        if !over.isEmpty { center?.removeDeliveredNotifications(withIdentifiers: Array(over)) }
        shown.subtract(over)

        guard !news.isEmpty, !NSApp.isActive else { return }
        NSApp.requestUserAttention(.informationalRequest)
        for item in news { post(item) }
    }

    private func post(_ item: AttentionItem) {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.body = item.words
        content.sound = .default
        content.userInfo = ["project": projectID ?? "", "ticket": item.ticketID ?? ""]
        center?.add(UNNotificationRequest(identifier: item.mark, content: content, trigger: nil))
        shown.insert(item.mark)
    }

    /// Only shows the ticket. Whatever it asks is answered there.
    private func open(_ ticketID: String, in project: String) {
        NSApp.activate()
        JellyworksApp.Delegate.showWindow()
        guard let session = lobby.session, session.factory.project.id == project, !lobby.isCovered, session.ui.sheet == nil,
              session.factory.ticket(ticketID) != nil else { return }
        session.ui.page = .board
        session.ui.openTicketID = ticketID
    }
}

extension Bell: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let project = info["project"] as? String ?? "", ticket = info["ticket"] as? String ?? ""
        Task { @MainActor in self.open(ticket, in: project) }
        done()
    }
}
