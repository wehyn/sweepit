import Foundation
import Testing
@testable import SweepitCore

struct UpdatePolicyTests {
    @Test func requiresSecureBundle() {
        let app = URL(fileURLWithPath: "/Applications/Sweepit.app")
        var info: [String: Any] = ["SUFeedURL": "https://example.org/appcast.xml",
                                   "SUPublicEDKey": Data(repeating: 1, count: 32).base64EncodedString(),
                                   "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true]
        #expect(UpdatePolicy.isConfigured(bundle: app, info: info))
        #expect(!UpdatePolicy.isConfigured(bundle: app.deletingPathExtension(), info: info))
        for key in info.keys {
            #expect(!UpdatePolicy.isConfigured(bundle: app, info: info.filter { $0.key != key }))
        }
        info["SUFeedURL"] = "http://example.org/appcast.xml"
        #expect(!UpdatePolicy.isConfigured(bundle: app, info: info))
    }

    @Test @MainActor func defersOnceUntilIdle() {
        let gate = UpdateGate()
        var resumed = 0
        #expect(!gate.postpone { resumed += 1 })
        gate.cleaning = true
        #expect(gate.postpone { resumed += 1 })
        #expect(resumed == 0)
        gate.cleaning = false
        gate.cleaning = false
        #expect(resumed == 1)
    }
}
