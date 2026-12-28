import Foundation

public enum UpdatePolicy {
    public static func isConfigured(bundle: URL, info: [String: Any]) -> Bool {
        guard bundle.pathExtension == "app",
              let feed = info["SUFeedURL"] as? String, let url = URL(string: feed),
              url.scheme == "https", let host = url.host, !host.isEmpty,
              let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
              info["SURequireSignedFeed"] as? Bool == true,
              info["SUVerifyUpdateBeforeExtraction"] as? Bool == true
        else { return false }
        return true
    }
}

/// A check can finish after a clean or uninstall has started.
@MainActor
public final class UpdateGate {
    public init() {}
    private var resume: (() -> Void)?
    public var cleaning = false {
        didSet {
            guard !cleaning, let resume else { return }
            self.resume = nil
            resume()
        }
    }

    public func postpone(_ install: @escaping () -> Void) -> Bool {
        guard cleaning else { return false }
        resume = install
        return true
    }
}
