import AppKit
import Darwin
import Dispatch

/// Reads what each app uses for as long as its stream is being read, off the main thread.
public struct AppUsageMonitor: Sendable {
    private let readProcesses: @Sendable () -> [ProcessReading]
    private let readRunningApps: @Sendable () -> [RunningApp]

    public init(
        readProcesses: @escaping @Sendable () -> [ProcessReading] = AppUsageMonitor.liveProcesses,
        readRunningApps: @escaping @Sendable () -> [RunningApp] = AppUsageMonitor.liveRunningApps
    ) {
        self.readProcesses = readProcesses
        self.readRunningApps = readRunningApps
    }

    public func snapshots(
        interval: Duration = .milliseconds(1500),
        initialWarmup: Duration = .milliseconds(250)
    ) -> AsyncStream<AppUsageSnapshot> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let producer = Task.detached(priority: .utility) {
                // CPU use is the difference between two readings.
                var previous = cpuTimes(readProcesses())
                var previousNanos = DispatchTime.now().uptimeNanoseconds
                try? await Task.sleep(for: initialWarmup)
                while !Task.isCancelled {
                    let processes = readProcesses()
                    let nanos = DispatchTime.now().uptimeNanoseconds
                    let elapsed = Double(nanos - previousNanos) / 1_000_000_000
                    continuation.yield(AppUsageGrouping.snapshot(processes: processes, runningApps: readRunningApps()) { process in
                        guard let before = previous[ProcessKey(process)] else { return 0 }
                        return MetricsMath.processCPUPercent(
                            previousNanoseconds: before,
                            currentNanoseconds: process.cpuNanoseconds,
                            elapsedSeconds: elapsed
                        )
                    })
                    previous = cpuTimes(processes)
                    previousNanos = nanos
                    try? await Task.sleep(for: interval)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    private struct ProcessKey: Hashable {
        let pid: Int32
        let startTime: UInt64

        init(_ process: ProcessReading) {
            pid = process.pid
            startTime = process.startTime
        }
    }

    private func cpuTimes(_ processes: [ProcessReading]) -> [ProcessKey: UInt64] {
        Dictionary(processes.map { (ProcessKey($0), $0.cpuNanoseconds) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: - Live system

    /// Processes that can be read without administrator rights. Others are left out.
    public static func liveProcesses() -> [ProcessReading] {
        NativeMetricReaders.readProcessTaskStats().compactMap { task in
            guard let usage = resourceUsage(pid: task.pid),
                  let path = NativeMetricReaders.readProcessIdentity(pid: task.pid).executablePath
            else { return nil }
            return ProcessReading(
                pid: task.pid,
                startTime: usage.ri_proc_start_abstime,
                executablePath: path,
                // What Activity Monitor shows as Memory. Resident size would count shared memory once per helper.
                memoryBytes: Int64(clamping: usage.ri_phys_footprint),
                cpuNanoseconds: task.cpuNanoseconds
            )
        }
    }

    public static func liveRunningApps() -> [RunningApp] {
        NSWorkspace.shared.runningApplications.compactMap { app in
            guard app.activationPolicy != .prohibited else { return nil }
            return RunningApp(
                pid: app.processIdentifier,
                bundleID: app.bundleIdentifier,
                name: app.localizedName,
                bundlePath: app.bundleURL?.path,
                isRegular: app.activationPolicy == .regular
            )
        }
    }

    static func startTime(pid: Int32) -> UInt64? {
        resourceUsage(pid: pid)?.ri_proc_start_abstime
    }

    private static func resourceUsage(pid: Int32) -> rusage_info_v4? {
        var usage = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &usage) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return result == 0 ? usage : nil
    }
}
