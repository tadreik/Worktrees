import Foundation

/// Project folders under `<root>/projects/`.
nonisolated struct ProjectStore: Sendable {
    /// `<root>/projects`.
    var directory: URL

    /// Creates a store for the settings' root.
    init(settings: AppSettings) {
        directory = URL(fileURLWithPath: settings.projectsPath, isDirectory: true)
    }

    /// Project folders, sorted by name.
    func list() -> [ProjectFolder] {
        let fm = FileManager.default
        guard let urls = try? fm.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        return urls
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { ProjectFolder(name: $0.lastPathComponent, url: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// URL for a project's folder.
    func url(for name: String) -> URL {
        directory.appending(path: name, directoryHint: .isDirectory)
    }

    /// Creates `<root>/projects/<name>`.
    func create(_ name: String) throws -> ProjectFolder {
        if let problem = NameRules.projectNameProblem(name) { throw StoreError(problem) }
        let url = url(for: name)
        guard !FileManager.default.fileExists(atPath: url.path) else { throw StoreError("A project named “\(name)” already exists.") }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return ProjectFolder(name: name, url: url)
    }

    /// Renames a project folder and returns the worktree folders inside it, which then need `git worktree repair`.
    func rename(_ name: String, to newName: String) throws -> [String] {
        if let problem = NameRules.projectNameProblem(newName) { throw StoreError(problem) }
        let source = url(for: name)
        let destination = url(for: newName)
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw StoreError("A project named “\(newName)” already exists.")
        }
        try FileManager.default.moveItem(at: source, to: destination)
        let children = (try? FileManager.default.contentsOfDirectory(at: destination, includingPropertiesForKeys: nil)) ?? []
        return children
            .filter { FileManager.default.fileExists(atPath: $0.appending(path: ".git").path) }
            .map(\.path)
    }

    /// Deletes a project folder. Refuses unless it's empty (ignoring `.DS_Store`).
    func deleteIfEmpty(_ name: String) throws {
        let url = url(for: name)
        let contents = (try? FileManager.default.contentsOfDirectory(atPath: url.path)) ?? []
        guard contents.allSatisfy({ $0 == ".DS_Store" }) else {
            throw StoreError("“\(name)” still has worktrees in it. Move or remove them first.")
        }
        try FileManager.default.removeItem(at: url)
    }
}

/// A user-facing error with a plain message.
nonisolated struct StoreError: LocalizedError, Sendable {
    /// The message shown to the user.
    var message: String
    /// Creates an error with a message.
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
