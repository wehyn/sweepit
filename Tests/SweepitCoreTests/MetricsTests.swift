import Darwin
import Foundation
import Synchronization
import Testing
@testable import SweepitCore

@Suite("MetricsMath — CPU")
struct CPUMetricsMathTests {
    @Test("Computes accurate user, system, idle, and total percentages from tick deltas")
    func computesNormalTickDeltas() {
        let prev = CPUTicks(user: 1_000, system: 500, idle: 8_000, nice: 100)
        // Deltas: user=250, nice=50 (effectiveUser=300), system=100, idle=600 -> total=1000
        let curr = CPUTicks(user: 1_250, system: 600, idle: 8_600, nice: 150)

        let result = MetricsMath.cpuPercentages(previous: prev, current: curr)
        #expect(abs(result.user - 30.0) < 0.001)
        #expect(abs(result.system - 10.0) < 0.001)
        #expect(abs(result.idle - 60.0) < 0.001)
        #expect(abs(result.total - 40.0) < 0.001)
    }

    @Test("Returns 0% active and 100% idle on zero tick delta")
    func handlesZeroDelta() {
        let ticks = CPUTicks(user: 5_000, system: 2_000, idle: 90_000, nice: 50)
        let result = MetricsMath.cpuPercentages(previous: ticks, current: ticks)

        #expect(result.total == 0)
        #expect(result.user == 0)
        #expect(result.system == 0)
        #expect(result.idle == 100)
    }

    @Test("Handles counter regression and wrap safely without underflow")
    func handlesCounterRegression() {
        let prev = CPUTicks(user: 10_000, system: 5_000, idle: 50_000, nice: 200)
        let fullyRegressed = CPUTicks(user: 100, system: 50, idle: 200, nice: 0)
        let regressedResult = MetricsMath.cpuPercentages(previous: prev, current: fullyRegressed)

        #expect(regressedResult.total == 0)
        #expect(regressedResult.user == 0)
        #expect(regressedResult.system == 0)
        #expect(regressedResult.idle == 100)

        // Partial wrap: idle regresses (clamped to 0), user & system advance cleanly.
        let partialWrap = CPUTicks(user: 10_300, system: 5_100, idle: 100, nice: 200)
        let partialResult = MetricsMath.cpuPercentages(previous: prev, current: partialWrap)

        #expect(abs(partialResult.user - 75.0) < 0.001)
        #expect(abs(partialResult.system - 25.0) < 0.001)
        #expect(abs(partialResult.total - 100.0) < 0.001)
        #expect(partialResult.idle == 0)
    }

    @Test("Clamps out-of-range and non-finite CPUMetrics values to 0...100")
    func clampsCPUMetricsInitializer() {
        let clamped = CPUMetrics(
            totalPercent: 145.0,
            userPercent: -12.0,
            systemPercent: .nan,
            idlePercent: .infinity,
            activeCoreCount: 0,
            logicalCoreCount: -4,
            loadAverage1m: -1.5,
            loadAverage5m: .nan,
            loadAverage15m: 2.25
        )

        #expect(clamped.totalPercent == 100)
        #expect(clamped.userPercent == 0)
        #expect(clamped.systemPercent == 0)
        #expect(clamped.idlePercent == 0)
        #expect(clamped.activeCoreCount == 1)
        #expect(clamped.logicalCoreCount == 1)
        #expect(clamped.loadAverage1m == 0)
        #expect(clamped.loadAverage5m == 0)
        #expect(clamped.loadAverage15m == 2.25)
    }
}

