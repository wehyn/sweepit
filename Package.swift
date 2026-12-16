// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Sweepit",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "SweepitCore", targets: ["SweepitCore"]),
        .executable(name: "Sweepit", targets: ["Sweepit"])
    ],
    targets: [
        .target(
            name: "SweepitCore",
            path: "Sources/SweepitCore"
        ),
        .executableTarget(
            name: "Sweepit",
            dependencies: ["SweepitCore"],
            path: "Sources/Sweepit"
        ),
        .testTarget(
            name: "SweepitCoreTests",
            dependencies: ["SweepitCore"],
            path: "Tests/SweepitCoreTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
