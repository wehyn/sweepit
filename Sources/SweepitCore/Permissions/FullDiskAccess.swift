import Foundation

public enum FullDiskAccessStatus: Equatable, Sendable {
    case granted
    case denied
    case unknown
}

/// Checks whether the process can read macOS TCC-protected directories without triggering prompts.
public struct FullDiskAccessChecker: Sendable {
    /// Deep link directly to System Settings → Privacy & Security → Full Disk Access.
    public static let systemSettingsURL = URL(
        string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles"
    )!

    private let probePaths: [String]

    public init(probePaths: [String] = FullDiskAccessChecker.defaultProbePaths()) {
        self.probePaths = probePaths
    }

    public static func defaultProbePaths(homeDirectory: String = NSHomeDirectory()) -> [String] {
        [
            "/Library/Application Support/com.apple.TCC/TCC.db",
            "\(homeDirectory)/Library/Safari/CloudTabs.db",
            "\(homeDirectory)/Library/Mail",
            "\(homeDirectory)/Library/Messages"
        ]
    }

    /// Evaluates access by attempting to inspect the configured protected paths.
    public func check() -> FullDiskAccessStatus {
        let fm = FileManager.default
        var sawProtectedDenial = false

        for path in probePaths {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir) else {
                continue
            }

            if isDir.boolValue {
                do {
                    _ = try fm.contentsOfDirectory(atPath: path)
                    return .granted
                } catch let error as NSError {
                    if isPermissionError(error) {
                        sawProtectedDenial = true
                    }
                }
            } else {
                if let handle = FileHandle(forReadingAtPath: path) {
                    try? handle.close()
                    return .granted
                }
                if errno == EPERM || errno == EACCES {
                    sawProtectedDenial = true
                }
            }
        }

        return sawProtectedDenial ? .denied : .unknown
    }

    private func isPermissionError(_ error: NSError) -> Bool {
        if error.domain == NSCocoaErrorDomain && error.code == NSFileReadNoPermissionError {
            return true
        }
        if error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES)) {
            return true
        }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return isPermissionError(underlying)
        }
        return false
    }
}