@Suite("MemoryMetrics & Pressure")
struct MemoryMetricsTests {
    @Test("Classifies Darwin VM pressure levels accurately")
    func classifiesDarwinPressureLevels() {
        #expect(
            MetricsMath.classifyMemoryPressure(
                darwinPressureLevel: 1,
                usedBytes: 15_000_000_000,
                totalBytes: 16_000_000_000
            ) == .nominal
        )
        #expect(
            MetricsMath.classifyMemoryPressure(
                darwinPressureLevel: 2,
                usedBytes: 8_000_000_000,
                totalBytes: 16_000_000_000
            ) == .warning
        )
        #expect(
            MetricsMath.classifyMemoryPressure(
                darwinPressureLevel: 4,
                usedBytes: 8_000_000_000,
                totalBytes: 16_000_000_000
            ) == .critical
        )
    }

    @Test("Falls back to utilization ratio when Darwin pressure level is unavailable")
    func classifiesFallbackPressureByRatio() {
        let total: Int64 = 16 * 1_073_741_824
        #expect(
            MetricsMath.classifyMemoryPressure(
                darwinPressureLevel: nil,
                usedBytes: Int64(Double(total) * 0.50),
                totalBytes: total
            ) == .nominal
        )
        #expect(
            MetricsMath.classifyMemoryPressure(
                darwinPressureLevel: 0,
                usedBytes: Int64(Double(total) * 0.80),
                totalBytes: total
            ) == .warning
        )
        #expect(
            MetricsMath.classifyMemoryPressure(
                darwinPressureLevel: nil,
                usedBytes: Int64(Double(total) * 0.94),
                totalBytes: total
            ) == .critical
        )
    }

    @Test("Computes memory segment fractions and free bytes cleanly")
    func computesMemoryFractions() {
        let gib: Int64 = 1_073_741_824
        let mem = MemoryMetrics(
            totalBytes: 16 * gib,
            usedBytes: 12 * gib,
            appBytes: 6 * gib,
            wiredBytes: 4 * gib,
            compressedBytes: 2 * gib,
            cachedBytes: 3 * gib,
            swapUsedBytes: 512 * 1_048_576,
            pressure: .warning
        )

        #expect(mem.freeBytes == 4 * gib)
        #expect(abs(mem.usedFraction - 0.75) < 0.001)
        #expect(abs(mem.appFraction - 0.375) < 0.001)
        #expect(abs(mem.wiredFraction - 0.25) < 0.001)
        #expect(abs(mem.compressedFraction - 0.125) < 0.001)
        #expect(abs(mem.freeFraction - 0.25) < 0.001)
        #expect(mem.pressure.displayTitle == "Warning")
    }
}

@Suite("Throughput Rates & Formatting")
struct ThroughputRateTests {
    @Test("Computes bytes/sec deltas and safely handles counter resets and zero elapsed time")
    func computesRatesSafely() {
        let normal = MetricsMath.ratePerSecond(previous: 1_000_000, current: 5_500_000, elapsedSeconds: 1.5)
        #expect(abs(normal - 3_000_000.0) < 0.001)

        // Counter reset / 32-bit wrap must not underflow or spike.
        let wrapped = MetricsMath.ratePerSecond(previous: 4_000_000_000, current: 200_000, elapsedSeconds: 1.5)
        #expect(wrapped == 0)

        // Zero or negative elapsed time must return 0.
        #expect(MetricsMath.ratePerSecond(previous: 100, current: 500, elapsedSeconds: 0) == 0)
        #expect(MetricsMath.ratePerSecond(previous: 100, current: 500, elapsedSeconds: -2.0) == 0)
        #expect(MetricsMath.ratePerSecond(previous: 100, current: 500, elapsedSeconds: .nan) == 0)
    }

    @Test("Formats throughput rates across B/s, KB/s, MB/s, and GB/s")
    func formatsRateStrings() {
        #expect(ByteFormatting.rate(bytesPerSecond: 0) == "0 B/s")
        #expect(ByteFormatting.rate(bytesPerSecond: -50) == "0 B/s")
        #expect(ByteFormatting.rate(bytesPerSecond: .nan) == "0 B/s")
        #expect(ByteFormatting.rate(bytesPerSecond: 512) == "512 B/s")
        #expect(ByteFormatting.rate(bytesPerSecond: 14_500) == "14.5 KB/s")
        #expect(ByteFormatting.rate(bytesPerSecond: 4_200_000) == "4.2 MB/s")
        #expect(ByteFormatting.rate(bytesPerSecond: 245_000_000) == "245 MB/s")
        #expect(ByteFormatting.rate(bytesPerSecond: 1_800_000_000) == "1.8 GB/s")
    }

    @Test("Identifies physical network interfaces and excludes VPN/virtual duplicates")
    func filtersPhysicalNetworkInterfaces() {
        #expect(MetricsMath.isPhysicalNetworkInterface("en0"))
        #expect(MetricsMath.isPhysicalNetworkInterface("en7"))
        #expect(MetricsMath.isPhysicalNetworkInterface("pdp_ip0"))
        #expect(!MetricsMath.isPhysicalNetworkInterface("lo0"))
        #expect(!MetricsMath.isPhysicalNetworkInterface("utun3"))
        #expect(!MetricsMath.isPhysicalNetworkInterface("awdl0"))
        #expect(!MetricsMath.isPhysicalNetworkInterface("llw0"))
        #expect(!MetricsMath.isPhysicalNetworkInterface("bridge100"))
    }

