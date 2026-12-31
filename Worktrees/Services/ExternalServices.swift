import AppKit
import Foundation

/// Reads pull requests with the GitHub CLI.
nonisolated enum GitHubService {
    /// How many closed and merged PRs to look back through.
    private static let closedLimit = 100

    /// The user's recent PRs, plus PRs by anyone for `branches` that aren't the user's, keyed by head branch.
    ///
    /// Open PRs (with CI checks) and closed or merged PRs (without) are fetched separately:
    /// asking for checks on 100 PRs at once is slow enough that GitHub sometimes answers 502.
    static func pullRequests(repo: URL, branches: Set<String> = []) async throws -> [String: PullRequestInfo] {
        let mine = ["--author", "@me"]
        let openData = try await list(state: "open", limit: 100, fields: PullRequestParser.openFields, filter: mine, in: repo)
        let closedData = try await list(state: "closed", limit: closedLimit, fields: PullRequestParser.closedFields, filter: mine, in: repo)
        var result = try PullRequestParser.parse(batches: [closedData, openData])

        // Worktrees on someone else's branch (e.g. checked out to review their PR) aren't covered by `--author @me`.
        let missing = branches.subtracting(result.keys)
        let others = await withTaskGroup(of: Data?.self) { group in
            for branch in missing {
                group.addTask {
                    try? await list(state: "all", limit: 10, fields: PullRequestParser.openFields, filter: ["--head", branch], in: repo)
                }
            }
            return await group.reduce(into: [Data]()) { if let data = $1 { $0.append(data) } }
        }
        for (branch, info) in try PullRequestParser.parse(batches: others) where missing.contains(branch) {
            result[branch] = info
        }
        return result
    }

    /// Opens a pull request for `head` into `base` and returns its URL.
    static func createPullRequest(
        in directory: URL,
        head: String,
        base: String,
        title: String,
        body: String,
        isDraft: Bool,
        reviewers: [String]
    ) async throws -> URL? {
        var arguments = ["pr", "create", "--head", head, "--base", base, "--title", title, "--body", body]
        if isDraft { arguments.append("--draft") }
        if !reviewers.isEmpty { arguments += ["--reviewer", reviewers.joined(separator: ",")] }
        let output = try await Shell.run("gh", arguments, in: directory).stdout
        // `gh` prints the new PR's URL as its last line.
        return output.split(separator: "\n").last.flatMap { URL(string: $0.trimmingCharacters(in: .whitespaces)) }
    }

    /// Changes the branch a pull request merges into.
    static func setBase(of number: Int, to base: String, in directory: URL) async throws {
        try await Shell.run("gh", ["pr", "edit", String(number), "--base", base], in: directory)
    }

    /// `true` if `gh` failed because GitHub returned a 5xx, which is usually temporary.
    static func isServerError(_ error: any Error) -> Bool {
        guard let error = error as? ShellError else { return false }
        return error.output.range(of: #"HTTP 5\d\d"#, options: .regularExpression) != nil
    }

    /// Runs one `gh pr list`, retrying once after a GitHub server error.
    private static func list(state: String, limit: Int, fields: String, filter: [String], in repo: URL) async throws -> Data {
        let arguments = ["pr", "list"] + filter + ["--state", state, "--limit", String(limit), "--json", fields]
        do {
            return Data(try await Shell.run("gh", arguments, in: repo).stdout.utf8)
        } catch where isServerError(error) {
            try await Task.sleep(for: .seconds(3))
            return Data(try await Shell.run("gh", arguments, in: repo).stdout.utf8)
        }
    }
}

/// Opens other apps.
nonisolated enum Launcher {
    /// Opens a new Terminal window in `path` and starts `claude`.
    static func claudeInTerminal(at path: String) async throws {
        try await Shell.run("osascript", [
            "-e", "on run argv",
            "-e", "tell application \"Terminal\"",
            "-e", "activate",
            "-e", "do script \"cd \" & quoted form of (item 1 of argv) & \" && claude\"",
            "-e", "end tell",
            "-e", "end run",
            path,
        ])
    }

    /// Opens a plain Terminal window in `path`.
    static func terminal(at path: String) async throws {
        try await Shell.run("open", ["-a", "Terminal", path])
    }

    /// Opens a workspace in Xcode as-is.
    static func xcode(workspace path: String) async throws {
        try await Shell.run("open", ["-a", "Xcode", path])
    }

    /// Opens a file in TextEdit.
    static func textEdit(_ url: URL) async throws {
        try await Shell.run("open", ["-a", "TextEdit", url.path])
    }

    /// Selects the item in Finder.
    @MainActor
    static func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Browsers to try, in order, for web links.
    static let preferredBrowsers = ["com.google.Chrome", "com.apple.Safari"]

    /// Opens a web URL in Chrome, falling back to Safari, then the default browser.
    @MainActor
    static func open(_ url: URL) {
        let workspace = NSWorkspace.shared
        guard let browser = preferredBrowsers.lazy.compactMap({ workspace.urlForApplication(withBundleIdentifier: $0) }).first else {
            workspace.open(url)
            return
        }
        workspace.open([url], withApplicationAt: browser, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard error != nil else { return }
            Task { @MainActor in NSWorkspace.shared.open(url) }
        }
    }
}

/// Finds, sizes and deletes Xcode DerivedData folders.
nonisolated enum DerivedDataService {
    /// `~/Library/Developer/Xcode/DerivedData`.
    static var root: URL {
        URL.libraryDirectory.appending(path: "Developer/Xcode/DerivedData", directoryHint: .isDirectory)
    }

    /// Every folder in DerivedData with its workspace and (optionally) its size.
    @concurrent
    static func scan(includeSizes: Bool) async -> [DerivedDataFolder] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        var folders: [DerivedDataFolder] = []
        for url in urls {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { continue }
            if Task.isCancelled { break }
            folders.append(DerivedDataFolder(
                url: url,
                workspacePath: workspacePath(of: url),
                size: includeSizes ? allocatedSize(of: url) : 0
            ))
        }
        return folders
    }

    /// DerivedData folders that belong to `workspacePath`.
    @concurrent
    static func folders(forWorkspace workspacePath: String) async -> [DerivedDataFolder] {
        let target = WorktreeListParser.standardize(workspacePath)
        // Match on info.plist first; measuring every folder in DerivedData takes tens of seconds.
        return await scan(includeSizes: false)
            .filter { $0.workspacePath.map(WorktreeListParser.standardize) == target }
            .map { folder in
                var measured = folder
                measured.size = allocatedSize(of: folder.url)
                return measured
            }
    }

    /// DerivedData folders left behind by a removed worktree: built for a workspace inside `worktreePath` that no longer exists.
    @concurrent
    static func orphans(ofWorktree worktreePath: String) async -> [DerivedDataFolder] {
        await scan(includeSizes: false)
            .filter { orphan($0, belongsTo: worktreePath) }
            .map { folder in
                var measured = folder
                measured.size = allocatedSize(of: folder.url)
                return measured
            }
    }

    /// `true` if `folder` was built for a workspace inside `worktreePath` and that workspace is gone.
    static func orphan(_ folder: DerivedDataFolder, belongsTo worktreePath: String) -> Bool {
        guard folder.isOrphaned, let workspacePath = folder.workspacePath else { return false }
        let root = WorktreeListParser.standardize(worktreePath)
        let workspace = WorktreeListParser.standardize(workspacePath)
        return workspace == root || workspace.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    /// Permanently deletes the folders. Refuses anything outside DerivedData.
    @concurrent
    static func delete(_ folders: [DerivedDataFolder]) async throws {
        let rootPath = root.standardizedFileURL.path
        for folder in folders {
            try Task.checkCancellation()
            let url = folder.url.standardizedFileURL
            guard url.deletingLastPathComponent().path == rootPath else {
                throw ShellError(command: "delete", status: 1, output: "Refused to delete \(url.path): it isn't in DerivedData.")
            }
            if FileManager.default.fileExists(atPath: url.path) {
                try FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Reads `WorkspacePath` from a DerivedData folder's `info.plist`.
    static func workspacePath(of folder: URL) -> String? {
        guard let data = try? Data(contentsOf: folder.appending(path: "info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
        else { return nil }
        return plist["WorkspacePath"] as? String
    }

    /// Total allocated size of everything under `url`.
    static func allocatedSize(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            guard let values = try? file.resourceValues(forKeys: Set(keys)) else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }
}

/// Talks to Xcode.
nonisolated enum XcodeControl {
    /// Xcode's bundle identifier.
    static let bundleID = "com.apple.dt.Xcode"

    /// `true` if Xcode is running.
    @MainActor
    static var isRunning: Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Closes any open workspace document at `path`. Leaves Xcode running.
    ///
    /// Uses Xcode's default close behavior, so unsaved changes make Xcode ask rather than discard.
    static func closeWorkspace(at path: String) async throws {
        try await Shell.run("osascript", [
            "-e", "on run argv",
            "-e", "set target to item 1 of argv",
            "-e", "tell application id \"\(bundleID)\"",
            "-e", "repeat with doc in (get workspace documents)",
            "-e", "if (path of doc) is target or (path of doc) is (target & \"/\") then close doc",
            "-e", "end repeat",
            "-e", "end tell",
            "-e", "end run",
            path,
        ])
    }

    /// The workspace or project to open for a worktree.
    ///
    /// Uses `name` if it's set; otherwise the first `.xcworkspace` in the folder, else the first `.xcodeproj`.
    static func container(inWorktree path: String, named name: String) -> String? {
        let folder = URL(fileURLWithPath: path)
        if !name.isEmpty {
            let url = folder.appending(path: name)
            return FileManager.default.fileExists(atPath: url.path) ? url.path : nil
        }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).sorted()
        let match = names.first { $0.hasSuffix(".xcworkspace") } ?? names.first { $0.hasSuffix(".xcodeproj") }
        return match.map { folder.appending(path: $0).path }
    }

    /// `true` if packages can be resolved: a workspace needs a scheme, a project doesn't.
    static func canResolvePackages(container: String, scheme: String) -> Bool {
        !scheme.isEmpty || container.hasSuffix(".xcodeproj")
    }

    /// Resolves Swift packages for the workspace or project into its (fresh) DerivedData.
    static func resolvePackages(workspace: String, scheme: String, onLine: @escaping @Sendable (String) -> Void) async throws {
        try await Shell.run(
            "xcodebuild",
            ["-resolvePackageDependencies", workspace.hasSuffix(".xcodeproj") ? "-project" : "-workspace", workspace]
                + (scheme.isEmpty ? [] : ["-scheme", scheme]),
            in: URL(fileURLWithPath: workspace).deletingLastPathComponent(),
            onLine: onLine
        )
    }

    /// Asks Xcode to quit.
    @MainActor
    static func quit() {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).forEach { $0.terminate() }
    }
}
