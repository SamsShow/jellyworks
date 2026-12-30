import Foundation

/// Finds the user's plugins that bring a language server. The CLI starts such a server by itself as soon as an agent edits a file
/// of that language, outside the sandbox and with the user's rights, whatever tools the agent has and although hooks are off. Many
/// load code from the project's own node_modules, where an agent can put anything. So these plugins stay off for agents.
nonisolated enum PluginServers {
    /// "name@marketplace", as in the settings. One whose files cannot be found counts too, because nobody can tell what it brings.
    static func find(home: URL) -> [String] {
        let claude = home.appending(path: ".claude"), folder = claude.appending(path: "plugins")
        guard let enabled = fields(claude.appending(path: "settings.json"))["enabledPlugins"] as? [String: Any] else { return [] }
        let installed = fields(folder.appending(path: "installed_plugins.json"))["plugins"] as? [String: Any] ?? [:]
        let markets = fields(folder.appending(path: "known_marketplaces.json"))
        return enabled.keys.sorted().filter { id in
            if enabled[id] as? Bool == false { return false }
            let parts = id.split(separator: "@").map(String.init)
            guard parts.count == 2 else { return true }
            // These are a part of the CLI itself
            if parts[1] == "builtin" { return false }
            let copies = ((installed[id] as? [[String: Any]]) ?? (installed[id] as? [String: Any]).map { [$0] } ?? []).compactMap { $0["installPath"] as? String }
            guard !copies.isEmpty, copies.allSatisfy(FileManager.default.fileExists) else { return true }
            if copies.contains(where: hasServer) { return true }
            // The marketplace can say it instead of the plugin
            let market = (markets[parts[1]] as? [String: Any])?["installLocation"] as? String ?? folder.appending(path: "marketplaces/\(parts[1])").path
            let list = fields(URL(fileURLWithPath: market).appending(path: ".claude-plugin/marketplace.json"))["plugins"] as? [[String: Any]] ?? []
            return list.contains { $0["name"] as? String == parts[0] && $0["lspServers"] != nil }
        }
    }

    private static func hasServer(_ plugin: String) -> Bool {
        let folder = URL(fileURLWithPath: plugin)
        return fileType("\(plugin)/.lsp.json") != nil || fields(folder.appending(path: ".claude-plugin/plugin.json"))["lspServers"] != nil
    }

    private static func fields(_ file: URL) -> [String: Any] {
        (try? Data(contentsOf: file)).flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any] ?? [:]
    }
}
