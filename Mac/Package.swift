// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "KestrelMac",
    platforms: [.macOS("26.0")],
    products: [
        .executable(name: "Kestrel", targets: ["Kestrel"]),
        .executable(name: "KestrelHandsCheck", targets: ["KestrelHandsCheck"]),
        .executable(name: "KestrelCallCheck", targets: ["KestrelCallCheck"]),
    ],
    dependencies: [
        // The iPhone app's voices.
        .package(name: "DiveVoice", path: "../iOS/Voice"),
    ],
    targets: [
        // Shared holds links to the iPhone app's own files, so both use one copy.
        .target(name: "KestrelMac", dependencies: [.product(name: "DiveVoice", package: "DiveVoice")], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "Kestrel", dependencies: ["KestrelMac"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "KestrelHandsCheck", dependencies: ["KestrelMac"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .executableTarget(name: "KestrelCallCheck", dependencies: ["KestrelMac"], swiftSettings: [.swiftLanguageMode(.v5)]),
        .testTarget(name: "KestrelMacTests", dependencies: ["KestrelMac"], swiftSettings: [.swiftLanguageMode(.v5)]),
    ]
)
