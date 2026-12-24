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

    /// The reclaim engine for one clean. When project build folders or Application Support cache
    /// folders are selected, its validator gains one exact, depth-0 scope per folder that the
    /// respective rules re-confirm right now. Everything still goes through
    /// `PathValidator` → `ReclaimEngine` → `OperationLogStore`.
    func reclaimEngine(for items: [ScanItem]) -> ReclaimEngine {
        var validator = reclaimEngine.pathValidator
        var changed = false

        let artifactPaths = items
            .filter { $0.id == ProjectArtifactsProbe.itemID }
            .flatMap { $0.children.isEmpty ? $0.targetPaths : $0.children.map(\.path) }
        if !artifactPaths.isEmpty {
            validator = validator.addingProjectArtifactTargets(
                artifactPaths,
                scanRoots: projectScanRoots
            )
            changed = true
        }

        let appSupportPaths = items
            .filter {
                $0.id.hasPrefix(AppSupportCachesProbe.itemIDPrefix)
                    || $0.id == AppSupportServiceWorkersProbe.itemID
            }
            .flatMap { $0.children.isEmpty ? $0.targetPaths : $0.children.map(\.path) }
        if !appSupportPaths.isEmpty {
            validator = validator.addingAppSupportCacheTargets(appSupportPaths)
            changed = true
        }

        let known = items.filter { KnownCleanupKind(rawValue: $0.id) != nil }
        if !known.isEmpty {
            validator = validator.addingKnownCleanupTargets(
                known.flatMap { $0.children.map(\.path) },
                kinds: Set(known.compactMap { KnownCleanupKind(rawValue: $0.id) })
            )
            changed = true
        }

        return changed ? reclaimEngine.replacingPathValidator(validator) : reclaimEngine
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
