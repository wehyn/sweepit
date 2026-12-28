import Foundation

/// Raw cumulative CPU tick counters summed across active processor cores.
public struct CPUTicks: Equatable, Sendable {
    public let user: UInt64
    public let system: UInt64
    public let idle: UInt64
    public let nice: UInt64

    public static let zero = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)

    public init(user: UInt64, system: UInt64, idle: UInt64, nice: UInt64) {
        self.user = user
        self.system = system
        self.idle = idle
        self.nice = nice
    }
}

/// CPU utilization breakdown, core counts, and Unix load averages.
public struct CPUMetrics: Equatable, Sendable {
    public let totalPercent: Double
    public let userPercent: Double
    public let systemPercent: Double
    public let idlePercent: Double
    public let activeCoreCount: Int
    public let logicalCoreCount: Int
    public let loadAverage1m: Double
    public let loadAverage5m: Double
    public let loadAverage15m: Double

    public init(
        totalPercent: Double,
        userPercent: Double,
        systemPercent: Double,
        idlePercent: Double,
        activeCoreCount: Int,
        logicalCoreCount: Int,
        loadAverage1m: Double,
        loadAverage5m: Double,
        loadAverage15m: Double
    ) {
        self.totalPercent = min(100, max(0, totalPercent.isFinite ? totalPercent : 0))
        self.userPercent = min(100, max(0, userPercent.isFinite ? userPercent : 0))
        self.systemPercent = min(100, max(0, systemPercent.isFinite ? systemPercent : 0))
        self.idlePercent = min(100, max(0, idlePercent.isFinite ? idlePercent : 0))
        self.activeCoreCount = max(1, activeCoreCount)
        self.logicalCoreCount = max(1, logicalCoreCount)
        self.loadAverage1m = max(0, loadAverage1m.isFinite ? loadAverage1m : 0)
        self.loadAverage5m = max(0, loadAverage5m.isFinite ? loadAverage5m : 0)
        self.loadAverage15m = max(0, loadAverage15m.isFinite ? loadAverage15m : 0)
    }
}

/// System-wide VM memory pressure classification.
public enum MemoryPressureLevel: String, Equatable, Sendable, CaseIterable {
    case nominal
    case warning
    case critical

    public var displayTitle: String {
        switch self {
        case .nominal: "Normal"
        case .warning: "Warning"
        case .critical: "Critical"
        }
    }
}

/// Physical memory breakdown, swap footprint, and VM pressure level.
public struct MemoryMetrics: Equatable, Sendable {
    public let totalBytes: Int64
    public let usedBytes: Int64
    public let appBytes: Int64
    public let wiredBytes: Int64
    public let compressedBytes: Int64
    public let cachedBytes: Int64
    public let swapUsedBytes: Int64
    public let pressure: MemoryPressureLevel

    public init(
        totalBytes: Int64,
        usedBytes: Int64,
        appBytes: Int64,
        wiredBytes: Int64,
        compressedBytes: Int64,
        cachedBytes: Int64,
        swapUsedBytes: Int64,
        pressure: MemoryPressureLevel
    ) {
        let clampedTotal = max(0, totalBytes)
        self.totalBytes = clampedTotal
        self.usedBytes = min(clampedTotal, max(0, usedBytes))
        self.appBytes = min(clampedTotal, max(0, appBytes))
        self.wiredBytes = min(clampedTotal, max(0, wiredBytes))
        self.compressedBytes = min(clampedTotal, max(0, compressedBytes))
        self.cachedBytes = max(0, cachedBytes)
        self.swapUsedBytes = max(0, swapUsedBytes)
        self.pressure = pressure
    }

    public var freeBytes: Int64 {
        max(0, totalBytes - usedBytes)
    }

    public var usedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(usedBytes) / Double(totalBytes)))
    }

    public var appFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(appBytes) / Double(totalBytes)))
    }

    public var wiredFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(wiredBytes) / Double(totalBytes)))
    }

    public var compressedFraction: Double {
        guard totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(compressedBytes) / Double(totalBytes)))
    }

    public var freeFraction: Double {
        max(0, 1 - min(1, appFraction + wiredFraction + compressedFraction))
    }
}

/// Aggregate network throughput and cumulative interface byte counters.
public struct NetworkMetrics: Equatable, Sendable {
    public let downloadBytesPerSec: Double
    public let uploadBytesPerSec: Double
    public let totalBytesIn: UInt64
    public let totalBytesOut: UInt64

    public init(
        downloadBytesPerSec: Double,
        uploadBytesPerSec: Double,
        totalBytesIn: UInt64,
        totalBytesOut: UInt64
    ) {
        self.downloadBytesPerSec = max(0, downloadBytesPerSec.isFinite ? downloadBytesPerSec : 0)
        self.uploadBytesPerSec = max(0, uploadBytesPerSec.isFinite ? uploadBytesPerSec : 0)
        self.totalBytesIn = totalBytesIn
        self.totalBytesOut = totalBytesOut
    }
}

