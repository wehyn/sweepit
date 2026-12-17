import SweepitCore
import SwiftUI

/// Milestone 7 settings: low-space alert, project folders for build output, and Forget history.
struct SettingsInsightsSection: View {
    @Bindable var model: AppModel

    @State private var isShowingProjectFolders = false
    @State private var isConfirmingForget = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            lowSpaceAlert
            projectFolders
            forgetHistory
        }
        .padding(.horizontal, 6)
    }

    private var lowSpaceAlert: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text("Warn when free space drops below")
                    .font(.system(size: 12.5))
                    .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 2)

                Picker("", selection: Binding(
                    get: { model.insights.lowSpaceThreshold },
                    set: { model.setLowSpaceThreshold($0) }
                )) {
                    ForEach(LowSpaceThreshold.allCases) { threshold in
                        Text(threshold.title).tag(threshold)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .controlSize(.small)
                .fixedSize()

                Toggle("Warn when free space drops below", isOn: Binding(
                    get: { model.insights.lowSpaceAlertEnabled },
                    set: { model.setLowSpaceAlertEnabled($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            Text(model.insights.notificationMessage ?? "Notifies once when free space drops below this")
                .font(.system(size: 10.5))
                .foregroundStyle(model.insights.notificationMessage == nil ? Color.secondary : SweepitColor.review)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var projectFolders: some View {
        DisclosureGroup(isExpanded: $isShowingProjectFolders) {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(model.existingDefaultProjectRoots, id: \.self) { path in
                    folderRow(path, removable: false)
                }
                ForEach(model.insights.projectFolders, id: \.self) { path in
                    folderRow(path, removable: true)
                }
                if model.existingDefaultProjectRoots.isEmpty && model.insights.projectFolders.isEmpty {
                    Text("No project folders found")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Button("Add Folder…") {
                    model.addProjectFolder()
                }
                .buttonStyle(.link)
                .font(.system(size: 11.5))
                if let message = model.insights.projectFolderMessage {
                    Text(message)
                        .font(.system(size: 10.5))
                        .foregroundStyle(SweepitColor.review)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.top, 3)
        } label: {
            Text("Project folders")
                .font(.system(size: 12.5))
        }
    }

    private func folderRow(_ path: String, removable: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: "folder")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
            Text(abbreviated(path))
                .font(.system(size: 11))
                .foregroundStyle(removable ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 2)
            if removable {
                Button {
                    model.removeProjectFolder(path)
                } label: {
                    Image(systemName: "minus.circle")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Stop scanning this folder")
            }
        }
    }

    private var forgetHistory: some View {
        Button("Forget history…") {
            isConfirmingForget = true
        }
        .buttonStyle(.link)
        .font(.system(size: 11.5))
        .disabled(!model.hasHistory)
        .confirmationDialog("Forget storage history?", isPresented: $isConfirmingForget) {
            Button("Forget History", role: .destructive) {
                model.forgetHistory()
            }
        } message: {
            Text("Deletes the free-space and item-size history stored on this Mac. The operation log is kept.")
        }
    }

    private func abbreviated(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}
