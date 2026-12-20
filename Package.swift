// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Worklog",
    platforms: [.macOS(.v14)],
    dependencies: [
        // The official Model Context Protocol SDK, used only by WorklogMCP.
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", exact: "0.12.1"),
        // Sparkle: checks for, downloads, verifies and installs new versions. Used only by the app.
        .package(url: "https://github.com/sparkle-project/Sparkle", from: "2.6.0"),
    ],
    targets: [
        // Foundation-only: models, storage, log parsing, the session rules and the agent tools.
        .target(name: "WorklogCore"),
        // Local MCP server (stdio) so an AI agent can read and update Worklog. A thin adapter over
        // WorklogCore.AgentAPI.
        .executableTarget(
            name: "WorklogMCP",
            dependencies: ["WorklogCore", .product(name: "MCP", package: "swift-sdk")]
        ),
        // The app: recorder, windows and menu bar item.
        .executableTarget(
            name: "Worklog",
            dependencies: ["WorklogCore", .product(name: "Sparkle", package: "Sparkle")],
            linkerSettings: [
                // Inside Worklog.app the Sparkle framework sits in Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                // Apple's on-device model exists only on macOS 26 and later: link it weakly so
                // Worklog still opens on macOS 14 and 15 (it then drafts notes without it).
                .unsafeFlags(["-Xlinker", "-weak_framework", "-Xlinker", "FoundationModels"]),
            ]
        ),
        .testTarget(name: "WorklogCoreTests", dependencies: ["WorklogCore"]),
    ]
)