/// Aggregate block storage throughput and cumulative read/write counters.
public struct DiskIOMetrics: Equatable, Sendable {
    public let readBytesPerSec: Double
    public let writeBytesPerSec: Double
    public let totalBytesRead: UInt64
    public let totalBytesWritten: UInt64

    public init(
        readBytesPerSec: Double,
        writeBytesPerSec: Double,
        totalBytesRead: UInt64,
        totalBytesWritten: UInt64
    ) {
        self.readBytesPerSec = max(0, readBytesPerSec.isFinite ? readBytesPerSec : 0)
        self.writeBytesPerSec = max(0, writeBytesPerSec.isFinite ? writeBytesPerSec : 0)
        self.totalBytesRead = totalBytesRead
        self.totalBytesWritten = totalBytesWritten
    }
}

/// Where the Mac's power comes from right now.
public enum PowerSource: Equatable, Sendable {
    case adapter
    /// The adapter runs the Mac and fills the battery.
    case adapterCharging
    /// The adapter can't keep up, so the battery helps.
    case adapterAndBattery
    case battery
}

/// Internal battery telemetry, omitted (`nil`) on desktop Macs without a battery.
public struct BatteryMetrics: Equatable, Sendable {
    public let chargePercent: Int
    public let isCharging: Bool
    public let isPluggedIn: Bool
    public let timeRemainingMinutes: Int?
    public let powerWatts: Double?
    /// What the battery gave at its last update, 0 while it charges. `nil` when unknown.
    public let drainWatts: Double?
    /// When the battery last updated its readings, in seconds. Polls in between get the same readings again.
    public let updateTime: Int?
    /// Whether the battery keeps draining while plugged in; see `DrainTracker`.
    var isDrainSteady = false
    /// The most the connected adapter can deliver.
    public let adapterWatts: Int?

    public init(
        chargePercent: Int,
        isCharging: Bool,
        isPluggedIn: Bool,
        timeRemainingMinutes: Int?,
        powerWatts: Double?,
        drainWatts: Double? = nil,
        updateTime: Int? = nil,
        adapterWatts: Int? = nil
    ) {
        self.chargePercent = min(100, max(0, chargePercent))
        self.isCharging = isCharging
        self.isPluggedIn = isPluggedIn
        if let minutes = timeRemainingMinutes, minutes > 0 {
            self.timeRemainingMinutes = minutes
        } else {
            self.timeRemainingMinutes = nil
        }
        if let watts = powerWatts, watts.isFinite, watts >= 0 {
            self.powerWatts = watts
        } else {
            self.powerWatts = nil
        }
        self.drainWatts = drainWatts
        self.updateTime = updateTime
        self.adapterWatts = adapterWatts.flatMap { isPluggedIn && $0 > 0 ? $0 : nil }
    }

    public var powerSource: PowerSource {
        guard isPluggedIn else { return .battery }
        if isDrainSteady { return .adapterAndBattery }
        return isCharging ? .adapterCharging : .adapter
    }
}

/// Decides whether a plugged-in Mac really uses its battery too: only after two battery updates in a row show a drain.
/// The battery updates about once a minute, so a single brief drain would otherwise stay on screen until the next one.
struct DrainTracker {
    /// One watt empties a laptop battery by only 1 or 2% an hour. Less than that is measurement noise or upkeep,
    /// while a Mac that needs more than its adapter gives takes several watts.
    static let thresholdWatts = 1.0
    /// Updates further apart, such as before and after sleep, say nothing about the time between them.
    static let maxSecondsBetweenUpdates = 180

    private var last: (time: Int, isDraining: Bool)?
    private var isSteady = false

    mutating func isSteady(after battery: BatteryMetrics?) -> Bool {
        guard let battery, let time = battery.updateTime else {
            self = DrainTracker()
            return false
        }
        guard battery.isPluggedIn else {
            // Remembered as no drain, because the same reading can still be there just after plugging in.
            last = (time, false)
            isSteady = false
            return false
        }
        if time == last?.time { return isSteady }

        let isDraining = (battery.drainWatts ?? 0) >= Self.thresholdWatts
        let follows = last.map { $0.isDraining && (1...Self.maxSecondsBetweenUpdates).contains(time - $0.time) } ?? false
        isSteady = isDraining && follows
        last = (time, isDraining)
        return isSteady
    }
}

/// `Sendable` mapping of `ProcessInfo.ThermalState`.
public enum ThermalLevel: String, Equatable, Sendable, CaseIterable {
    case nominal
    case fair
    case serious
    case critical

