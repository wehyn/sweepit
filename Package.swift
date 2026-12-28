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
    dependencies: [.package(url: "https://github.com/sparkle-project/Sparkle.git", exact: "2.11.1")],
    targets: [
        .target(
            name: "SweepitCore",
            path: "Sources/SweepitCore"
        ),
        .executableTarget(
            name: "Sweepit",
            dependencies: ["SweepitCore", .product(name: "Sparkle", package: "Sparkle")],
            path: "Sources/Sweepit",
            linkerSettings: [
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                // `swift build` marks the app as built with the macOS 15 SDK, so newer systems draw its
                // controls in their old style. This states the SDK that has Liquid Glass; the app
                // still runs on macOS 15.
                .unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"])
            ]
        ),
        .testTarget(
            name: "SweepitCoreTests",
            dependencies: ["SweepitCore"],
            path: "Tests/SweepitCoreTests"
        )
    ],
    swiftLanguageModes: [.v6]
)
