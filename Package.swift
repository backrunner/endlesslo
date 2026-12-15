// swift-tools-version: 5.10
import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let rustReleaseDir = "\(packageRoot)/target/release"

let sharedLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([
        "-L", rustReleaseDir,
        "-Xlinker", "-rpath", "-Xlinker", rustReleaseDir,
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
    ]),
    .linkedLibrary("endlesslo_core"),
    .linkedFramework("AppKit"),
    .linkedFramework("SwiftUI"),
    .linkedFramework("Metal"),
    .linkedFramework("MetalKit"),
    .linkedFramework("QuartzCore"),
    .linkedFramework("Security"),
]

let package = Package(
    name: "EndlessLo",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "EndlessLoUI", targets: ["EndlessLoUI"]),
        .executable(name: "EndlessLo", targets: ["EndlessLo"]),
    ],
    targets: [
        .systemLibrary(
            name: "EndlessLoCore",
            path: "crates/endlesslo-core/include"
        ),
        .target(
            name: "EndlessLoUI",
            dependencies: ["EndlessLoCore"],
            path: "apps/macos/Sources/EndlessLoUI",
            linkerSettings: sharedLinkerSettings
        ),
        .executableTarget(
            name: "EndlessLo",
            dependencies: ["EndlessLoUI"],
            path: "apps/macos/Sources/EndlessLoApp"
        ),
        .testTarget(
            name: "EndlessLoTests",
            dependencies: ["EndlessLoUI", "EndlessLoCore"],
            path: "apps/macos/Tests/EndlessLoTests"
        ),
    ]
)
