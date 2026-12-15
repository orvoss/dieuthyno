// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "dieuthyno",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "dieuthyno", targets: ["Dieuthyno"]),
        .executable(name: "dieuthyno-smc", targets: ["DieuthynoSMC"]),
        // SwiftPM executable for type-checking only; scripts/bundle-app.sh builds the signed
        // WidgetKit .appex from WidgetExtension/DieuthynoFotMobWidgetExtension.xcodeproj using
        // the same Sources/DieuthynoFotMobWidget files.
        .executable(name: "DieuthynoFotMobWidget", targets: ["DieuthynoFotMobWidget"]),
        .library(name: "DieuthynoCore", targets: ["DieuthynoCore"]),
        .library(name: "DieuthynoNotch", targets: ["DieuthynoNotch"]),
        .library(name: "DieuthynoApp", targets: ["DieuthynoApp"])
    ],
    dependencies: [
        .package(url: "https://github.com/sindresorhus/Defaults", from: "9.0.6"),
        .package(url: "https://github.com/sindresorhus/KeyboardShortcuts", from: "2.4.0"),
        .package(url: "https://github.com/airbnb/lottie-spm.git", from: "4.5.2"),
        .package(url: "https://github.com/TheBoredTeam/MacroVisionKit", from: "0.2.0"),
        .package(url: "https://github.com/Lakr233/SkyLightWindow", from: "1.0.0"),
        .package(url: "https://github.com/siteline/swiftui-introspect", from: "1.3.0")
    ],
    targets: [
        .target(
            name: "DieuthynoCore",
            path: "Sources/DieuthynoCore"
        ),
        .target(
            name: "DieuthynoNotch",
            dependencies: [
                "DieuthynoCore",
                .product(name: "Defaults", package: "Defaults"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Lottie", package: "lottie-spm"),
                .product(name: "MacroVisionKit", package: "MacroVisionKit"),
                .product(name: "SkyLightWindow", package: "SkyLightWindow"),
                .product(name: "SwiftUIIntrospect", package: "swiftui-introspect")
            ],
            path: "Sources/DieuthynoNotch",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "DieuthynoApp",
            dependencies: ["DieuthynoCore", "DieuthynoNotch"],
            path: "Sources/Dieuthyno"
        ),
        .executableTarget(
            name: "Dieuthyno",
            dependencies: ["DieuthynoApp"],
            path: "Sources/DieuthynoLauncher"
        ),
        .executableTarget(
            name: "DieuthynoSMC",
            dependencies: ["DieuthynoCore"],
            path: "Sources/DieuthynoSMC"
        ),
        .executableTarget(
            name: "DieuthynoFotMobWidget",
            dependencies: ["DieuthynoCore"],
            path: "Sources/DieuthynoFotMobWidget"
        ),
        .testTarget(
            name: "DieuthynoCoreTests",
            dependencies: ["DieuthynoCore"],
            path: "Tests/DieuthynoCoreTests"
        ),
        .testTarget(
            name: "DieuthynoNotchTests",
            dependencies: ["DieuthynoNotch", "DieuthynoCore"],
            path: "Tests/DieuthynoNotchTests"
        ),
        .testTarget(
            name: "DieuthynoAppTests",
            dependencies: [
                "DieuthynoApp",
                "DieuthynoCore",
                "DieuthynoNotch",
                .product(name: "Defaults", package: "Defaults")
            ],
            path: "Tests/DieuthynoAppTests"
        )
    ]
)
