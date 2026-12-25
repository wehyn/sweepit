import Dispatch
import Foundation
import Synchronization

/// The clock and cumulative counters that rates are computed from, injectable for tests.
struct MetricCounterReaders: Sendable {
    var uptimeNanoseconds: @Sendable () -> UInt64 = { DispatchTime.now().uptimeNanoseconds }
    var cpuTicks: @Sendable () -> CPUTicks? = { NativeMetricReaders.readCPUTicks() }
    var networkBytes: @Sendable () -> (bytesIn: UInt64, bytesOut: UInt64) = { NativeMetricReaders.readNetworkBytes() }
    var diskIOBytes: @Sendable () -> (read: UInt64, write: UInt64) = { NativeMetricReaders.readDiskIOBytes() }
    var processTaskStats: @Sendable () -> [NativeMetricReaders.ProcessTaskRaw] = { NativeMetricReaders.readProcessTaskStats() }
}

/// Stateful native macOS system metrics sampler backed by Mach, Darwin, IOKit, and libproc APIs.
/// Safe for concurrent use across tasks under Swift 6 strict concurrency.
public final class SystemMetricsSampler: Sendable {
    private struct SamplerState {
        var lastTimestampNanos: UInt64?
        var lastCPUTicks: CPUTicks?
        var lastNetworkBytes: (bytesIn: UInt64, bytesOut: UInt64)?
        var lastDiskBytes: (read: UInt64, write: UInt64)?
        var lastProcessCPUNanos: [Int32: UInt64]?
    }

    let topProcessLimit: Int
    let readers: MetricCounterReaders
    private let state: Mutex<SamplerState>

    public convenience init(topProcessLimit: Int = 5) {
        self.init(topProcessLimit: topProcessLimit, readers: MetricCounterReaders())
    }

    init(topProcessLimit: Int = 5, readers: MetricCounterReaders) {
        self.topProcessLimit = max(1, topProcessLimit)
        self.readers = readers
        self.state = Mutex(SamplerState())
    }

    /// Returns a sampler with the same configuration and its own, still empty, baselines.
    func isolatedCopy() -> SystemMetricsSampler {
        SystemMetricsSampler(topProcessLimit: topProcessLimit, readers: readers)
    }

    /// Captures initial counter baselines so the next `sample()` call yields accurate deltas immediately.
    public func prime() {
        let nowNanos = readers.uptimeNanoseconds()
        let cpuTicks = readers.cpuTicks()
        let netBytes = readers.networkBytes()
        let diskBytes = readers.diskIOBytes()
        let procTasks = readers.processTaskStats()

        var procMap: [Int32: UInt64] = [:]
        procMap.reserveCapacity(procTasks.count)
        for task in procTasks {
            procMap[task.pid] = task.cpuNanoseconds
        }

        state.withLock { s in
            s.lastTimestampNanos = nowNanos
            s.lastCPUTicks = cpuTicks
            s.lastNetworkBytes = netBytes
            s.lastDiskBytes = diskBytes
            s.lastProcessCPUNanos = procMap
        }
    }