    @Test("Formats binary memory footprints and whole-GB capacities")
    func formatsMemoryStrings() {
        let gib: Int64 = 1_073_741_824
        let mib: Int64 = 1_048_576
        #expect(ByteFormatting.memoryCapacity(from: 16 * gib) == "16 GB")
        #expect(ByteFormatting.memoryCapacity(from: 32 * gib) == "32 GB")
        #expect(ByteFormatting.memory(from: 512 * mib) == "512 MB")
        #expect(ByteFormatting.memory(from: Int64(Double(gib) * 11.4)) == "11.4 GB")
    }
}

@Suite("Process CPU & Rolling History")
struct ProcessAndHistoryTests {
    @Test("Computes multi-core process CPU percentages exceeding 100% accurately")
    func computesMultiCoreProcessCPU() {
        // 7 seconds of CPU time across 2 seconds of wall time = 350% CPU.
        let prevNs: UInt64 = 10_000_000_000
        let currNs: UInt64 = 17_000_000_000
        let cpu = MetricsMath.processCPUPercent(
            previousNanoseconds: prevNs,
            currentNanoseconds: currNs,
            elapsedSeconds: 2.0
        )
        #expect(abs(cpu - 350.0) < 0.001)

        // Counter regression and non-positive elapsed time safely return 0.
        #expect(MetricsMath.processCPUPercent(previousNanoseconds: 500, currentNanoseconds: 100, elapsedSeconds: 1.0) == 0)
        #expect(MetricsMath.processCPUPercent(previousNanoseconds: 100, currentNanoseconds: 500, elapsedSeconds: 0) == 0)
    }

    @Test("Normalizes multi-core 350% process bars safely within 0...1 without overflow")
    func normalizesMultiCoreBars() {
        let readings = [
            RawProcessReading(pid: 101, name: "swift-frontend", executablePath: "/usr/bin/swift", cpuPercent: 350.0, memoryBytes: 900_000_000),
            RawProcessReading(pid: 102, name: "clang", executablePath: "/usr/bin/clang", cpuPercent: 175.0, memoryBytes: 500_000_000),
            RawProcessReading(pid: 103, name: "WindowServer", executablePath: nil, cpuPercent: 35.0, memoryBytes: 300_000_000),
            RawProcessReading(pid: 104, name: "Finder", executablePath: nil, cpuPercent: 1.5, memoryBytes: 120_000_000)
        ]

        let normalized = MetricsMath.normalizeProcessSamples(readings, limit: 3)
        #expect(normalized.count == 3)
        #expect(normalized[0].pid == 101)
        #expect(normalized[0].cpuPercent == 350.0)
        #expect(abs(normalized[0].normalizedBarFraction - 1.0) < 0.001)
        #expect(abs(normalized[1].normalizedBarFraction - 0.5) < 0.001)
        #expect(abs(normalized[2].normalizedBarFraction - 0.1) < 0.001)

        for sample in normalized {
            #expect(sample.normalizedBarFraction >= 0.0 && sample.normalizedBarFraction <= 1.0)
        }
    }

    @Test("Scales sub-100% processes relative to 100% ceiling rather than inflating them to full width")
    func scalesSub100ProcessesRelativeTo100() {
        let readings = [
            RawProcessReading(pid: 1, name: "Safari", executablePath: nil, cpuPercent: 40.0, memoryBytes: 400_000_000),
            RawProcessReading(pid: 2, name: "Mail", executablePath: nil, cpuPercent: 10.0, memoryBytes: 200_000_000)
        ]

        let normalized = MetricsMath.normalizeProcessSamples(readings, limit: 5)
        #expect(abs(normalized[0].normalizedBarFraction - 0.4) < 0.001)
        #expect(abs(normalized[1].normalizedBarFraction - 0.1) < 0.001)
    }

    @Test("Caps rolling history arrays at maxCount while preserving newest samples")
    func capsRollingHistory() {
        var history: [Double] = []
        for i in 1...80 {
            history = MetricsMath.appendRolling(Double(i), to: history, maxCount: 60)
        }
        #expect(history.count == 60)
        #expect(history.first == 21.0)
        #expect(history.last == 80.0)

        #expect(MetricsMath.appendRolling(1.0, to: [1, 2], maxCount: 0).isEmpty)
    }

