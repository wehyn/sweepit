import Darwin
import Foundation
import IOKit
import IOKit.ps

/// Low-level macOS Mach, Darwin, IOKit, and libproc readers for live system telemetry.
enum NativeMetricReaders {
    private struct Timebase: Sendable {
        let numer: UInt64
        let denom: UInt64

        static let current: Timebase = {
            var info = mach_timebase_info_data_t()
            if mach_timebase_info(&info) == KERN_SUCCESS, info.denom > 0 {
                return Timebase(numer: UInt64(info.numer), denom: UInt64(info.denom))
            }
            return Timebase(numer: 1, denom: 1)
        }()

        func nanoseconds(fromMachTicks ticks: UInt64) -> UInt64 {
            if numer == denom {
                return ticks
            }
            let quotient = ticks / denom
            let remainder = ticks % denom
            return quotient &* numer &+ (remainder &* numer) / denom
        }
    }

    struct ProcessTaskRaw: Sendable {
        let pid: Int32
        let cpuNanoseconds: UInt64
    }

    /// Reads cumulative CPU tick counts summed across all processor cores via `host_processor_info`.
    static func readCPUTicks() -> CPUTicks? {
        let hostPort = mach_host_self()
        let selfTask = currentTaskPort()
        defer { mach_port_deallocate(selfTask, hostPort) }

        var processorCount: natural_t = 0
        var cpuInfo: processor_info_array_t?
        var cpuInfoCount: mach_msg_type_number_t = 0

        let kr = host_processor_info(
            hostPort,
            PROCESSOR_CPU_LOAD_INFO,
            &processorCount,
            &cpuInfo,
            &cpuInfoCount
        )

        guard kr == KERN_SUCCESS, let info = cpuInfo else {
            return nil
        }

        defer {
            let byteCount = vm_size_t(cpuInfoCount) * vm_size_t(MemoryLayout<integer_t>.stride)
            vm_deallocate(selfTask, vm_address_t(bitPattern: info), byteCount)
        }

        var user: UInt64 = 0
        var system: UInt64 = 0
        var idle: UInt64 = 0
        var nice: UInt64 = 0

        let stride = Int(CPU_STATE_MAX)
        for core in 0..<Int(processorCount) {
            let base = core * stride
            user &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]))
            system &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]))
            idle &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]))
            nice &+= UInt64(UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]))
        }

        return CPUTicks(user: user, system: system, idle: idle, nice: nice)
    }

    /// Reads 1m, 5m, and 15m Unix load averages via `getloadavg`.
    static func readLoadAverages() -> (Double, Double, Double) {
        var averages = [Double](repeating: 0, count: 3)
        let count = getloadavg(&averages, 3)
        if count == 3 {
            return (averages[0], averages[1], averages[2])
        }
        return (0, 0, 0)
    }

    /// Reads physical memory breakdown, swap usage, and VM pressure level via Mach & `sysctl`.
    static func readMemory() -> MemoryMetrics {
        let totalBytes = Int64(ProcessInfo.processInfo.physicalMemory)
        let pageSize = Int64(max(1, sysconf(_SC_PAGESIZE)))

        let hostPort = mach_host_self()
        let selfTask = currentTaskPort()
        defer { mach_port_deallocate(selfTask, hostPort) }

        var vmStats = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride
        )

        let kr = withUnsafeMutablePointer(to: &vmStats) { statsPtr in
            statsPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                host_statistics64(hostPort, HOST_VM_INFO64, intPtr, &count)
            }
        }

        let appBytes: Int64
        let wiredBytes: Int64
        let compressedBytes: Int64
        let cachedBytes: Int64
        let usedBytes: Int64

        if kr == KERN_SUCCESS {
            let internalPages = Int64(vmStats.internal_page_count)
            let purgeablePages = Int64(vmStats.purgeable_count)
            appBytes = max(0, (internalPages - purgeablePages) * pageSize)
            wiredBytes = Int64(vmStats.wire_count) * pageSize
            compressedBytes = Int64(vmStats.compressor_page_count) * pageSize
            cachedBytes = (Int64(vmStats.external_page_count) + Int64(vmStats.purgeable_count)) * pageSize
            usedBytes = min(totalBytes, appBytes + wiredBytes + compressedBytes)
        } else {
            appBytes = 0
            wiredBytes = 0
            compressedBytes = 0
            cachedBytes = 0
            usedBytes = 0
        }

        var swapUsage = xsw_usage()
        var swapSize = MemoryLayout<xsw_usage>.size
        let swapUsedBytes: Int64 = sysctlbyname("vm.swapusage", &swapUsage, &swapSize, nil, 0) == 0
            ? Int64(swapUsage.xsu_used)
            : 0

        var darwinPressure: Int32 = 0
        var pressureSize = MemoryLayout<Int32>.size
        let pressureValue: Int32? = sysctlbyname(
            "kern.memorystatus_vm_pressure_level",
            &darwinPressure,
            &pressureSize,
            nil,
            0
        ) == 0 ? darwinPressure : nil

        let pressure = MetricsMath.classifyMemoryPressure(
            darwinPressureLevel: pressureValue,
            usedBytes: usedBytes,
            totalBytes: totalBytes
        )

        return MemoryMetrics(
            totalBytes: totalBytes,
            usedBytes: usedBytes,
            appBytes: appBytes,
            wiredBytes: wiredBytes,
            compressedBytes: compressedBytes,
            cachedBytes: cachedBytes,
            swapUsedBytes: swapUsedBytes,
            pressure: pressure
        )
    }

    /// Sums cumulative ingress and egress bytes across active physical `AF_LINK` interfaces via `getifaddrs`,
    /// avoiding VPN/virtual tunnel double-counting (falling back to non-loopback interfaces if no `en*` is active).
    static func readNetworkBytes() -> (bytesIn: UInt64, bytesOut: UInt64) {
        var ifaddrPtr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddrPtr) == 0, let first = ifaddrPtr else {
            return (0, 0)
        }
        defer { freeifaddrs(first) }

        var physicalIn: UInt64 = 0
        var physicalOut: UInt64 = 0
        var hasPhysical = false

        var fallbackIn: UInt64 = 0
        var fallbackOut: UInt64 = 0

        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let interface = current.pointee
            let flags = interface.ifa_flags
            let isUp = (flags & UInt32(IFF_UP)) != 0
            let isRunning = (flags & UInt32(IFF_RUNNING)) != 0
            let isLoopback = (flags & UInt32(IFF_LOOPBACK)) != 0

            if isUp && isRunning && !isLoopback,
               let addr = interface.ifa_addr,
               addr.pointee.sa_family == UInt8(AF_LINK),
               let dataPtr = interface.ifa_data {
                let data = dataPtr.assumingMemoryBound(to: if_data.self).pointee
                let bytesIn = UInt64(data.ifi_ibytes)
                let bytesOut = UInt64(data.ifi_obytes)

                fallbackIn &+= bytesIn
                fallbackOut &+= bytesOut

                if let namePtr = interface.ifa_name {
                    let name = String(cString: namePtr)
                    if MetricsMath.isPhysicalNetworkInterface(name) {
                        hasPhysical = true
                        physicalIn &+= bytesIn
                        physicalOut &+= bytesOut
                    }
                }
            }

            cursor = interface.ifa_next
        }

        return hasPhysical ? (physicalIn, physicalOut) : (fallbackIn, fallbackOut)
    }

    /// Sums cumulative read and write bytes from IOKit `IOBlockStorageDriver` statistics dictionaries.
    static func readDiskIOBytes() -> (read: UInt64, write: UInt64) {
        guard let matching = IOServiceMatching("IOBlockStorageDriver") else {
            return (0, 0)
        }

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else {
            return (0, 0)
        }
        defer { IOObjectRelease(iterator) }

        var totalRead: UInt64 = 0
        var totalWrite: UInt64 = 0

        while true {
            let service = IOIteratorNext(iterator)
            if service == 0 { break }
            defer { IOObjectRelease(service) }

            if let cfStats = IORegistryEntryCreateCFProperty(
                service,
                "Statistics" as CFString,
                kCFAllocatorDefault,
                0
            )?.takeRetainedValue(),
               let stats = cfStats as? [String: Any] {
                if let readNum = stats["Bytes (Read)"] as? NSNumber {
                    totalRead &+= readNum.uint64Value
                }
                if let writeNum = stats["Bytes (Written)"] as? NSNumber {
                    totalWrite &+= writeNum.uint64Value
                }
            }
        }

        return (totalRead, totalWrite)
    }

    /// Reads internal battery telemetry via `IOKit.ps`, returning `nil` gracefully on desktop Macs without a battery.
    static func readBattery() -> BatteryMetrics? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return nil
        }
        let descriptions = sources.compactMap {
            IOPSGetPowerSourceDescription(info, $0)?.takeUnretainedValue() as? [String: Any]
        }
        return battery(from: descriptions, details: readSmartBattery)
    }

    /// `details` is only read when there is an internal battery.
    static func battery(from descriptions: [[String: Any]], details: () -> [String: Any]?) -> BatteryMetrics? {
        for description in descriptions {
            let sourceType = description[kIOPSTypeKey] as? String
            guard sourceType == kIOPSInternalBatteryType else {
                continue
            }

            guard let currentCapacity = description[kIOPSCurrentCapacityKey] as? Int,
                  let maxCapacity = description[kIOPSMaxCapacityKey] as? Int,
                  maxCapacity > 0 else {
                continue
            }

            let chargePercent = Int((Double(currentCapacity) / Double(maxCapacity) * 100.0).rounded())
            let isCharging = (description[kIOPSIsChargingKey] as? Bool) ?? false
            let powerState = description[kIOPSPowerSourceStateKey] as? String
            let isPluggedIn = (powerState == kIOPSACPowerValue) || isCharging

            let rawMinutes: Int? = isCharging
                ? (description[kIOPSTimeToFullChargeKey] as? Int)
                : (description[kIOPSTimeToEmptyKey] as? Int)
            let timeRemainingMinutes: Int? = if let mins = rawMinutes, mins > 0 { mins } else { nil }

            let properties = details() ?? [:]
            let nowWatts = signedWatts(properties, current: "InstantAmperage")
            let averageWatts = signedWatts(properties, current: "Amperage")
            let adapter = properties["AdapterDetails"] as? [String: Any]

            return BatteryMetrics(
                chargePercent: chargePercent,
                isCharging: isCharging,
                isPluggedIn: isPluggedIn,
                timeRemainingMinutes: timeRemainingMinutes,
                powerWatts: (nowWatts ?? averageWatts).map(abs).flatMap { $0 >= 0.05 ? $0 : nil },
                drainWatts: BatteryMetrics.steadyDrain(nowWatts: nowWatts, averageWatts: averageWatts),
                adapterWatts: (adapter?["Watts"] as? NSNumber)?.intValue
            )
        }

        return nil
    }

    /// Reads the properties of `AppleSmartBattery`, if available: voltage, currents and the connected adapter.
    private static func readSmartBattery() -> [String: Any]? {
        guard let matching = IOServiceMatching("AppleSmartBattery") else {
            return nil
        }

        let service = IOServiceGetMatchingService(kIOMainPortDefault, matching)
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }

        var propertiesRef: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &propertiesRef, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let properties = propertiesRef?.takeRetainedValue() as? [String: Any] else {
            return nil
        }
        return properties
    }

    /// Battery power in watts: positive while charging, negative while draining, `nil` if missing or implausible.
    private static func signedWatts(_ properties: [String: Any], current key: String) -> Double? {
        guard let voltageMV = (properties["Voltage"] as? NSNumber)?.doubleValue, voltageMV > 0,
              let ampsNum = properties[key] as? NSNumber else {
            return nil
        }

        // InstantAmperage on Apple Silicon may arrive as a 64-bit two's-complement unsigned integer.
        let signedAmps = Double(Int64(bitPattern: ampsNum.uint64Value))

        let watts = voltageMV * signedAmps / 1_000_000.0
        return abs(watts) < 500 ? watts : nil
    }

    /// Reads CPU time (in nanoseconds) for all accessible processes via `libproc`.
    static func readProcessTaskStats() -> [ProcessTaskRaw] {
        // Unlike `proc_listpids`, `proc_listallpids` returns a PID count; only its buffer size is in bytes.
        let estimatedCount = proc_listallpids(nil, 0)
        guard estimatedCount > 0 else { return [] }

        var pids = [pid_t](repeating: 0, count: Int(estimatedCount) + 64)
        let bufferSize = Int32(pids.count * MemoryLayout<pid_t>.stride)
        let writtenCount = proc_listallpids(&pids, bufferSize)
        guard writtenCount > 0 else { return [] }

        let actualCount = min(pids.count, Int(writtenCount))
        let timebase = Timebase.current
        let taskInfoSize = Int32(MemoryLayout<proc_taskinfo>.size)

        var results: [ProcessTaskRaw] = []
        results.reserveCapacity(actualCount)

        for i in 0..<actualCount {
            let pid = pids[i]
            guard pid > 0 else { continue }

            var taskInfo = proc_taskinfo()
            let ret = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &taskInfo, taskInfoSize)
            guard ret == taskInfoSize else { continue }

            let totalTicks = taskInfo.pti_total_user &+ taskInfo.pti_total_system
            let cpuNanoseconds = timebase.nanoseconds(fromMachTicks: totalTicks)

            results.append(ProcessTaskRaw(pid: pid, cpuNanoseconds: cpuNanoseconds))
        }

        return results
    }

    /// Path of a process's executable. Nil when it can't be read or the file is gone.
    static func readExecutablePath(pid: Int32) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE is 4 * MAXPATHLEN (4096 bytes).
        var buffer = [CChar](repeating: 0, count: 4096)
        return proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 ? decodeCString(buffer) : nil
    }

    private static func decodeCString(_ buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Cached current Mach task port (`mach_task_self_`), read once from libSystem at startup.
    private static let selfTaskPort: mach_port_t = {
        // RTLD_DEFAULT is (void *)-2 on Darwin.
        let rtldDefault = UnsafeMutableRawPointer(bitPattern: -2)
        if let sym = dlsym(rtldDefault, "mach_task_self_") {
            return sym.assumingMemoryBound(to: mach_port_t.self).pointee
        }
        return mach_port_t(MACH_PORT_NULL)
    }()

    private static func currentTaskPort() -> mach_port_t {
        selfTaskPort
    }
}
