// swift-tools-version:6.2
import PackageDescription

let swift: [SwiftSetting] = [.swiftLanguageMode(.v5), .unsafeFlags(["-Osize"], .when(configuration: .release))]

let package = Package(
    name: "Macord",
    platforms: [.macOS(.v26)],
    targets: [
        // The app. AppKit only: no SwiftUI, no web views, no third-party code.
        .executableTarget(name: "Macord", swiftSettings: swift, linkerSettings: [.linkedLibrary("z")]),
        // Shows discord.com's own login page. A separate process, so WebKit never loads into the app.
        .executableTarget(name: "MacordLogin", swiftSettings: swift),
        // A fake Discord server for development, tests and memory benchmarks.
        .executableTarget(name: "mockcord", swiftSettings: swift),
    ]
)
