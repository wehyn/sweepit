import Foundation
import Synchronization

/// Reads the temperature sensors inside Apple silicon chips.
///
/// macOS has no public way to read them; `ProcessInfo.thermalState` only gives a level. These IOKit functions are
/// undocumented, so they are looked up by name: where one is missing, or on Intel Macs, there is simply no reading.
final class ChipThermometer: Sendable {
    static let shared = ChipThermometer()

    private typealias CreateClient = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatching = @convention(c) (CFTypeRef, CFDictionary) -> Int32
    private typealias CopyServices = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyProperty = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEvent = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias FloatValue = @convention(c) (CFTypeRef, Int32) -> Double

    private static let temperatureEvent: Int64 = 15
    private static let temperatureField: Int32 = 15 << 16

    /// Finding the sensors is slow and reading them is not, so they are found once.
    private struct Sensors: @unchecked Sendable {
        /// The sensors stop answering when their client goes away.
        let client: CFTypeRef
        let services: [CFTypeRef]
        let copyEvent: CopyEvent
        let floatValue: FloatValue
    }

    private enum State {
        case notLookedUp
        case unavailable
        case ready(Sensors)
    }

    private let state = Mutex(State.notLookedUp)

    /// Temperature of the hottest part of the chip in degrees Celsius.
    func hottest() -> Double? {
        state.withLock { state in
            if case .notLookedUp = state {
                state = Self.findSensors().map(State.ready) ?? .unavailable
            }
            guard case let .ready(sensors) = state else { return nil }
            return Self.hottest(of: sensors.services.compactMap { service in
                sensors.copyEvent(service, Self.temperatureEvent, 0, 0).map {
                    sensors.floatValue($0.takeRetainedValue(), Self.temperatureField)
                }
            })
        }
    }

    /// Leaves out what a working chip can't be: unused sensors report values such as -22.
    static func hottest(of readings: [Double]) -> Double? {
        readings.filter { $0 > 0 && $0 < 130 }.max()
    }

    /// The chip's own sensors are named "PMU tdie1" and so on. Others belong to the battery, storage or power supply.
    static func isChipSensor(_ name: String) -> Bool {
        name.contains("tdie")
    }

    private static func findSensors() -> Sensors? {
        guard let library = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY) else { return nil }
        func function<T>(_ name: String, as type: T.Type) -> T? {
            dlsym(library, name).map { unsafeBitCast($0, to: type) }
        }
        guard let createClient = function("IOHIDEventSystemClientCreate", as: CreateClient.self),
              let setMatching = function("IOHIDEventSystemClientSetMatching", as: SetMatching.self),
              let copyServices = function("IOHIDEventSystemClientCopyServices", as: CopyServices.self),
              let copyProperty = function("IOHIDServiceClientCopyProperty", as: CopyProperty.self),
              let copyEvent = function("IOHIDServiceClientCopyEvent", as: CopyEvent.self),
              let floatValue = function("IOHIDEventGetFloatValue", as: FloatValue.self),
              let client = createClient(nil)?.takeRetainedValue()
        else { return nil }

        // Apple's own usage page, temperature sensors.
        _ = setMatching(client, ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5] as CFDictionary)
        let services = (copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []).filter {
            (copyProperty($0, "Product" as CFString)?.takeRetainedValue() as? String).map(isChipSensor) ?? false
        }
        guard !services.isEmpty else { return nil }
        return Sensors(client: client, services: services, copyEvent: copyEvent, floatValue: floatValue)
    }
}
