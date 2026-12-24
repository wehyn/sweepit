import SweepitCore
import SwiftUI

/// Confirmation for clearing one app's cache or uninstalling it.
struct AppActionConfirmation: View {
    @Bindable var model: AppModel
    let pending: PendingAppAction

    var body: some View {
        let items = model.pendingAppActionItem.map { [$0] } ?? []
        let context: ConfirmationContext = switch pending.action {
        case .clearCache:
            ConfirmationContext(
                title: "Clear \(pending.app.displayName) cache",
                subtitle: "Removes the app's cache folders. They rebuild automatically the next time it runs. Its data and settings are kept.",
                confirmVerb: "Clear",
                progressVerb: "Clearing…",
                footnote: "Only these paths are allowed. Each is verified before removal, symlinks are refused, and the run is logged."
            )
        case .uninstall:
            ConfirmationContext(
                title: "Uninstall \(pending.app.displayName)",
                subtitle: "Moves the app and the leftovers you keep ticked to the Trash, so you can put them back. Matched by bundle ID \(pending.app.bundleID) only.",
                confirmVerb: "Move to Trash",
                progressVerb: "Moving to Trash…",
                footnote: "Everything goes to the Trash, never deleted. Each path is verified before it moves, symlinks are refused, and the run is logged.",
                pathPicker: ConfirmationContext.PathPicker(
                    candidates: model.pendingUninstallCandidates,
                    lockedPaths: [pending.app.bundlePath],
                    onToggle: { child in model.toggleUninstallPath(child) }
                )
            )
        }

        return CleanConfirmationSheet(
            items: items,
            trashReviewItems: true,
            runningAppConflicts: [],
            isCleaning: model.isCleaning,
            progress: model.cleanProgress,
            context: context,
            onCancel: { model.cancelPendingAppAction() },
            onConfirm: { model.confirmPendingAppAction() }
        )
    }
}
