import Foundation

/// A guess at how a project is tested, from the files in its top folder. The user can change it or leave it out.
nonisolated enum CheckSuggestion {
    static func find(in folder: String) -> String? {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? [])
        func text(_ name: String) -> String { names.contains(name) ? (try? String(contentsOfFile: "\(folder)/\(name)", encoding: .utf8)) ?? "" : "" }

        if names.contains("package.json"), let found = script(text("package.json"), names) { return found }
        if names.contains("Cargo.toml") { return "cargo test" }
        // The check is fenced in already, and one fence does not start inside another.
        if names.contains("Package.swift") { return "swift test --disable-sandbox" }
        if names.contains("go.mod") { return "go test ./..." }
        if names.contains("foundry.toml") { return "forge test --offline" }
        if let found = python(names, text("pyproject.toml") + text("requirements.txt") + text("requirements-dev.txt") + text("setup.cfg")) { return found }
        if names.contains("mix.exs") { return "mix test" }
        if names.contains("Gemfile") {
            if names.contains("spec") { return "bundle exec rspec" }
            if names.contains("Rakefile") { return "bundle exec rake test" }
        }
        if names.contains("gradlew") { return "./gradlew test --offline" }
        if names.contains("pom.xml") { return names.contains("mvnw") ? "./mvnw -o test" : "mvn -o test" }
        for name in ["Makefile", "makefile", "GNUmakefile"] where text(name).contains(/(?m)^test\s*:/) { return "make test" }
        for name in ["justfile", "Justfile"] where text(name).contains(/(?m)^test(\s+[^:=]*)?:/) { return "just test" }
        return nil
    }

    private static func script(_ json: String, _ names: Set<String>) -> String? {
        struct Package: Decodable {
            var scripts: [String: String]?
            var packageManager: String?
        }
        guard let package = try? JSONDecoder().decode(Package.self, from: Data(json.utf8)), let scripts = package.scripts else { return nil }
        // "npm init" fills in a test that always fails.
        let usable = scripts.filter { !$0.value.contains("no test specified") && !$0.value.trimmed.isEmpty }
        guard let name = ["test", "check", "typecheck", "type-check", "lint"].first(where: { usable[$0] != nil }) else { return nil }

        let locks = [("pnpm-lock.yaml", "pnpm"), ("yarn.lock", "yarn"), ("bun.lock", "bun"), ("bun.lockb", "bun"), ("package-lock.json", "npm")]
        let manager = locks.first { names.contains($0.0) }?.1
            ?? package.packageManager.flatMap { line in ["pnpm", "yarn", "bun", "npm"].first { line.hasPrefix("\($0)@") } } ?? "npm"
        // "bun test" is another program than the script called test.
        return manager == "bun" || (manager == "npm" && name != "test") ? "\(manager) run \(name)" : "\(manager) \(name)"
    }

    private static func python(_ names: Set<String>, _ text: String) -> String? {
        guard !names.isDisjoint(with: ["pyproject.toml", "setup.py", "setup.cfg", "requirements.txt", "pytest.ini", "tox.ini"]) else { return nil }
        guard text.contains("pytest") || names.contains("pytest.ini") || names.contains("conftest.py") else {
            return names.contains("tests") ? "python3 -m unittest discover -s tests" : nil
        }
        if names.contains("uv.lock") { return "uv run --offline pytest" }
        return names.contains("poetry.lock") ? "poetry run pytest" : "python3 -m pytest"
    }
}