    public init(processInfoState: ProcessInfo.ThermalState) {
        switch processInfoState {
        case .nominal: self = .nominal
        case .fair: self = .fair
        case .serious: self = .serious
        case .critical: self = .critical
        @unknown default: self = .nominal
        }
    }

    public var displayTitle: String {
        switch self {
        case .nominal: "Nominal"
        case .fair: "Fair"
        case .serious: "Serious"
        case .critical: "Critical"
        }
    }
}

/// Complete point-in-time live system telemetry snapshot.
public struct SystemMetricsSnapshot: Equatable, Sendable {
    public let timestamp: Date
    public let cpu: CPUMetrics
    public let memory: MemoryMetrics
    public let network: NetworkMetrics
    public let diskIO: DiskIOMetrics
    public let battery: BatteryMetrics?
    public let thermal: ThermalLevel
    /// Hottest part of the chip in degrees Celsius, or `nil` where it can't be read.
    public let chipTemperature: Double?

    public init(
        timestamp: Date,
        cpu: CPUMetrics,
        memory: MemoryMetrics,
        network: NetworkMetrics,
        diskIO: DiskIOMetrics,
        battery: BatteryMetrics?,
        thermal: ThermalLevel,
        chipTemperature: Double? = nil
    ) {
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.network = network
        self.diskIO = diskIO
        self.battery = battery
        self.thermal = thermal
        self.chipTemperature = chipTemperature
    }

    /// `false` once the reading is too old to be shown as live: a few missed updates.
    public func isRecent(now: Date) -> Bool {
        now.timeIntervalSince(timestamp) < 5
    }
}

/// Lightweight live reading used by the menu bar when it only needs RAM and CPU.
public struct MemoryAndCPUReading: Equatable, Sendable {
    public let timestamp: Date
    public let memory: MemoryMetrics
    public let cpuPercent: Double?

    public init(timestamp: Date, memory: MemoryMetrics, cpuPercent: Double?) {
        self.timestamp = timestamp
        self.memory = memory
        if let cpuPercent, cpuPercent.isFinite {
            self.cpuPercent = min(100, max(0, cpuPercent))
        } else {
            self.cpuPercent = nil
        }
    }
}

/// Pure, deterministic math helpers for live metrics delta calculations and history management.
public enum MetricsMath {
    public struct CPUPercentages: Equatable, Sendable {
        public let total: Double
        public let user: Double
        public let system: Double
        public let idle: Double

        public init(total: Double, user: Double, system: Double, idle: Double) {
            self.total = total
            self.user = user
            self.system = system
            self.idle = idle
        }
    }

    /// Computes clamped 0...100% CPU percentages from two cumulative tick snapshots.
    /// Safely returns 0% active / 100% idle if total delta is zero or counters regressed.
    public static func cpuPercentages(previous: CPUTicks, current: CPUTicks) -> CPUPercentages {
        let userDelta = current.user >= previous.user ? current.user - previous.user : 0
        let niceDelta = current.nice >= previous.nice ? current.nice - previous.nice : 0
        let systemDelta = current.system >= previous.system ? current.system - previous.system : 0
        let idleDelta = current.idle >= previous.idle ? current.idle - previous.idle : 0

        let effectiveUser = Double(userDelta) + Double(niceDelta)
        let effectiveSystem = Double(systemDelta)
        let effectiveIdle = Double(idleDelta)
        let total = effectiveUser + effectiveSystem + effectiveIdle

        guard total > 0 else {
            return CPUPercentages(total: 0, user: 0, system: 0, idle: 100)
        }

        let userPercent = min(100, max(0, (effectiveUser / total) * 100))
        let systemPercent = min(100, max(0, (effectiveSystem / total) * 100))
        let idlePercent = min(100, max(0, (effectiveIdle / total) * 100))
        let totalPercent = min(100, max(0, userPercent + systemPercent))

        return CPUPercentages(
            total: totalPercent,
            user: userPercent,
            system: systemPercent,
            idle: idlePercent
        )
    }

    /// Computes bytes-per-second from monotonic counters, safely returning 0 on reset, wrap, or non-positive elapsed time.
    public static func ratePerSecond(previous: UInt64, current: UInt64, elapsedSeconds: Double) -> Double {
        guard elapsedSeconds.isFinite, elapsedSeconds > 0, current >= previous else {
            return 0
        }
        return Double(current - previous) / elapsedSeconds
    }

    /// Computes per-process CPU percentage from Mach nanosecond deltas over wall/monotonic elapsed time.
    /// May exceed 100% on multi-core Macs (e.g. 240% during parallel builds).
    public static func processCPUPercent(
        previousNanoseconds: UInt64,
        currentNanoseconds: UInt64,
        elapsedSeconds: Double
    ) -> Double {
        guard elapsedSeconds.isFinite, elapsedSeconds > 0, currentNanoseconds >= previousNanoseconds else {
            return 0
        }
        let deltaSeconds = Double(currentNanoseconds - previousNanoseconds) / 1_000_000_000.0
        return max(0, (deltaSeconds / elapsedSeconds) * 100.0)
    }

