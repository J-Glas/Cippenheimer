// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Command Line Tools ships Swift Testing, but some SwiftPM versions omit the
// TestingMacros plugin on incremental builds. Point the test target at it when
// the Command Line Tools layout is present; full Xcode/CI does not need this.
let commandLineToolsTestingMacros =
    "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/libTestingMacros.dylib"
let testSwiftSettings: [SwiftSetting] = FileManager.default.fileExists(
    atPath: commandLineToolsTestingMacros
) ? [
    .unsafeFlags([
        "-Xfrontend", "-load-plugin-library",
        "-Xfrontend", commandLineToolsTestingMacros
    ])
] : []

let package = Package(
    name: "Cippenheimer",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "Cippenheimer", targets: ["Cippenheimer"])
    ],
    targets: [
        .executableTarget(
            name: "Cippenheimer",
            path: "Sources/Cippenheimer",
            exclude: ["Resources"]
        ),
        .testTarget(
            name: "CippenheimerTests",
            dependencies: ["Cippenheimer"],
            path: "Tests/CippenheimerTests",
            swiftSettings: testSwiftSettings
        )
    ]
)
