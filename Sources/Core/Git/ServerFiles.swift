import CryptoKit
import Foundation

/// Files that start something on a server as soon as they are pushed, on any branch and before anybody has looked at the
/// pull request. What they start can have rights of its own, for example to push to the base or to merge.
nonisolated enum ServerFiles {
    private static let folders = [".github/workflows", ".github/actions", ".circleci", ".buildkite", ".gitlab/ci", ".gitea/workflows", ".forgejo/workflows",
                                  ".woodpecker", ".semaphore", ".teamcity", ".azure-pipelines", ".azuredevops", ".harness", ".tekton",
                                  ".gitlab/pipelines", ".depot/workflows", ".codebuild", ".pipelines"]
    private static let names: Set = [".gitlab-ci.yml", ".gitlab-ci.yaml", ".travis.yml", ".cirrus.yml", ".cirrus.star", ".drone.yml", ".drone.star", ".woodpecker.yml", ".appveyor.yml", "appveyor.yml",
                                     "azure-pipelines.yml", "azure-pipelines.yaml", "bitbucket-pipelines.yml", "jenkinsfile", "cloudbuild.yaml", "cloudbuild.yml", "buildspec.yml", "buildspec.yaml",
                                     "action.yml", "action.yaml", "codemagic.yaml", "bitrise.yml",
                                     "vercel.json", "netlify.toml", "render.yaml", "amplify.yml", "wercker.yml"]

    static func contains(_ path: String) -> Bool {
        let path = path.lowercased(), name = path.split(separator: "/").last.map(String.init) ?? path
        if names.contains(name) || name.hasPrefix("jenkinsfile.") { return true }
        // A folder above can also become a link or a repository of its own, and then it is the path itself
        return folders.contains { path.hasPrefix($0 + "/") || $0 == path || $0.hasPrefix(path + "/") }
    }

    /// The ones that differ between two commits, with a mark that stands for exactly their new content. nil when there are none.
    static func changed(from base: String, to head: String, in repository: GitRepository) async throws -> StartsOnServer? {
        let output = try await repository.git(["diff", "--raw", "-z", "--no-abbrev", "--no-renames", "--no-ext-diff", "--ignore-submodules=none", "--end-of-options", base, head, "--"])
        guard output.succeeded, !output.wasCut else { throw GitWords.error(output, doing: "Reading the change") }
        // ":100644 100644 <old> <new> M", then the name
        let parts = output.text.split(separator: "\0").map(String.init)
        let found = stride(from: 0, to: parts.count - 1, by: 2).filter { contains(parts[$0 + 1]) }
        guard !found.isEmpty else { return nil }
        let content = found.map { index in
            let fields = parts[index].split(separator: " ")
            return "\(parts[index + 1])\0\(fields.count > 3 ? "\(fields[1]) \(fields[3])" : parts[index])"
        }
        let mark = SHA256.hash(data: Data(content.sorted().joined(separator: "\n").utf8)).map { String(format: "%02x", $0) }.joined()
        return StartsOnServer(files: found.map { parts[$0 + 1] }.sorted(), mark: mark)
    }

    // MARK: - Workflows that are there already

    /// A workflow of the base runs on the pushed branch too, with that branch's scripts, and nobody can tell from their names which
    /// scripts it calls. So what counts is whether it could do harm: nil when there is no workflow, when GitHub protects the base,
    /// or when workflows may only read.
    static func openBase(_ base: String, for head: String, in repository: GitRepository, _ gitHub: GitHubCLI) async throws -> OpenBase? {
        let folder = ".github/workflows/"
        let listed = try await repository.git(["ls-tree", "-r", "-z", "--name-only", "--full-tree", "--end-of-options", head, folder])
        guard listed.succeeded else { throw GitWords.error(listed, doing: "Looking for workflows") }
        let workflows = listed.text.split(separator: "\0").map(String.init)
        guard !workflows.isEmpty, try await !gitHub.protects(base) else { return nil }
        // "permissions: contents: write" in a workflow counts more than the usual rights
        let writes = try await repository.git(["grep", "--quiet", "-i", "-w", "-e", "write", head, "--", folder])
        if writes.code == 1, try await gitHub.workflowsOnlyRead() { return nil }
        return OpenBase(base: base, workflows: workflows)
    }
}