    /// Normalizes a process CPU percentage into `0...1` relative to `max(100, maxProcessCPU)` so multi-core loads never overflow.
    public static func normalizedBarFraction(cpuPercent: Double, maxProcessCPU: Double) -> Double {
        guard cpuPercent.isFinite, cpuPercent > 0 else { return 0 }
        let ceiling = max(100.0, maxProcessCPU.isFinite ? maxProcessCPU : 100.0)
        return min(1.0, max(0.0, cpuPercent / ceiling))
    }

    /// Maps Darwin `kern.memorystatus_vm_pressure_level` (1=normal, 2=warn, 4=critical) with a ratio fallback.
    public static func classifyMemoryPressure(
        darwinPressureLevel: Int32?,
        usedBytes: Int64,
        totalBytes: Int64
    ) -> MemoryPressureLevel {
        if let level = darwinPressureLevel, level > 0 {
            if level >= 4 {
                return .critical
            } else if level >= 2 {
                return .warning
            } else {
                return .nominal
            }
        }
        guard totalBytes > 0 else { return .nominal }
        let ratio = Double(max(0, usedBytes)) / Double(totalBytes)
        if ratio >= 0.90 {
            return .critical
        } else if ratio >= 0.75 {
            return .warning
        } else {
            return .nominal
        }
    }

    /// Filters out virtual/tunnel interfaces (e.g. `utun*`, `awdl*`, `llw*`, `lo*`) that would
    /// double-count traffic already measured on physical NICs (`en*`, `pdp_ip*`).
    public static func isPhysicalNetworkInterface(_ name: String) -> Bool {
        name.hasPrefix("en") || name.hasPrefix("pdp_ip")
    }

    /// Appends a sample to a rolling history array while capping its length at `maxCount`.
    public static func appendRolling<T>(_ value: T, to history: [T], maxCount: Int) -> [T] {
        guard maxCount > 0 else { return [] }
        var updated = history
        updated.append(value)
        if updated.count > maxCount {
            updated.removeFirst(updated.count - maxCount)
        }
        return updated
    }
}

public extension ByteFormatting {
    /// Formats a throughput rate in bytes/sec (e.g. `0 B/s`, `4.2 MB/s`, `1.2 GB/s`).
    static func rate(bytesPerSecond: Double) -> String {
        let clamped = bytesPerSecond.isFinite ? max(0, bytesPerSecond) : 0
        let kb = 1_000.0
        let mb = 1_000_000.0
        let gb = 1_000_000_000.0

        if clamped >= gb {
            let value = clamped / gb
            return value >= 100 ? String(format: "%.0f GB/s", value) : String(format: "%.1f GB/s", value)
        } else if clamped >= mb {
            let value = clamped / mb
            return value >= 100 ? String(format: "%.0f MB/s", value) : String(format: "%.1f MB/s", value)
        } else if clamped >= kb {
            let value = clamped / kb
            return value >= 100 ? String(format: "%.0f KB/s", value) : String(format: "%.1f KB/s", value)
        } else {
            return "\(Int(clamped.rounded())) B/s"
        }
    }

    /// Formats RAM/memory footprints using binary units (1 GB = 1,073,741,824 bytes), matching macOS Activity Monitor.
    static func memory(from bytes: Int64) -> String {
        let clamped = Double(max(0, bytes))
        let gib = 1_073_741_824.0
        let mib = 1_048_576.0
        let kib = 1_024.0

        if clamped >= gib {
            let value = clamped / gib
            return value >= 100 ? String(format: "%.0f GB", value) : String(format: "%.1f GB", value)
        } else if clamped >= mib {
            let value = clamped / mib
            return value >= 10 ? String(format: "%.0f MB", value) : String(format: "%.1f MB", value)
        } else if clamped >= kib {
            return String(format: "%.0f KB", clamped / kib)
        } else {
            return "\(Int64(clamped)) B"
        }
    }

    /// Compact memory capacity formatting that omits `.0` for exact whole GB capacities (e.g. `16 GB`, `32 GB`).
    static func memoryCapacity(from bytes: Int64) -> String {
        let clamped = Double(max(0, bytes))
        let gib = 1_073_741_824.0
        if clamped >= gib {
            let value = clamped / gib
            let rounded = value.rounded()
            if abs(value - rounded) < 0.05 {
                return "\(Int(rounded)) GB"
            }
            return String(format: "%.1f GB", value)
        }
        return memory(from: bytes)
    }
}
