import AppKit
import Foundation
import Observation
import SweepitCore

enum SweepitTab: String, CaseIterable, Identifiable {
    case clean
    case explore
    case live

    var id: String { rawValue }

    var title: String {
        switch self {
        case .clean: "Clean"
        case .explore: "Explore"
        case .live: "Live"
        }
    }

    var systemImage: String {
        switch self {
        case .clean: "sparkles"
        case .explore: "square.grid.2x2"
        case .live: "waveform.path.ecg"
        }
    }
}

enum ExploreSubtab: String, CaseIterable, Identifiable {
    case diskMap
    case apps

    var id: String { rawValue }

    var title: String {
        switch self {
        case .diskMap: "Disk map"
        case .apps: "Apps"
        }
    }
}

@MainActor
@Observable
final class AppModel {
    var selectedTab: SweepitTab = .clean
    var exploreSubtab: ExploreSubtab = .diskMap
    var isShowingSettings = false
    var isTrendExpanded = false
    var isScanning = false
    var lastScannedAt: Date?

    var volume: VolumeSummary
    var fdaStatus: FullDiskAccessStatus
    var launchAtLoginState: LaunchAtLoginState
    var launchAtLoginError: String?

    var menuBarMetric: MenuBarMetric {
        didSet { settings.menuBarMetric = menuBarMetric }
    }

    var trashReviewItems: Bool {
        didSet { settings.trashReviewItems = trashReviewItems }
    }

    var dismissedFDABanner: Bool {
        didSet { settings.dismissedFDABanner = dismissedFDABanner }
    }

    // Populated by Milestone 2 (Scan) and Milestone 4 (Live).
    var reclaimableSafeBytes: Int64 = 0
    var reclaimableReviewBytes: Int64 = 0
    var liveCPUPercent: Double?

    private let settings: AppSettingsStore
    private let fdaChecker: FullDiskAccessChecker
    private let loginController: any LaunchAtLoginControlling

    init(
        settings: AppSettingsStore = AppSettingsStore(),
        fdaChecker: FullDiskAccessChecker = FullDiskAccessChecker(),
        loginController: any LaunchAtLoginControlling = SystemLaunchAtLoginController()
    ) {
        self.settings = settings
        self.fdaChecker = fdaChecker
        self.loginController = loginController

        self.menuBarMetric = settings.menuBarMetric
        self.trashReviewItems = settings.trashReviewItems
        self.dismissedFDABanner = settings.dismissedFDABanner

        self.volume = VolumeSummary.current() ?? VolumeSummary(
            name: "Macintosh HD",
            mountPath: "/",
            totalBytes: 0,
            availableBytes: 0
        )
        self.fdaStatus = fdaChecker.check()
        self.launchAtLoginState = loginController.currentState()
    }

    var totalReclaimableBytes: Int64 {
        reclaimableSafeBytes + reclaimableReviewBytes
    }

    var shouldShowFDABanner: Bool {
        fdaStatus == .denied && !dismissedFDABanner
    }

    var menuBarLabel: String {
        switch menuBarMetric {
        case .freeSpace:
            ByteFormatting.compactMenuBar(from: volume.availableBytes)
        case .reclaimable:
            totalReclaimableBytes > 0
                ? ByteFormatting.compactMenuBar(from: totalReclaimableBytes)
                : "—"
        case .cpuLoad:
            if let cpu = liveCPUPercent {
                "\(Int(cpu.rounded()))%"
            } else {
                "—%"
            }
        }
    }

    var menuBarFillFraction: Double {
        switch menuBarMetric {
        case .freeSpace:
            return volume.usedFraction
        case .reclaimable:
            guard volume.totalBytes > 0 else { return 0 }
            return min(1, Double(totalReclaimableBytes) / Double(volume.totalBytes))
        case .cpuLoad:
            return min(1, max(0, (liveCPUPercent ?? 0) / 100))
        }
    }

    var scanStatusText: String {
        if isScanning {
            return "Refreshing disk…"
        }
        guard let lastScannedAt else {
            return "Ready to scan"
        }
        let elapsed = Date().timeIntervalSince(lastScannedAt)
        if elapsed < 60 {
            return "Updated just now"
        }
        let minutes = Int(elapsed / 60)
        return "Updated \(minutes)m ago"
    }

    func refreshStatus() {
        isScanning = true
        volume = VolumeSummary.current() ?? volume
        fdaStatus = fdaChecker.check()
        launchAtLoginState = loginController.currentState()
        lastScannedAt = Date()

        Task {
            try? await Task.sleep(for: .milliseconds(350))
            isScanning = false
        }
    }

    func recheckFullDiskAccess() {
        fdaStatus = fdaChecker.check()
        if fdaStatus == .granted {
            dismissedFDABanner = false
        }
    }

    func openFullDiskAccessSettings() {
        NSWorkspace.shared.open(FullDiskAccessChecker.systemSettingsURL)
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            try loginController.setEnabled(enabled)
            launchAtLoginState = loginController.currentState()
        } catch {
            launchAtLoginError = error.localizedDescription
        }
    }
}
