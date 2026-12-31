import SwiftUI

/// App entry point: one main window plus Settings.
@main
struct WorktreesApp: App {
    /// Shared state for the window and Settings.
    @State private var store = WorkspaceStore()

    var body: some Scene {
        Window("Worktrees", id: "main") {
            RootScreen(store: store)
                .frame(minWidth: 960, minHeight: 600)
        }
        .commands {
            CommandGroup(after: .toolbar) {
                Button("Refresh") {
                    Task {
                        await store.refresh()
                        await store.refreshGitHub()
                    }
                }
                .keyboardShortcut("r")
                Button("Pull \(store.settings.developBranch)") { Task { await store.syncDevelop() } }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
            }
            CommandGroup(after: .newItem) {
                Button("New project…") { store.sheet = .newProject }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }

        WindowGroup("New Pull Request", id: PullRequestWindow.id, for: String.self) { $path in
            if let path {
                PullRequestWindow(store: store, path: path)
            }
        }
        .defaultSize(width: 860, height: 640)
        .windowResizability(.contentMinSize)

        Settings {
            SettingsScreen(store: store)
        }
    }
}
