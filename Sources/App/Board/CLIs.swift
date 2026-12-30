import Observation

/// Which agent CLIs this Mac has, for the views that talk about them.
@Observable final class CLIs {
    /// nil until somebody has looked.
    private(set) var found: [AgentCLI: InstalledCLI]?

    func look() async { found = await CLIFinder.find() }
}
