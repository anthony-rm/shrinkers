// swift-tools-version: 5.9
import PackageDescription

// Shrinkers — native macOS app.
//
// Four targets, in dependency order:
//   ShrinkersCore      pure Foundation. Scans, savings estimates, selection,
//                      verification rules, replacement pipeline, history and
//                      flow state machine, plus the seams adapters fulfil.
//   ShrinkersPhotoKit  the only target allowed to import Photos.
//   ShrinkersEncode    AVFoundation + ImageIO encoder, probe and verifier
//                      (the only target allowed to import AVFoundation).
//   ShrinkersApp       SwiftUI shell. Thin by design.
//
// macOS 13 (Ventura) minimum, same floor as Keepers.
let package = Package(
    name: "Shrinkers",
    defaultLocalization: "en",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "ShrinkersCore", targets: ["ShrinkersCore"]),
        .library(name: "ShrinkersPhotoKit", targets: ["ShrinkersPhotoKit"]),
        .library(name: "ShrinkersEncode", targets: ["ShrinkersEncode"]),
        .executable(name: "ShrinkersApp", targets: ["ShrinkersApp"]),
    ],
    targets: [
        .target(name: "ShrinkersCore"),
        .target(
            name: "ShrinkersPhotoKit",
            dependencies: ["ShrinkersCore"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "ShrinkersEncode", dependencies: ["ShrinkersCore"]),
        .executableTarget(
            name: "ShrinkersApp",
            dependencies: ["ShrinkersCore", "ShrinkersPhotoKit", "ShrinkersEncode"],
            resources: [.process("Resources")]
        ),
        .testTarget(name: "ShrinkersCoreTests", dependencies: ["ShrinkersCore"]),
        .testTarget(name: "ShrinkersPhotoKitTests", dependencies: ["ShrinkersPhotoKit"]),
        .testTarget(name: "ShrinkersEncodeTests", dependencies: ["ShrinkersEncode", "ShrinkersCore"]),
    ]
)