    /// Samples all live system metrics and updates internal delta baselines.
    public func sample() -> SystemMetricsSnapshot {
        let nowDate = Date()
        let nowNanos = readers.uptimeNanoseconds()

        let currentCPUTicks = readers.cpuTicks()
        let loadAverages = NativeMetricReaders.readLoadAverages()
        let memory = NativeMetricReaders.readMemory()
        let currentNet = readers.networkBytes()
        let currentDisk = readers.diskIOBytes()
        let battery = NativeMetricReaders.readBattery()
        let thermal = ThermalLevel(processInfoState: ProcessInfo.processInfo.thermalState)
        let currentProcs = readers.processTaskStats()

        var currentProcMap: [Int32: UInt64] = [:]
        currentProcMap.reserveCapacity(currentProcs.count)
        for task in currentProcs {
            currentProcMap[task.pid] = task.cpuNanoseconds
        }

        let previous = state.withLock { s -> SamplerState in
            let prev = s
            s.lastTimestampNanos = nowNanos
            s.lastCPUTicks = currentCPUTicks
            s.lastNetworkBytes = currentNet
            s.lastDiskBytes = currentDisk
            s.lastProcessCPUNanos = currentProcMap
            return prev
        }

        let elapsedSeconds: Double = if let prevNanos = previous.lastTimestampNanos, nowNanos > prevNanos {
            Double(nowNanos - prevNanos) / 1_000_000_000.0
        } else {
            0
        }

        // CPU
        let cpuPercentages: MetricsMath.CPUPercentages = if let current = currentCPUTicks {
            if let prev = previous.lastCPUTicks {
                MetricsMath.cpuPercentages(previous: prev, current: current)
            } else {
                MetricsMath.cpuPercentages(previous: .zero, current: current)
            }
        } else {
            MetricsMath.CPUPercentages(total: 0, user: 0, system: 0, idle: 100)
        }

        let cpu = CPUMetrics(
            totalPercent: cpuPercentages.total,
            userPercent: cpuPercentages.user,
            systemPercent: cpuPercentages.system,
            idlePercent: cpuPercentages.idle,
            activeCoreCount: ProcessInfo.processInfo.activeProcessorCount,
            logicalCoreCount: ProcessInfo.processInfo.processorCount,
            loadAverage1m: loadAverages.0,
            loadAverage5m: loadAverages.1,
            loadAverage15m: loadAverages.2
        )

        // Network
        let downloadRate: Double
        let uploadRate: Double
        if let prevNet = previous.lastNetworkBytes, elapsedSeconds > 0 {
            downloadRate = MetricsMath.ratePerSecond(
                previous: prevNet.bytesIn,
                current: currentNet.bytesIn,
                elapsedSeconds: elapsedSeconds
            )
            uploadRate = MetricsMath.ratePerSecond(
                previous: prevNet.bytesOut,
                current: currentNet.bytesOut,
                elapsedSeconds: elapsedSeconds
            )
        } else {
            downloadRate = 0
            uploadRate = 0
        }

        let network = NetworkMetrics(
            downloadBytesPerSec: downloadRate,
            uploadBytesPerSec: uploadRate,
            totalBytesIn: currentNet.bytesIn,
            totalBytesOut: currentNet.bytesOut
        )

        // Disk I/O
        let readRate: Double
        let writeRate: Double
        if let prevDisk = previous.lastDiskBytes, elapsedSeconds > 0 {
            readRate = MetricsMath.ratePerSecond(
                previous: prevDisk.read,
                current: currentDisk.read,
                elapsedSeconds: elapsedSeconds
            )
            writeRate = MetricsMath.ratePerSecond(
                previous: prevDisk.write,
                current: currentDisk.write,
                elapsedSeconds: elapsedSeconds
            )
        } else {
            readRate = 0
            writeRate = 0
        }

        let diskIO = DiskIOMetrics(
            readBytesPerSec: readRate,
            writeBytesPerSec: writeRate,
            totalBytesRead: currentDisk.read,
            totalBytesWritten: currentDisk.write
        )

        // Top Processes — compute deltas for all processes, then resolve path/name only for top candidates.
        let topProcesses = buildTopProcesses(
            current: currentProcs,
            previousMap: previous.lastProcessCPUNanos,
            elapsedSeconds: elapsedSeconds
        )

        return SystemMetricsSnapshot(
            timestamp: nowDate,
            cpu: cpu,
            memory: memory,
            network: network,
            diskIO: diskIO,
            battery: battery,
            thermal: thermal,
            topProcesses: topProcesses
        )
    }

