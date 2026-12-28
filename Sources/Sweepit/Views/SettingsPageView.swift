import AppKit
import ServiceManagement
import SweepitCore
import SwiftUI

/// All settings on one page, as a standard grouped form.
struct SettingsPageView: View {
    @Bindable var model: AppModel
    @ObservedObject private var updates = UpdateManager.shared

    var body: some View {
        Form {
            menuBarSection
            generalSection
            updatesSection
            SettingsInsightsSection(model: model)
            quitSection
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .scrollIndicators(.never)
    }

    /// `swift run` has no Info.plist, so there is no version to show.
    private var versionText: String {
        guard model.isBundledApp,
              let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        else { return "Sweepit" }
        return "Sweepit \(version)"
    }

    // MARK: - Menu bar

    private var menuBarSection: some View {
        Section {
            Picker("Show in the menu bar", selection: $model.menuBarMetric) {
                ForEach(MenuBarMetric.allCases) { metric in
                    Text("\(metric.title) (\(previewValue(for: metric)))").tag(metric)
                }
            }
        } header: {
            Text("Settings")
                .font(.title.weight(.bold))
                .foregroundStyle(Color.primary)
                .padding(.bottom, SweepitTokens.relatedGap)
        }
    }

    private func previewValue(for metric: MenuBarMetric) -> String {
        switch metric {
        case .freeSpace:
            return ByteFormatting.compactMenuBar(from: model.volume.availableBytes)
        case .reclaimable:
            return model.selectedSizeLabel
        case .cpuLoad:
            if let cpu = model.liveCPUPercent {
                return "\(Int(cpu.rounded()))%"
            } else {
                return "—%"
            }
        case .memoryUsed:
            return model.liveMemoryMetrics.map { ByteFormatting.memory(from: $0.usedBytes) } ?? "—"
        case .memoryAndCPU:
            if let memory = model.liveMemoryMetrics {
                let label = ByteFormatting.memory(from: memory.usedBytes)
                if let cpu = model.liveCPUPercent {
                    return "\(label) · \(Int(cpu.rounded()))%"
                }
                return "\(label) · —%"
            }
            return "— · —%"
        }
    }

    // MARK: - General

    private var generalSection: some View {
        Section("General") {
            loginRow
            Toggle(isOn: $model.trashReviewItems) {
                SettingsLabel(title: "Move Review items to the Trash", subtitle: trashSubtitle)
            }
            fullDiskAccessRow
        }
    }

    @ViewBuilder
    private var loginRow: some View {
        Toggle(isOn: Binding(
            get: { model.launchAtLoginState == .enabled },
            set: { model.setLaunchAtLogin($0) }
        )) {
            SettingsLabel(title: "Open at login", subtitle: loginMessage, isWarning: isLoginWarning)
        }
        .disabled(model.launchAtLoginState == .unavailable)
        if model.launchAtLoginState == .requiresApproval {
            Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                .help("Open Login Items in System Settings")
        }
    }

    private var loginMessage: String? {
        if let error = model.launchAtLoginError { return error }
        return switch model.launchAtLoginState {
        case .requiresApproval: "Allow Sweepit under Login Items in System Settings."
        case .unavailable: "Available when run as Sweepit.app."
        case .enabled, .disabled: nil
        }
    }

    private var isLoginWarning: Bool {
        model.launchAtLoginError != nil || model.launchAtLoginState == .requiresApproval
    }

    /// Some items don't follow this switch: see `ScanItem.movesToTrash`.
    private var trashSubtitle: String {
        model.trashReviewItems
            ? "You can put them back until you empty the Trash. Simulator runtimes and what's already in the Trash are always deleted for good."
            : "Review items are deleted for good. Only project build folders and unused Node versions still go to the Trash."
    }

    private var updatesSection: some View {
        Section("Software Update") {
            if updates.isConfigured {
                Toggle("Automatically check for updates", isOn: Binding(
                    get: { updates.checks },
                    set: { updates.setChecks($0) }
                ))
                Toggle("Automatically download and install updates", isOn: Binding(
                    get: { updates.checks && updates.installs },
                    set: { updates.setInstalls($0) }
                ))
                .disabled(!updates.checks)
                Button("Check for Updates…", action: updates.checkForUpdates)
                    .disabled(!updates.canCheck || model.isCleaning)
                if model.isCleaning {
                    Text("Sweepit will wait until cleaning finishes before restarting for an update.").foregroundStyle(.secondary)
                }
            } else {
                Text("Updates are unavailable in this build.").foregroundStyle(.secondary)
            }
        }
    }

    private var fullDiskAccessRow: some View {
        LabeledContent {
            HStack {
                if model.fdaStatus != .granted {
                    Button("Open…") { model.openFullDiskAccessSettings() }
                        .help("Open Full Disk Access in System Settings")
                        .accessibilityLabel("Open Full Disk Access in System Settings")
                }
                Button("Check Again") { model.recheckFullDiskAccess() }
                    .help("Check Full Disk Access again")
            }
        } label: {
            SettingsLabel(title: "Full Disk Access", subtitle: fullDiskAccessMessage, isWarning: model.fdaStatus == .denied)
        }
    }

    private var fullDiskAccessMessage: String {
        switch model.fdaStatus {
        case .granted: "On"
        case .denied: "Off. Some folders can't be scanned."
        case .unknown: "Sweepit can't tell if this is on."
        }
    }

    // MARK: - Quit

    private var quitSection: some View {
        Section {
            LabeledContent(versionText) {
                Button("Quit Sweepit") { NSApplication.shared.terminate(nil) }
                    .disabled(model.isCleaning)
                    .help("Quit Sweepit (⌘Q)")
            }
        }
    }
}

/// Title of a settings row with an optional message under it, which wraps rather than being cut off.
struct SettingsLabel: View {
    let title: String
    var subtitle: String?
    var isWarning = false

    var body: some View {
        Text(title)
        if let subtitle {
            Text(subtitle)
                .foregroundStyle(isWarning ? AnyShapeStyle(SweepitColor.warningText) : AnyShapeStyle(SweepitColor.muted))
        }
    }
}
