import Foundation

/// What the user has typed into the New Pull Request window, saved so closing the window doesn't lose it.
nonisolated struct SavedPullRequestForm: Codable, Equatable, Sendable {
    /// Branch to merge into.
    var base: String
    /// PR title.
    var title: String
    /// PR description.
    var body: String
    /// Comma-separated reviewers.
    var reviewers: String
    /// Open as a draft.
    var isDraft: Bool
    /// Open the PR in the browser once created.
    var openAfterCreating: Bool
}

/// Saved New Pull Request forms, one JSON file per branch.
nonisolated enum PullRequestDraftFiles {
    /// `~/Library/Application Support/Worktrees/PullRequestDrafts`.
    static var directory: URL {
        PersistentStateFile.url.deletingLastPathComponent().appending(path: "PullRequestDrafts", directoryHint: .isDirectory)
    }

    /// The file for a branch, with `/` swapped for a look-alike so it stays one file name.
    static func url(for branch: String) -> URL {
        directory.appending(path: branch.replacingOccurrences(of: "/", with: "\u{2215}") + ".json")
    }

    /// The saved form for `branch`, if any.
    static func load(for branch: String) -> SavedPullRequestForm? {
        guard let data = try? Data(contentsOf: url(for: branch)) else { return nil }
        return try? JSONDecoder().decode(SavedPullRequestForm.self, from: data)
    }

    /// Saves the form for `branch`, replacing any earlier one.
    static func save(_ form: SavedPullRequestForm, for branch: String) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(form).write(to: url(for: branch), options: .atomic)
    }

    /// Deletes the saved form for `branch`, if any.
    static func remove(for branch: String) {
        try? FileManager.default.removeItem(at: url(for: branch))
    }
}
