import AppKit
import Foundation
import SweepitCore

// MARK: - Project build folders

extension AppModel {
    /// Folders the project build-folder probe scans: existing defaults plus the user's folders.
    var projectScanRoots: [String] {
        ProjectArtifactRules.scanRoots(userFolders: insights.projectFolders, environment: reclaimEngine.environment)
    }

    /// Default folders that exist on this Mac, shown read-only in Settings.
    var existingDefaultProjectRoots: [String] {
        ProjectArtifactRules.scanRoots(userFolders: [], environment: reclaimEngine.environment)
    }

    /// The reclaim engine for one clean. When project build folders are selected, its validator
    /// gains one exact, depth-0 scope per folder that `ProjectArtifactRules` re-confirms right now.
    /// Everything still goes through `PathValidator` → `ReclaimEngine` → `OperationLogStore`.
    func reclaimEngine(for items: [ScanItem]) -> ReclaimEngine {
        let artifactPaths = items
            .filter { $0.id == ProjectArtifactsProbe.itemID }
            .flatMap { $0.children.map(\.path) }
        guard !artifactPaths.isEmpty else { return reclaimEngine }
        let validator = reclaimEngine.pathValidator.addingProjectArtifactTargets(
            artifactPaths,
            scanRoots: projectScanRoots
        )
        return reclaimEngine.replacingPathValidator(validator)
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
