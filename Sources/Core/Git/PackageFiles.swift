import Foundation

/// Files that say which packages a project needs. When a change touches one, what is installed in the ticket's folder is made for
/// the change and not for the base.
nonisolated enum PackageFiles {
    private static let names: Set = [
        "package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml", "pnpm-workspace.yaml", "bun.lock", "bun.lockb", "deno.json", "deno.lock",
        ".npmrc", ".yarnrc.yml", ".nvmrc", ".node-version", ".tool-versions", "mise.toml", "cargo.toml", "cargo.lock", "rust-toolchain", "rust-toolchain.toml",
        "go.mod", "go.sum", "go.work", "pyproject.toml", "poetry.lock", "uv.lock", "pdm.lock", "pipfile", "pipfile.lock", "setup.py", "setup.cfg", "environment.yml",
        ".python-version", "gemfile", "gemfile.lock", ".ruby-version", "composer.json", "composer.lock", "podfile", "podfile.lock", "cartfile", "cartfile.resolved",
        "package.swift", "package.resolved", "pubspec.yaml", "pubspec.lock", "mix.exs", "mix.lock", "pom.xml", "libs.versions.toml", "packages.lock.json", "flake.nix", "flake.lock",
        "foundry.toml", "anchor.toml",
    ]
    private static let endings = [".gradle", ".gradle.kts", ".gemspec", ".csproj", ".fsproj"]

    static func contains(_ path: String) -> Bool {
        let name = (path.split(separator: "/").last.map(String.init) ?? path).lowercased()
        return names.contains(name) || endings.contains(where: name.hasSuffix) || name.hasPrefix("requirements") && name.hasSuffix(".txt")
    }
}
