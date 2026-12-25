import AppKit
import Foundation
import SweepitCore

// MARK: - Project build folders

extension AppModel {
    /// Looks up the default folders shown read-only in Settings, off the main actor.
    func loadDefaultProjectRoots() {
        insights.projectRootsTask?.cancel()
        let environment = reclaimEngine.environment
        insights.projectRootsTask = Task { [weak self] in
            let roots = await Task.detached(priority: .userInitiated) {
                ProjectArtifactRules.scanRoots(userFolders: [], environment: environment)
            }.value
            guard !Task.isCancelled else { return }
            self?.insights.defaultProjectRoots = roots
        }
    }

    func addProjectFolder() {
        insights.projectFolderMessage = nil
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Add Folder"
        panel.message = "Choose a folder that holds your projects. Sweepit only lists build output in projects idle for 14+ days."
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory())
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }

        let path = (url.standardizedFileURL.path as NSString).standardizingPath
        guard ProjectArtifactRules.isAcceptableScanRoot(path, environment: reclaimEngine.environment) else {
            insights.projectFolderMessage = "Choose a folder inside your home folder, outside Library, Pictures, Movies and Music."
            return
        }
        guard !insights.projectFolders.contains(path) else { return }
        insights.projectFolders.append(path)
        settings.projectArtifactFolders = insights.projectFolders
        refreshStatus()
    }

    func removeProjectFolder(_ path: String) {
        insights.projectFolderMessage = nil
        insights.projectFolders.removeAll { $0 == path }
        settings.projectArtifactFolders = insights.projectFolders
        refreshStatus()
    }
}
