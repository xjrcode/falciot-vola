// swift-tools-version:6.0
import PackageDescription

let package = Package(
    // The project is Falciot Vola; the app, its executable and its module are Vola.
    name: "FalciotVola",
    // macOS 26 so the binary is linked as a macOS 26 app (Liquid Glass, current AppKit behaviour).
    platforms: [.macOS("26.0")],
    dependencies: [
        .package(url: "https://github.com/xjrcode/falciot-core.git", from: "0.3.0"),
        .package(url: "https://github.com/jpsim/Yams.git", from: "5.1.0"),
        // Automatic updates (MECHANICS.md, "Updates"). An exact release: the framework embedded in the app and the
        // signing tool the release workflow uses both come from this one binary artifact.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1")
    ],
    targets: [
        .executableTarget(
            name: "Vola",
            dependencies: [
                .product(name: "FalciotUI", package: "falciot-core"),
                .product(name: "FalciotOpenAPI", package: "falciot-core"),
                .product(name: "FalciotDates", package: "falciot-core"),
                .product(name: "FalciotBusinessCentral", package: "falciot-core"),
                "Yams", .product(name: "Sparkle", package: "Sparkle")
            ],
            path: "Sources/Vola",
            // Swift 6 language mode: data-race checks are errors, not warnings.
            swiftSettings: [.swiftLanguageMode(.v6), .unsafeFlags(["-Osize"], .when(configuration: .release))],
            // Sparkle.framework is embedded in Vola.app/Contents/Frameworks by build-app.sh.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        )
    ]
)