    @Test("Maps thermal states and clamps battery values safely")
    func mapsThermalAndBattery() {
        #expect(ThermalLevel(processInfoState: .nominal) == .nominal)
        #expect(ThermalLevel(processInfoState: .fair) == .fair)
        #expect(ThermalLevel(processInfoState: .serious) == .serious)
        #expect(ThermalLevel(processInfoState: .critical) == .critical)

        let bat = BatteryMetrics(
            chargePercent: 120,
            isCharging: true,
            isPluggedIn: true,
            timeRemainingMinutes: -5,
            powerWatts: .nan
        )
        #expect(bat.chargePercent == 100)
        #expect(bat.timeRemainingMinutes == nil)
        #expect(bat.powerWatts == nil)
    }
}

@Suite("SystemMetricsSampler & MetricsMonitor (Live Host Smoke)")
struct SystemMetricsSamplerSmokeTests {
    @Test("Produces sane non-negative telemetry across repeated live samples")
    func samplesLiveHostRepeatedly() async throws {
        let sampler = SystemMetricsSampler(topProcessLimit: 5)
        sampler.prime()

        try await Task.sleep(for: .milliseconds(120))
        let first = sampler.sample()

        try await Task.sleep(for: .milliseconds(120))
        let second = sampler.sample()

        for snapshot in [first, second] {
            #expect(snapshot.cpu.totalPercent >= 0 && snapshot.cpu.totalPercent <= 100)
            #expect(snapshot.cpu.userPercent >= 0 && snapshot.cpu.userPercent <= 100)
            #expect(snapshot.cpu.systemPercent >= 0 && snapshot.cpu.systemPercent <= 100)
            #expect(snapshot.cpu.idlePercent >= 0 && snapshot.cpu.idlePercent <= 100)
            #expect(snapshot.cpu.activeCoreCount >= 1)
            #expect(snapshot.cpu.logicalCoreCount >= snapshot.cpu.activeCoreCount)
            #expect(snapshot.cpu.loadAverage1m >= 0)
            #expect(snapshot.cpu.loadAverage5m >= 0)
            #expect(snapshot.cpu.loadAverage15m >= 0)

            #expect(snapshot.memory.totalBytes > 0)
            #expect(snapshot.memory.usedBytes >= 0 && snapshot.memory.usedBytes <= snapshot.memory.totalBytes)
            #expect(snapshot.memory.appBytes >= 0)
            #expect(snapshot.memory.wiredBytes >= 0)
            #expect(snapshot.memory.compressedBytes >= 0)
            #expect(snapshot.memory.swapUsedBytes >= 0)

            #expect(snapshot.network.downloadBytesPerSec >= 0 && snapshot.network.downloadBytesPerSec.isFinite)
            #expect(snapshot.network.uploadBytesPerSec >= 0 && snapshot.network.uploadBytesPerSec.isFinite)
            #expect(snapshot.diskIO.readBytesPerSec >= 0 && snapshot.diskIO.readBytesPerSec.isFinite)
            #expect(snapshot.diskIO.writeBytesPerSec >= 0 && snapshot.diskIO.writeBytesPerSec.isFinite)

            if let battery = snapshot.battery {
                #expect(battery.chargePercent >= 0 && battery.chargePercent <= 100)
            }

            #expect(snapshot.topProcesses.count <= 5)
            for proc in snapshot.topProcesses {
                #expect(proc.pid > 0)
                #expect(!proc.name.isEmpty)
                #expect(proc.cpuPercent >= 0)
                #expect(proc.memoryBytes >= 0)
                #expect(proc.normalizedBarFraction >= 0 && proc.normalizedBarFraction <= 1)
            }
        }
    }

    @Test("Streams snapshots from MetricsMonitor and terminates cleanly on cancellation")
    func streamsAndCancelsCleanly() async {
        let monitor = MetricsMonitor()
        let stream = monitor.snapshots(
            interval: .milliseconds(80),
            initialWarmup: .milliseconds(60)
        )

        var received: [SystemMetricsSnapshot] = []
        for await snapshot in stream {
            received.append(snapshot)
            if received.count >= 2 {
                break
            }
        }

        #expect(received.count == 2)
        #expect(received[1].timestamp >= received[0].timestamp)
    }
}

