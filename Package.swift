// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "EventKitMCP",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "eventkit-mcp", targets: ["eventkit-mcp"]),
    ],
    dependencies: [
        .package(url: "https://github.com/modelcontextprotocol/swift-sdk.git", from: "0.9.0"),
        .package(url: "https://github.com/apple/swift-nio.git", from: "2.65.0"),
    ],
    targets: [
        // Tools, configuration and the MCP request handling. No EventKit here, so the
        // tests run against a fake store.
        .target(
            name: "EventKitMCPCore",
            dependencies: [.product(name: "MCP", package: "swift-sdk")]
        ),
        // The real store: Apple Calendar and Reminders through EventKit.
        .target(
            name: "EventKitMCPStore",
            dependencies: ["EventKitMCPCore"]
        ),
        // The HTTP server (SwiftNIO) in front of `App`.
        .target(
            name: "EventKitMCPHTTP",
            dependencies: [
                "EventKitMCPCore",
                .product(name: "MCP", package: "swift-sdk"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "NIOPosix", package: "swift-nio"),
                .product(name: "NIOHTTP1", package: "swift-nio"),
            ]
        ),
        // The entry point and the settings window.
        .executableTarget(
            name: "eventkit-mcp",
            dependencies: [
                "EventKitMCPCore",
                "EventKitMCPStore",
                "EventKitMCPHTTP",
            ]
        ),
        // The fake store the tests share.
        .target(
            name: "EventKitMCPTestSupport",
            dependencies: ["EventKitMCPCore"],
            path: "Tests/EventKitMCPTestSupport"
        ),
        .testTarget(
            name: "EventKitMCPCoreTests",
            dependencies: ["EventKitMCPCore", "EventKitMCPTestSupport", .product(name: "MCP", package: "swift-sdk")]
        ),
        // The HTTP server on a real socket on 127.0.0.1, with the fake store.
        .testTarget(
            name: "EventKitMCPHTTPTests",
            dependencies: [
                "EventKitMCPHTTP", "EventKitMCPCore", "EventKitMCPTestSupport",
                .product(name: "NIOCore", package: "swift-nio"),
            ]
        ),
        // The parts of the real store that work on plain values. These tests never create an
        // EventKitStore: that would open the calendars and reminders of the Mac they run on.
        .testTarget(
            name: "EventKitMCPStoreTests",
            dependencies: ["EventKitMCPStore"]
        ),
    ]
)