    private func buildTopProcesses(
        current: [NativeMetricReaders.ProcessTaskRaw],
        previousMap: [Int32: UInt64]?,
        elapsedSeconds: Double
    ) -> [ProcessSample] {
        guard !current.isEmpty else { return [] }

        struct Candidate {
            let pid: Int32
            let cpuPercent: Double
            let memoryBytes: Int64
        }

        var candidates: [Candidate] = []
        candidates.reserveCapacity(current.count)

        for entry in current {
            let cpuPercent: Double
            if let prevMap = previousMap, let prevNanos = prevMap[entry.pid], elapsedSeconds > 0 {
                cpuPercent = MetricsMath.processCPUPercent(
                    previousNanoseconds: prevNanos,
                    currentNanoseconds: entry.cpuNanoseconds,
                    elapsedSeconds: elapsedSeconds
                )
            } else {
                cpuPercent = 0
            }

            candidates.append(
                Candidate(
                    pid: entry.pid,
                    cpuPercent: cpuPercent,
                    memoryBytes: entry.memoryBytes
                )
            )
        }

        candidates.sort { lhs, rhs in
            if lhs.cpuPercent != rhs.cpuPercent {
                return lhs.cpuPercent > rhs.cpuPercent
            }
            if lhs.memoryBytes != rhs.memoryBytes {
                return lhs.memoryBytes > rhs.memoryBytes
            }
            return lhs.pid < rhs.pid
        }

        let selected = candidates.prefix(topProcessLimit)
        let rawReadings: [RawProcessReading] = selected.map { candidate in
            let identity = NativeMetricReaders.readProcessIdentity(pid: candidate.pid)
            return RawProcessReading(
                pid: candidate.pid,
                name: identity.name,
                executablePath: identity.executablePath,
                cpuPercent: candidate.cpuPercent,
                memoryBytes: candidate.memoryBytes
            )
        }

        return MetricsMath.normalizeProcessSamples(rawReadings, limit: topProcessLimit)
    }
}

/// Actor-backed stream controller that produces periodic metrics with clean cancellation.
/// Every stream keeps its own baselines, so a cancelled producer that is still finishing a sample
/// cannot overwrite the baselines of the stream that replaced it.
public actor MetricsMonitor {
    private let sampler: SystemMetricsSampler

    public init(sampler: SystemMetricsSampler = SystemMetricsSampler()) {
        self.sampler = sampler
    }

    /// Streams live system snapshots at the requested interval.
    /// Primes baselines and performs a brief warmup wait so the very first emitted snapshot contains live deltas.
    public nonisolated func snapshots(
        interval: Duration = .milliseconds(1500),
        initialWarmup: Duration = .milliseconds(250)
    ) -> AsyncStream<SystemMetricsSnapshot> {
        let sampler = self.sampler.isolatedCopy()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let producer = Task.detached(priority: .utility) {
                sampler.prime()
                if initialWarmup > .zero {
                    do {
                        try await Task.sleep(for: initialWarmup)
                    } catch {
                        continuation.finish()
                        return
                    }
                }

                while !Task.isCancelled {
                    let snapshot = sampler.sample()
                    continuation.yield(snapshot)

                    do {
                        try await Task.sleep(for: interval)
                    } catch {
                        break
                    }
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                producer.cancel()
            }
        }
    }

    /// Streams only the total CPU percentage (0...100), reading nothing but CPU ticks.
    /// Meant for the menu bar while the panel is closed: the interval has a tolerance so macOS can coalesce wakeups.
    public nonisolated func cpuPercents(
        interval: Duration = .milliseconds(3000),
        initialWarmup: Duration = .milliseconds(250)
    ) -> AsyncStream<Double> {
        let readTicks = self.sampler.readers.cpuTicks
        let tolerance = min(.milliseconds(500), interval / 4)
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let producer = Task.detached(priority: .utility) {
                var baseline = readTicks()
                do {
                    if initialWarmup > .zero {
                        try await Task.sleep(for: initialWarmup)
                    }
                    while !Task.isCancelled {
                        // A failed read or one with no elapsed ticks says nothing about load, so keep the baseline.
                        if let current = readTicks(), current != baseline {
                            if let previous = baseline {
                                continuation.yield(MetricsMath.cpuPercentages(previous: previous, current: current).total)
                            }
                            baseline = current
                        }
                        try await Task.sleep(for: interval, tolerance: tolerance)
                    }
                } catch {
                    // Cancelled while sleeping.
                }
                continuation.finish()
            }

            continuation.onTermination = { _ in
                producer.cancel()
            }
        }
    }

    /// Captures a single live delta snapshot using an isolated sampler so it never
    /// disturbs an active streaming session's delta baselines.
    public func sampleOnce(warmup: Duration = .milliseconds(200)) async -> SystemMetricsSnapshot {
        let isolatedSampler = self.sampler.isolatedCopy()
        return await Task.detached(priority: .utility) {
            isolatedSampler.prime()
            if warmup > .zero {
                try? await Task.sleep(for: warmup)
            }
            return isolatedSampler.sample()
        }.value
    }
}
