import Foundation
import SwiftUI

/// User-editable settings.
nonisolated struct AppSettings: Codable, Equatable, Sendable {
    /// The main checkout that owns `.git`. Empty until the user picks a repository.
    var repoPath = ""
    /// Managed root that holds the base branch's worktree and `projects/`.
    var rootPath = ""
    /// Workspace or project file opened in Xcode, relative to a worktree. Empty to detect it.
    var workspaceFileName = ""
    /// Scheme used for `xcodebuild -resolvePackageDependencies`. Empty to skip resolving for a workspace.
    var scheme = ""
    /// Prefilled prefix for new branch names.
    var branchPrefix = ""
    /// The base branch kept up to date, which new worktrees start from.
    var developBranch = "main"
    /// Remote that `developBranch` comes from.
    var remote = "origin"

    /// `true` once a repository and worktrees root are set.
    var isConfigured: Bool { !repoPath.isEmpty && !rootPath.isEmpty }
    /// `<root>/<base branch>`.
    var developWorktreePath: String { (rootPath as NSString).appendingPathComponent(developBranch) }
    /// `<root>/projects`.
    var projectsPath: String { (rootPath as NSString).appendingPathComponent("projects") }
    /// The base branch on the remote, such as `origin/main`.
    var remoteDevelopRef: String { "\(remote)/\(developBranch)" }
}

/// A node offset applied on top of the automatic layout.
nonisolated struct Offset: Codable, Hashable, Sendable {
    /// Horizontal offset in points.
    var x: Double
    /// Vertical offset in points.
    var y: Double
}

/// A web link attached to a project or a worktree.
nonisolated struct LinkItem: Codable, Hashable, Identifiable, Sendable {
    /// Identity, also used in the link's map key.
    var id = UUID()
    /// Optional title; the host is shown when it's empty.
    var title: String
    /// The address.
    var url: URL

    /// Title, or the URL's host (or the whole URL) when there's no title.
    var displayTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? (url.host() ?? url.absoluteString) : trimmed
    }

    /// Parses user input into a web URL, adding `https://` when no scheme is given.
    static func url(from input: String) -> URL? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains(" ") else { return nil }
        let withScheme = trimmed.contains("://") ? trimmed : "https://" + trimmed
        guard let url = URL(string: withScheme), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host()?.isEmpty == false else { return nil }
        return url
    }
}

/// What a note or link is attached to.
nonisolated enum AttachmentOwner: Hashable, Sendable {
    /// A project, by name.
    case project(String)
    /// A worktree, by branch name.
    case branch(String)
}

/// The palette for project folders.
nonisolated enum ProjectColor: String, Codable, CaseIterable, Sendable {
    case purple, teal, coral, pink, blue, green, amber, gray

    /// Strong color for icons, edges and borders.
    var color: Color {
        switch self {
        case .purple: Color(red: 0.50, green: 0.47, blue: 0.87)
        case .teal: Color(red: 0.11, green: 0.62, blue: 0.46)
        case .coral: Color(red: 0.85, green: 0.35, blue: 0.19)
        case .pink: Color(red: 0.83, green: 0.33, blue: 0.49)
        case .blue: Color(red: 0.22, green: 0.54, blue: 0.87)
        case .green: Color(red: 0.39, green: 0.60, blue: 0.13)
        case .amber: Color(red: 0.73, green: 0.46, blue: 0.09)
        case .gray: Color(red: 0.53, green: 0.53, blue: 0.50)
        }
    }

    /// Display name for menus.
    var title: String { rawValue.capitalized }
}

extension PersistentState {
    /// The note stored for a project or branch, or `nil` if there is none.
    func note(for owner: AttachmentOwner) -> String? {
        switch owner {
        case .project(let name): projectNotes[name]
        case .branch(let branch): notes[branch]
        }
    }

    /// Stores a note for a project or branch; an empty note removes it.
    mutating func setNote(_ note: String, for owner: AttachmentOwner) {
        let value = note.isEmpty ? nil : note
        switch owner {
        case .project(let name): projectNotes[name] = value
        case .branch(let branch): notes[branch] = value
        }
    }

    /// Moves or removes a key's saved offset.
    mutating func moveOffsets(from key: String, to newKey: String?) {
        let offset = offsets.removeValue(forKey: key)
        if let newKey, let offset { offsets[newKey] = offset }
    }
}

/// Everything the app persists. Git and the filesystem hold the real state; this is cosmetic.
nonisolated struct PersistentState: Codable, Sendable {
    /// User settings.
    var settings = AppSettings()
    /// Color per project name.
    var projectColors: [String: ProjectColor] = [:]
    /// Sidebar and map order of project names.
    var projectOrder: [String] = []
    /// Manual drag offsets on the map, keyed by layout key.
    var offsets: [String: Offset] = [:]
    /// Free-form notes keyed by branch name.
    var notes: [String: String] = [:]
    /// Free-form notes keyed by project name.
    var projectNotes: [String: String] = [:]
    /// Base branch recorded when the app created a branch, keyed by branch name.
    var recordedBases: [String: String] = [:]
    /// Branches hidden from the map (typically merged ones).
    var hiddenBranches: Set<String> = []
    /// Web links attached to projects, keyed by project name.
    var projectLinks: [String: [LinkItem]] = [:]
    /// Web links attached to worktrees, keyed by branch name.
    var branchLinks: [String: [LinkItem]] = [:]

    /// Creates the default state.
    init() {}

    /// Decodes leniently so that adding fields never wipes saved state.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decodeIfPresent(AppSettings.self, forKey: .settings) ?? AppSettings()
        projectColors = try c.decodeIfPresent([String: ProjectColor].self, forKey: .projectColors) ?? [:]
        projectOrder = try c.decodeIfPresent([String].self, forKey: .projectOrder) ?? []
        offsets = try c.decodeIfPresent([String: Offset].self, forKey: .offsets) ?? [:]
        notes = try c.decodeIfPresent([String: String].self, forKey: .notes) ?? [:]
        projectNotes = (try? c.decodeIfPresent([String: String].self, forKey: .projectNotes)) ?? [:]
        recordedBases = try c.decodeIfPresent([String: String].self, forKey: .recordedBases) ?? [:]
        hiddenBranches = try c.decodeIfPresent(Set<String>.self, forKey: .hiddenBranches) ?? []
        projectLinks = (try? c.decodeIfPresent([String: [LinkItem]].self, forKey: .projectLinks)) ?? [:]
        branchLinks = (try? c.decodeIfPresent([String: [LinkItem]].self, forKey: .branchLinks)) ?? [:]
    }
}

/// Loads and saves `PersistentState` as JSON in Application Support.
nonisolated enum PersistentStateFile {
    /// `~/Library/Application Support/Worktrees/state.json`.
    static var url: URL {
        URL.applicationSupportDirectory
            .appending(path: "Worktrees", directoryHint: .isDirectory)
            .appending(path: "state.json")
    }

    /// Reads saved state, or returns defaults if there is none or it can't be read.
    static func load() -> PersistentState {
        guard let data = try? Data(contentsOf: url) else { return PersistentState() }
        return (try? JSONDecoder().decode(PersistentState.self, from: data)) ?? PersistentState()
    }

    /// Writes state atomically.
    static func save(_ state: PersistentState) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(state).write(to: url, options: .atomic)
    }
}