@Suite("Process enumeration")
struct ProcessEnumerationTests {
    /// PIDs that `proc_listallpids` lists and `proc_pidinfo` can read right now.
    private func readablePIDs() -> Set<pid_t> {
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 1_024)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride)))
        let infoSize = Int32(MemoryLayout<proc_taskinfo>.size)
        return Set(pids.prefix(max(0, count)).filter { pid in
            var info = proc_taskinfo()
            return pid > 0 && proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, infoSize) == infoSize
        })
    }

    @Test("Reads every accessible process, not a fraction of the PID list")
    func readsEveryAccessibleProcess() {
        // Processes come and go, so only those readable both before and after must be reported.
        let before = readablePIDs()
        let reported = Set(NativeMetricReaders.readProcessTaskStats().map(\.pid))
        let stable = before.intersection(readablePIDs())

        #expect(stable.contains(getpid()))
        #expect(stable.subtracting(reported).isEmpty)
    }
}

/// A made-up host whose counters only move when told to, at rates proportional to its load.
private final class SyntheticHost: Sendable {
    private struct State {
        var nanoseconds: UInt64 = 1_000_000_000
        var ticks = CPUTicks(user: 50_000, system: 0, idle: 50_000, nice: 0)
        var bytes: UInt64 = 5_000_000
        var processNanoseconds: UInt64 = 1_000_000_000
        var cpuReads = 0
        var otherReads = 0
    }

    private let state = Mutex(State())
    /// Runs after each CPU read has captured its value, with the number of CPU reads so far.
    private let afterCPURead: @Sendable (SyntheticHost, Int) -> Void

    init(afterCPURead: @escaping @Sendable (SyntheticHost, Int) -> Void) {
        self.afterCPURead = afterCPURead
    }

    var cpuReads: Int { state.withLock { $0.cpuReads } }
    var otherReads: Int { state.withLock { $0.otherReads } }

    /// At 100% load, a second moves 1 MB on every byte counter and one core-second of process time.
    func advance(seconds: UInt64, loadPercent: UInt64) {
        state.withLock { s in
            s.nanoseconds += seconds * 1_000_000_000
            s.ticks = CPUTicks(
                user: s.ticks.user + seconds * loadPercent,
                system: 0,
                idle: s.ticks.idle + seconds * (100 - loadPercent),
                nice: 0
            )
            s.bytes += seconds * loadPercent * 10_000
            s.processNanoseconds += seconds * loadPercent * 10_000_000
        }
    }

    func monitor() -> MetricsMonitor {
        let readers = MetricCounterReaders(
            uptimeNanoseconds: { self.state.withLock { $0.nanoseconds } },
            cpuTicks: {
                let (ticks, reads) = self.state.withLock { s in
                    s.cpuReads += 1
                    return (s.ticks, s.cpuReads)
                }
                self.afterCPURead(self, reads)
                return ticks
            },
            networkBytes: { let bytes = self.readBytes(); return (bytes, bytes) },
            diskIOBytes: { let bytes = self.readBytes(); return (bytes, bytes) },
            processTaskStats: {
                self.state.withLock { s in
                    s.otherReads += 1
                    return [.init(pid: getpid(), cpuNanoseconds: s.processNanoseconds, memoryBytes: 1_000)]
                }
            }
        )
        return MetricsMonitor(sampler: SystemMetricsSampler(readers: readers))
    }

    private func readBytes() -> UInt64 {
        state.withLock { s in
            s.otherReads += 1
            return s.bytes
        }
    }
}

@Suite("MetricsMonitor stream switching", .timeLimit(.minutes(1)))
struct MetricsMonitorSwitchingTests {
    /// Returns the first value and cancels the stream by dropping it.
    private func first<T: Sendable>(of stream: AsyncStream<T>) async -> T? {
        for await value in stream { return value }
        return nil
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        while !condition() { try await Task.sleep(for: .milliseconds(5)) }
    }

