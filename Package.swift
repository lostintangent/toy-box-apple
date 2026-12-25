// swift-tools-version: 6.4
import PackageDescription

// Keep platform-specific executables and native tests out of the other platform's build graph.
let mobile = Context.environment["TOY_BOX_MOBILE"] == "1"

func simulatedEntitlements(_ bundleID: String) -> [LinkerSetting] {
    guard let directory = Context.environment["TOY_BOX_SIMULATOR_ENTITLEMENTS"] else { return [] }
    return [.unsafeFlags([
        "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__entitlements",
        "-Xlinker", "\(directory)/\(bundleID).plist",
        "-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__ents_der",
        "-Xlinker", "\(directory)/\(bundleID).plist.der",
    ])]
}

let package = Package(
    name: "ToyBoxDesktop",
    platforms: [.macOS(.v27), .iOS("27.2")],
    products: mobile ? [
        .executable(name: "ToyBoxMobile", targets: ["ToyBoxMobile"]),
        .executable(name: "ToyBoxMobileWidget", targets: ["ToyBoxMobileWidget"]),
        .executable(name: "ToyBoxMobileNotification", targets: ["ToyBoxMobileNotification"]),
        .executable(name: "ToyBoxMobileShare", targets: ["ToyBoxMobileShare"]),
    ] : [
        .executable(name: "ToyBoxDesktop", targets: ["ToyBoxDesktop"]),
        .executable(name: "ToyBoxDesktopShare", targets: ["ToyBoxDesktopShare"]),
        .executable(name: "ToyBoxDesktopWidget", targets: ["ToyBoxDesktopWidget"]),
        // For `toy`, the terminal client in lostintangent/toy-box-cli, which follows our main.
        .library(name: "ToyBoxKit", targets: ["ToyBoxKit"]),
        .library(name: "TranscriptKit", targets: ["TranscriptKit"]),
        .library(name: "ToyBoxClient", targets: ["ToyBoxClient"]),
    ],
    dependencies: [
        .package(url: "https://github.com/lostintangent/thrush", from: "0.17.0"),
    ] + (mobile ? [] : [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ]),
    targets: [
        // The conversation's list and its Markdown, kept free of Toy Box so it could leave as its own library.
        .target(name: "TranscriptKit", path: "Sources/Shared/TranscriptKit"),
        .target(name: "ToyBoxKit", dependencies: ["TranscriptKit"], path: "Sources/Shared/ToyBoxKit"),
        .target(name: "ToyBoxClient", dependencies: ["ToyBoxKit", "TranscriptKit"], path: "Sources/Shared/ToyBoxClient"),
        .target(name: "ToyBoxIntelligence", dependencies: ["ToyBoxKit", "ToyBoxClient", "TranscriptKit"],
                path: "Sources/Shared/ToyBoxIntelligence"),
        .target(name: "ToyBoxUI", dependencies: ["ToyBoxKit", "ToyBoxClient", "ToyBoxWidgetViews", "TranscriptKit"],
                path: "Sources/Shared/ToyBoxUI"),
        .target(name: "ToyBoxWidgetViews", dependencies: ["ToyBoxKit"], path: "Sources/Shared/ToyBoxWidgetViews",
                swiftSettings: [.unsafeFlags(["-application-extension"])]),
        // Only the apps link the terminal, keeping Thrush out of every extension.
        .target(name: "ToyBoxTerminal", dependencies: ["ToyBoxKit", "ToyBoxClient", .product(name: "Thrush", package: "thrush")],
                path: "Sources/Shared/ToyBoxTerminal"),
        // Test helpers only test targets link. It can't import Testing, which `swift build` can't expand.
        .target(name: "ToyBoxTesting", dependencies: ["ToyBoxKit", "ToyBoxClient"], path: "Tests/Shared/ToyBoxTesting"),
    ] + (mobile ? [
        .target(name: "ToyBoxMobileIntegrations", dependencies: ["ToyBoxKit", "ToyBoxClient", "ToyBoxUI"],
                path: "Sources/Mobile/ToyBoxMobileIntegrations",
                swiftSettings: [.unsafeFlags(["-application-extension"])]),
        .executableTarget(name: "ToyBoxMobile", dependencies: [
            "ToyBoxClient", "ToyBoxIntelligence", "ToyBoxUI", "ToyBoxMobileIntegrations", "ToyBoxTerminal",
            "ToyBoxWidgetViews", "TranscriptKit", .product(name: "Thrush", package: "thrush"),
        ], path: "Sources/Mobile/ToyBoxMobile", linkerSettings: simulatedEntitlements("dev.toybox.mobile")),
        .executableTarget(
            name: "ToyBoxMobileWidget", dependencies: [
                "ToyBoxKit", "ToyBoxMobileIntegrations", "ToyBoxUI", "ToyBoxWidgetViews",
            ],
            path: "Sources/Mobile/Extensions/ToyBoxMobileWidget",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
                + simulatedEntitlements("dev.toybox.mobile.widget")
        ),
        .executableTarget(
            name: "ToyBoxMobileNotification", dependencies: ["ToyBoxMobileIntegrations"],
            path: "Sources/Mobile/Extensions/ToyBoxMobileNotification",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
                + simulatedEntitlements("dev.toybox.mobile.notification")
        ),
        .executableTarget(
            name: "ToyBoxMobileShare", dependencies: ["ToyBoxKit", "ToyBoxClient", "ToyBoxUI", "ToyBoxMobileIntegrations"],
            path: "Sources/Mobile/Extensions/ToyBoxMobileShare",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
                + simulatedEntitlements("dev.toybox.mobile.share")
        ),
        .testTarget(name: "ToyBoxMobileTests", dependencies: ["ToyBoxMobile", "ToyBoxTesting"], path: "Tests/Mobile/ToyBoxMobileTests"),
        .testTarget(name: "ToyBoxMobileIntegrationsTests",
                    dependencies: ["ToyBoxClient", "ToyBoxKit", "ToyBoxMobileIntegrations", "ToyBoxTesting"],
                    path: "Tests/Mobile/ToyBoxMobileIntegrationsTests"),
        .testTarget(name: "ToyBoxMobileWidgetTests", dependencies: ["ToyBoxMobileWidget"],
                    path: "Tests/Mobile/Extensions/ToyBoxMobileWidgetTests"),
    ] : [
        .target(name: "ToyBoxControlIntents", path: "Sources/Desktop/ToyBoxControlIntents",
                swiftSettings: [.unsafeFlags(["-application-extension"])]),
        .executableTarget(
            name: "ToyBoxDesktopShare",
            path: "Sources/Desktop/Extensions/ToyBoxDesktopShare",
            swiftSettings: [.unsafeFlags(["-application-extension"])],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])]
        ),
        .executableTarget(
            name: "ToyBoxDesktopWidget",
            dependencies: ["ToyBoxKit", "ToyBoxControlIntents", "ToyBoxWidgetViews"],
            path: "Sources/Desktop/Extensions/ToyBoxDesktopWidget",
            swiftSettings: [.unsafeFlags(["-application-extension"])]
        ),
        .executableTarget(
            name: "ToyBoxDesktop",
            dependencies: [
                "ToyBoxKit", "ToyBoxClient", "ToyBoxIntelligence", "ToyBoxUI",
                "ToyBoxControlIntents", "ToyBoxTerminal", "TranscriptKit",
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Thrush", package: "thrush"),
            ],
            path: "Sources/Desktop/ToyBoxDesktop",
            // `bun run benchmark` also passes it to its release build. The shipped app never has it.
            swiftSettings: [.define("TOY_BOX_BENCHMARK", .when(configuration: .debug))],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        .testTarget(name: "ToyBoxDesktopTests", dependencies: ["ToyBoxDesktop", "ToyBoxTesting", "TranscriptKit"], path: "Tests/Desktop/ToyBoxDesktopTests"),
        .testTarget(name: "ToyBoxDesktopShareTests", dependencies: ["ToyBoxDesktopShare"],
                    path: "Tests/Desktop/Extensions/ToyBoxDesktopShareTests"),
        .testTarget(name: "ToyBoxDesktopWidgetTests", dependencies: ["ToyBoxDesktopWidget"],
                    path: "Tests/Desktop/Extensions/ToyBoxDesktopWidgetTests"),
    ]) + [
        .testTarget(
            name: "ToyBoxKitTests",
            dependencies: ["ToyBoxKit", "TranscriptKit"],
            path: "Tests/Shared/ToyBoxKitTests",
            resources: [.copy("Fixtures")]
        ),
        .testTarget(name: "TranscriptKitTests", dependencies: ["TranscriptKit"], path: "Tests/Shared/TranscriptKitTests"),
        .testTarget(name: "ToyBoxClientTests", dependencies: ["ToyBoxClient", "ToyBoxTesting"], path: "Tests/Shared/ToyBoxClientTests"),
        .testTarget(name: "ToyBoxUITests", dependencies: ["ToyBoxUI", "ToyBoxTesting", "TranscriptKit"], path: "Tests/Shared/ToyBoxUITests"),
        .testTarget(name: "ToyBoxTerminalTests", dependencies: ["ToyBoxTerminal"], path: "Tests/Shared/ToyBoxTerminalTests"),
        .testTarget(
            name: "ToyBoxIntelligenceTests",
            dependencies: ["ToyBoxIntelligence"],
            path: "Tests/Shared/ToyBoxIntelligenceTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
