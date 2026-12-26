import SweepitCore
import SwiftUI

/// Settings for the low-space alert, project folders and stored history.
struct SettingsInsightsSection: View {
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    @State private var isConfirmingForget = false

    var body: some View {
        alerts
        projects
        history
    }

    // MARK: - Alerts

    private var alerts: some View {
        Section("Alerts") {
            Toggle(isOn: Binding(
                get: { model.insights.lowSpaceAlertEnabled },
                set: { model.setLowSpaceAlertEnabled($0) }
            )) {
                SettingsLabel(
                    title: "Low space alert",
                    subtitle: model.insights.notificationMessage ?? "Notifies you once when free space runs low.",
                    isWarning: model.insights.notificationMessage != nil
                )
            }
            Picker("Alert when free space is below", selection: Binding(
                get: { model.insights.lowSpaceThreshold },
                set: { model.setLowSpaceThreshold($0) }
            )) {
                ForEach(LowSpaceThreshold.allCases) { threshold in
                    Text(threshold.title).tag(threshold)
                }
            }
        }
    }

    // MARK: - Projects

    private var projects: some View {
        let defaults = model.insights.defaultProjectRoots ?? []
        let added = model.insights.projectFolders
        return Section("Projects") {
            ForEach(defaults, id: \.self) { path in
                folderRow(path, removable: false)
            }
            ForEach(added, id: \.self) { path in
                folderRow(path, removable: true)
            }
            LabeledContent {
                Button("Add Folder…") { model.addProjectFolder() }
            } label: {
                SettingsLabel(
                    title: model.insights.defaultProjectRoots?.isEmpty == true && added.isEmpty ? "No project folders found" : "Project folders",
                    subtitle: model.insights.projectFolderMessage ?? "Sweepit looks here for build folders in projects you haven't touched for 14 days. Your code is never removed.",
                    isWarning: model.insights.projectFolderMessage != nil
                )
            }
        }
    }

    private func folderRow(_ path: String, removable: Bool) -> some View {
        LabeledContent {
            if removable {
                Button("Stop scanning \(abbreviated(path))", systemImage: "minus.circle") {
                    model.removeProjectFolder(path)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Stop scanning this folder")
            } else {
                if colorScheme == .light {
                    Text("Built in").foregroundStyle(SweepitColor.muted)
                } else {
                    Text("Built in")
                }
            }
        } label: {
            Label(abbreviated(path), systemImage: "folder")
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
        }
    }

    private func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: - History

    private var history: some View {
        Section("History") {
            LabeledContent {
                Button("Show…") { model.openOperationLog() }
                    .accessibilityLabel("Show Activity")
            } label: {
                SettingsLabel(title: "Activity", subtitle: "Everything Sweepit has removed.")
            }
            LabeledContent {
                Button("Forget…") { isConfirmingForget = true }
                    .accessibilityLabel("Forget storage history")
                    .disabled(!model.hasHistory)
            } label: {
                SettingsLabel(
                    title: "Storage history",
                    subtitle: model.hasHistory ? "Past free space and item sizes, kept on this Mac." : "Nothing stored yet."
                )
            }
        }
        .confirmationDialog("Forget storage history?", isPresented: $isConfirmingForget) {
            Button("Forget History", role: .destructive) {
                model.forgetHistory()
            }
        } message: {
            Text("Deletes the free space and item size history stored on this Mac. Your Activity list is kept.")
        }
    }
}
