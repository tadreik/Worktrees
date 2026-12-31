import Foundation

/// Maps worktree paths to their place in the managed root.
nonisolated enum WorktreeLocator {
    /// `develop` for the base branch's worktree at `<root>/<base branch>`, the project for `<root>/projects/<name>/...`, otherwise unfiled.
    static func location(of path: String, settings: AppSettings) -> WorktreeLocation {
        let path = WorktreeListParser.standardize(path)
        let develop = WorktreeListParser.standardize(settings.developWorktreePath)
        if path == develop { return .develop }

        let projects = WorktreeListParser.standardize(settings.projectsPath) + "/"
        guard path.hasPrefix(projects) else { return .unfiled }
        let relative = path.dropFirst(projects.count)
        let components = relative.split(separator: "/")
        // The worktree must be inside a project folder, not be the project folder itself.
        guard components.count >= 2 else { return .unfiled }
        return .project(String(components[0]))
    }

    /// Folder name for a branch's worktree: slashes become dashes.
    static func folderName(forBranch branch: String) -> String {
        branch.replacingOccurrences(of: "/", with: "-")
    }
}

/// Validates user-entered names.
nonisolated enum NameRules {
    /// Characters allowed in a project folder name besides letters and digits.
    private static let extraProjectCharacters = Set(" -_.")

    /// Returns an error message, or `nil` if the name is a safe folder name.
    static func projectNameProblem(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Enter a project name." }
        if trimmed.hasPrefix(".") { return "Project names can't start with a period." }
        if trimmed.count > 60 { return "Keep project names under 60 characters." }
        let allowed = trimmed.allSatisfy { $0.isLetter || $0.isNumber || extraProjectCharacters.contains($0) }
        return allowed ? nil : "Use letters, numbers, spaces, dashes, underscores and periods only."
    }

    /// Quick local check before asking `git check-ref-format`.
    static func branchNameProblem(_ name: String) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return "Enter a branch name." }
        if trimmed.contains(" ") { return "Branch names can't contain spaces." }
        if trimmed.hasPrefix("-") { return "Branch names can't start with a dash." }
        if trimmed.hasSuffix("/") { return "Finish the branch name after the slash." }
        return nil
    }
}

/// Decides which node each worktree hangs off within its project.
nonisolated enum StackResolver {
    /// A worktree's branch inside one project.
    struct Member: Sendable {
        /// Node identity (worktree path).
        var id: String
        /// Checked-out branch, if any.
        var branch: String?
    }

    /// Returns each member's parent id, or `nil` when it attaches to the project root.
    ///
    /// `base` gives the branch a branch was based on (from its PR or from when the app created it).
    /// A parent counts only if it's another member of the same project; cycles fall back to the root.
    static func parents(of members: [Member], base: (String) -> String?) -> [String: String?] {
        var idByBranch: [String: String] = [:]
        for member in members {
            if let branch = member.branch { idByBranch[branch] = member.id }
        }

        var direct: [String: String?] = [:]
        for member in members {
            guard let branch = member.branch,
                  let baseBranch = base(branch),
                  baseBranch != branch,
                  let parentID = idByBranch[baseBranch] else {
                direct[member.id] = .some(nil)
                continue
            }
            direct[member.id] = parentID
        }

        var result: [String: String?] = [:]
        for member in members {
            result[member.id] = createsCycle(member.id, direct: direct) ? .some(nil) : (direct[member.id] ?? nil)
        }
        return result
    }

    /// `true` if following parents from `id` loops back on itself.
    private static func createsCycle(_ id: String, direct: [String: String?]) -> Bool {
        var seen: Set<String> = [id]
        var cursor = direct[id] ?? nil
        while let next = cursor {
            if seen.contains(next) { return true }
            seen.insert(next)
            cursor = direct[next] ?? nil
        }
        return false
    }
}

/// Why a stacked branch's base no longer makes sense.
nonisolated enum StaleStack: Hashable, Sendable {
    /// The parent's PR was merged, so the branch should move onto develop.
    case parentMerged(parent: String, number: Int)
    /// The parent's PR was closed without merging.
    case parentClosed(parent: String, number: Int)

    /// The parent branch.
    var parent: String {
        switch self {
        case .parentMerged(let parent, _), .parentClosed(let parent, _): parent
        }
    }

    /// One-line explanation for the card, popover and inspector.
    var message: String {
        switch self {
        case .parentMerged(let parent, let number): "Parent \(parent) was merged (#\(number)). Move this branch onto the base branch."
        case .parentClosed(let parent, let number): "Parent \(parent) was closed without merging (#\(number))."
        }
    }
}

/// Flags stacked branches whose parent is finished.
nonisolated enum StaleStackRule {
    /// Returns why `branch` is stale, or `nil` when it's fine.
    ///
    /// - Parameters:
    ///   - ownPR: The branch's own PR. A finished branch isn't flagged.
    ///   - base: The branch it's based on.
    ///   - parentPR: The base branch's PR, if any.
    ///   - developBranch: The trunk; a branch based on it is never stale.
    static func check(
        branch: String,
        ownPR: PullRequestInfo?,
        base: String?,
        parentPR: PullRequestInfo?,
        developBranch: String
    ) -> StaleStack? {
        guard let base, base != branch, base != developBranch else { return nil }
        if let ownPR, ownPR.state != .open { return nil }
        guard let parentPR, parentPR.headRefName == base else { return nil }
        switch parentPR.state {
        case .open: return nil
        case .merged: return .parentMerged(parent: base, number: parentPR.number)
        case .closed: return .parentClosed(parent: base, number: parentPR.number)
        }
    }
}

/// Defaults for a new pull request.
nonisolated enum PullRequestRules {
    /// A title from the branch's commits: a lone commit's subject, otherwise the branch name made readable.
    ///
    /// `me/abc-12345-fix-login` becomes "ABC-12345 Fix login".
    static func defaultTitle(branch: String, commitSubjects: [String]) -> String {
        if commitSubjects.count == 1 { return commitSubjects[0] }
        let name = branch.split(separator: "/").last.map(String.init) ?? branch
        var words = name.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
        var ticket: String?
        if words.count >= 2, words[0].allSatisfy(\.isLetter), Int(words[1]) != nil {
            ticket = "\(words[0].uppercased())-\(words[1])"
            words.removeFirst(2)
        }
        var rest = words.joined(separator: " ")
        if let first = rest.first { rest = first.uppercased() + rest.dropFirst() }
        return [ticket, rest.isEmpty ? nil : rest].compactMap(\.self).joined(separator: " ")
    }

    /// A body listing the commits, used when the repository has no pull request template.
    static func defaultBody(commitSubjects: [String]) -> String {
        commitSubjects.reversed().map { "- \($0)" }.joined(separator: "\n")
    }

    /// Where GitHub looks for a pull request template, relative to the repository root.
    static let templatePaths = [
        ".github/pull_request_template.md",
        ".github/PULL_REQUEST_TEMPLATE.md",
        "pull_request_template.md",
        "PULL_REQUEST_TEMPLATE.md",
        "docs/pull_request_template.md",
        "docs/PULL_REQUEST_TEMPLATE.md",
    ]

    /// Reviewer logins from a comma- or space-separated field, without `@`.
    static func reviewers(from text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .map { $0.hasPrefix("@") ? String($0.dropFirst()) : String($0) }
            .filter { !$0.isEmpty }
    }
}
