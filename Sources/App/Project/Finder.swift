import AppKit

/// Opens things in the Mac's own apps.
enum Finder {
    static func show(_ folder: URL) { NSWorkspace.shared.activateFileViewerSelecting([folder]) }

    static func openTerminal(in folder: URL) {
        guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
        NSWorkspace.shared.open([folder], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration())
    }

    /// Only web pages. The address of a pull request comes from outside.
    static func openPage(_ url: URL) {
        if ["https", "http"].contains(url.scheme?.lowercased()) { NSWorkspace.shared.open(url) }
    }
}