    @Test("Background, full, and background again each report only their own period")
    func switchingStreamsUsesFreshBaselines() async throws {
        let load = Mutex<UInt64>(0)
        // One second passes between consecutive samples, at whatever load is current.
        let host = SyntheticHost { host, _ in
            host.advance(seconds: 1, loadPercent: load.withLock { $0 })
        }
        let monitor = host.monitor()

        for (background, full) in [(20, 80), (10, 60)] as [(UInt64, UInt64)] {
            load.withLock { $0 = background }
            let otherReads = host.otherReads
            let percent = try #require(await first(of: monitor.cpuPercents(interval: .seconds(60), initialWarmup: .zero)))
            #expect(abs(percent - Double(background)) < 0.001)
            #expect(host.otherReads == otherReads)

            // Activity between streams must not leak into the next one.
            host.advance(seconds: 30, loadPercent: 100)
            load.withLock { $0 = full }
            let snapshot = try #require(await first(of: monitor.snapshots(interval: .seconds(60), initialWarmup: .zero)))
            let expectedRate = Double(full) * 10_000
            #expect(abs(snapshot.cpu.totalPercent - Double(full)) < 0.001)
            #expect(abs(snapshot.network.downloadBytesPerSec - expectedRate) < 0.001)
            #expect(abs(snapshot.network.uploadBytesPerSec - expectedRate) < 0.001)
            #expect(abs(snapshot.diskIO.readBytesPerSec - expectedRate) < 0.001)
            #expect(abs(snapshot.diskIO.writeBytesPerSec - expectedRate) < 0.001)
            #expect(abs((snapshot.topProcesses.first?.cpuPercent ?? -1) - Double(full)) < 0.001)
            host.advance(seconds: 30, loadPercent: 100)
        }
    }

    @Test("A cancelled producer still finishing a sample cannot disturb the next stream")
    func lateSampleFromCancelledStreamIsIsolated() async throws {
        let releaseOldSample = DispatchSemaphore(value: 0)
        let host = SyntheticHost { host, read in
            switch read {
            case 2: _ = releaseOldSample.wait(timeout: .now() + 10) // The old stream's first sample.
            case 3: host.advance(seconds: 1, loadPercent: 10) // The new stream has read its baseline.
            default: break
            }
        }
        let monitor = host.monitor()

        let old = Task { await first(of: monitor.snapshots(interval: .seconds(60), initialWarmup: .zero)) }
        try await waitUntil { host.cpuReads == 2 }
        old.cancel()
        host.advance(seconds: 10, loadPercent: 90)

        let new = Task { await first(of: monitor.snapshots(interval: .seconds(60), initialWarmup: .milliseconds(400))) }
        try await waitUntil { host.cpuReads == 3 }
        try await Task.sleep(for: .milliseconds(50))
        releaseOldSample.signal()

        let snapshot = try #require(await new.value)
        #expect(abs(snapshot.cpu.totalPercent - 10) < 0.001)
    }

    @Test("The CPU stream skips failed reads and stops reading once cancelled")
    func cpuStreamSkipsFailuresAndStops() async throws {
        let reads = Mutex(0)
        let readers = MetricCounterReaders(cpuTicks: {
            let read = reads.withLock { $0 += 1; return $0 }
            // The baseline read and the third read fail; load is a steady 25% after a busy time since boot.
            guard read != 1, read != 3 else { return nil }
            return CPUTicks(user: 100_000 + UInt64(read) * 25, system: 0, idle: UInt64(read) * 75, nice: 0)
        })
        let monitor = MetricsMonitor(sampler: SystemMetricsSampler(readers: readers))

        var received: [Double] = []
        for await percent in monitor.cpuPercents(interval: .milliseconds(20), initialWarmup: .zero) {
            received.append(percent)
            if received.count == 3 { break }
        }
        #expect(received == [25, 25, 25])

        try await Task.sleep(for: .milliseconds(150))
        let readsAfterCancel = reads.withLock { $0 }
        try await Task.sleep(for: .milliseconds(150))
        #expect(reads.withLock { $0 } == readsAfterCancel)
    }

    @Test("Streams sane CPU percentages from the live host")
    func streamsLiveCPU() async throws {
        let percent = try #require(await first(of: MetricsMonitor().cpuPercents(initialWarmup: .milliseconds(100))))
        #expect(percent >= 0 && percent <= 100)
    }

    @Test("A reading stops counting as live after a few missed updates")
    func recentReading() {
        let snapshot = SystemMetricsSampler().sample()
        #expect(snapshot.isRecent(now: snapshot.timestamp.addingTimeInterval(2)))
        #expect(!snapshot.isRecent(now: snapshot.timestamp.addingTimeInterval(60)))
    }
}
