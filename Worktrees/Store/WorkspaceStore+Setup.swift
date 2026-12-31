import AppKit

extension WorkspaceStore {
    /// Asks for a checkout and switches the app to it.
    func chooseRepository() {
        Task {
            guard let detected = await detectSettingsForChosenRepository() else { return }
            apply(settings: detected)
        }
    }

    /// Asks for a checkout and returns settings detected from it, or `nil` if cancelled or it isn't a git repository.
    func detectSettingsForChosenRepository() async -> AppSettings? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose a git repository"
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            return try await RepositorySetup.settings(forRepositoryAt: url, keeping: settings)
        } catch {
            errorMessage = "\(url.path) isn't a git repository."
            return nil
        }
    }
}
