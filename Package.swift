// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ScreenSalvage",
    platforms: [.macOS(.v15)],
    targets: [
        // Declarations for the CoreGraphics virtual display classes (not in the public SDK).
        .target(name: "CVirtualDisplay"),
        // Pure geometry and layout planning. No display side effects, so it is unit tested.
        .target(name: "SalvageCore"),
        .executableTarget(
            name: "ScreenSalvage",
            dependencies: ["CVirtualDisplay", "SalvageCore"]
        ),
        .testTarget(name: "SalvageCoreTests", dependencies: ["SalvageCore"]),
    ],
    swiftLanguageModes: [.v5]
)
