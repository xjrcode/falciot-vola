// swift-tools-version:6.0
import PackageDescription

let package = Package(
    // The project is Falciot Vola; the app, its executable and its module are Vola.
    name: "FalciotVola",
    // macOS 26 so the binary is linked as a macOS 26 app (Liquid Glass, current AppKit behaviour).
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0")
    ],
    targets: [
        .executableTarget(
            name: "Vola",
            dependencies: ["Yams"],
            path: "Sources/Vola",
            // Swift 6 language mode: data-race checks are errors, not warnings.
            swiftSettings: [.swiftLanguageMode(.v6), .unsafeFlags(["-Osize"], .when(configuration: .release))]
        )
    ]
)
