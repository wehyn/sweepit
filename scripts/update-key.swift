import CryptoKit
import Foundation

// Sparkle 2.11 exports a base64-encoded 32-byte Ed25519 seed. Never print private material.
if CommandLine.arguments.dropFirst().first == "test" {
    let key = Curve25519.Signing.PrivateKey()
    try key.rawRepresentation.base64EncodedData().write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    print(key.publicKey.rawRepresentation.base64EncodedString())
} else {
    guard let line = readLine(), let seed = Data(base64Encoded: line), seed.count == 32,
          let key = try? Curve25519.Signing.PrivateKey(rawRepresentation: seed),
          key.publicKey.rawRepresentation.base64EncodedString() == ProcessInfo.processInfo.environment["SWEEPIT_ED25519_PUBLIC_KEY"]
    else {
        fputs("Missing or mismatched Sparkle signing keys. Use a 32-byte seed.\n", stderr)
        exit(1)
    }
}
