import Foundation

/// The live readout displayed beside the ring gauge in the macOS menu bar.
public enum MenuBarMetric: String, Codable, Sendable, CaseIterable, Identifiable {
    case freeSpace
    case reclaimable
    case cpuLoad

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .freeSpace: "Free space"
        case .reclaimable: "Selected to clean"
        case .cpuLoad: "CPU load"
        }
    }
}
