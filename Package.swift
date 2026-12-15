// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "orvios",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "orvios", targets: ["Orvios"]),
        .executable(name: "orvios-smc", targets: ["OrviosSMC"]),
        // SwiftPM executable for type-checking only; scripts/bundle-app.sh builds the signed
        // WidgetKit .appex from WidgetExtension/OrviosFotMobWidgetExtension.xcodeproj using
        // the same Sources/OrviosFotMobWidget files.
        .executable(name: "OrviosFotMobWidget", targets: ["OrviosFotMobWidget"]),
        .library(name: "OrviosCore", targets: ["OrviosCore"]),
        .library(name: "OrviosNotch", targets: ["OrviosNotch"]),
        .library(name: "OrviosApp", targets: ["OrviosApp"])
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
            name: "OrviosCore",
            path: "Sources/OrviosCore"
        ),
        .target(
            name: "OrviosNotch",
            dependencies: [
                "OrviosCore",
                .product(name: "Defaults", package: "Defaults"),
                .product(name: "KeyboardShortcuts", package: "KeyboardShortcuts"),
                .product(name: "Lottie", package: "lottie-spm"),
                .product(name: "MacroVisionKit", package: "MacroVisionKit"),
                .product(name: "SkyLightWindow", package: "SkyLightWindow"),
                .product(name: "SwiftUIIntrospect", package: "swiftui-introspect")
            ],
            path: "Sources/OrviosNotch",
            linkerSettings: [
                .linkedLibrary("sqlite3")
            ]
        ),
        .target(
            name: "OrviosApp",
            dependencies: ["OrviosCore", "OrviosNotch"],
            path: "Sources/Orvios"
        ),
        .executableTarget(
            name: "Orvios",
            dependencies: ["OrviosApp"],
            path: "Sources/OrviosLauncher"
        ),
        .executableTarget(
            name: "OrviosSMC",
            dependencies: ["OrviosCore"],
            path: "Sources/OrviosSMC"
        ),
        .executableTarget(
            name: "OrviosFotMobWidget",
            dependencies: ["OrviosCore"],
            path: "Sources/OrviosFotMobWidget"
        ),
        .testTarget(
            name: "OrviosCoreTests",
            dependencies: ["OrviosCore"],
            path: "Tests/OrviosCoreTests"
        ),
        .testTarget(
            name: "OrviosNotchTests",
            dependencies: ["OrviosNotch", "OrviosCore"],
            path: "Tests/OrviosNotchTests"
        ),
        .testTarget(
            name: "OrviosAppTests",
            dependencies: [
                "OrviosApp",
                "OrviosCore",
                "OrviosNotch",
                .product(name: "Defaults", package: "Defaults")
            ],
            path: "Tests/OrviosAppTests"
        )
    ]
)
