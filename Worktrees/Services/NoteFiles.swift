import Foundation

/// Project and branch notes as plain-text files, so they can be edited in TextEdit.
///
/// The app's saved state stays the source of truth. A file exists only once its note has been opened in TextEdit;
/// after that, in-app edits are mirrored to the file and saves in TextEdit are imported back.
enum NoteFiles {
    /// `~/Library/Application Support/Worktrees/Notes`.
    static var directory: URL {
        PersistentStateFile.url.deletingLastPathComponent().appending(path: "Notes", directoryHint: .isDirectory)
    }

    /// Branch names contain `/`, which can't appear in a file name, so it's swapped for a look-alike.
    private static let slashStandIn = "\u{2215}"

    /// Prefix of a project note's file name. Git branch names can't contain spaces, so it never matches a branch's file.
    private static let projectPrefix = "Project – "

    /// The file for a note, e.g. `me∕login-form.txt` for a branch or `Project – Payments.txt` for a project.
    static func url(for owner: AttachmentOwner) -> URL {
        let name = switch owner {
        case .project(let project): projectPrefix + project
        case .branch(let branch): branch
        }
        return directory.appending(path: name.replacingOccurrences(of: "/", with: slashStandIn) + ".txt")
    }

    /// The project or branch a note file belongs to, or `nil` if it isn't a note file.
    static func owner(for url: URL) -> AttachmentOwner? {
        guard url.pathExtension == "txt" else { return nil }
        let name = url.deletingPathExtension().lastPathComponent.replacingOccurrences(of: slashStandIn, with: "/")
        if name.hasPrefix(projectPrefix) {
            let project = String(name.dropFirst(projectPrefix.count))
            return project.isEmpty ? nil : .project(project)
        }
        return name.isEmpty ? nil : .branch(name)
    }

    /// Writes a note's file, creating it if needed, and returns its URL.
    @discardableResult
    static func write(_ note: String, for owner: AttachmentOwner) throws -> URL {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = url(for: owner)
        try Data(note.utf8).write(to: url, options: .atomic)
        return url
    }

    /// Updates a note's file if it already exists. Notes never opened in TextEdit have no file.
    static func mirror(_ note: String, for owner: AttachmentOwner) {
        let url = url(for: owner)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try? Data(note.utf8).write(to: url, options: .atomic)
    }

    /// Deletes a note's file, if any.
    static func remove(for owner: AttachmentOwner) {
        try? FileManager.default.removeItem(at: url(for: owner))
    }

    /// Renames a note's file, if any, replacing whatever is at the destination.
    static func move(from owner: AttachmentOwner, to newOwner: AttachmentOwner) {
        let source = url(for: owner)
        guard FileManager.default.fileExists(atPath: source.path) else { return }
        let destination = url(for: newOwner)
        try? FileManager.default.removeItem(at: destination)
        try? FileManager.default.moveItem(at: source, to: destination)
    }

    /// Every note file's contents, keyed by owner.
    static func readAll() -> [AttachmentOwner: String] {
        let urls = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var notes: [AttachmentOwner: String] = [:]
        for url in urls {
            guard let owner = owner(for: url), let data = try? Data(contentsOf: url) else { continue }
            notes[owner] = String(decoding: data, as: UTF8.self)
        }
        return notes
    }

    /// Calls `onChange` on the main queue whenever a file in the notes folder is added, replaced or written.
    ///
    /// TextEdit saves by replacing the file, which changes the folder's entries, so watching the folder catches it.
    static func watch(onChange: @escaping @MainActor () -> Void) -> (any DispatchSourceFileSystemObject)? {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let descriptor = open(directory.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .rename, .delete, .extend, .attrib],
            queue: .main
        )
        source.setEventHandler { MainActor.assumeIsolated { onChange() } }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}
