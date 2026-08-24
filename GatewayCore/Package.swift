// swift-tools-version: 6.0
import PackageDescription

// GatewayCore holds ALL of the MCP gateway's logic: JSON-RPC/MCP framing,
// IMAP/SMTP clients, sanitization, and the action policy layer. Like
// GatepostCore it stays UI-framework-free — Foundation plus the Network and
// Security system frameworks — so every code path runs under `swift test`
// with no live sockets (recorded transcripts only) and no Xcode in the loop.
let package = Package(
    name: "GatewayCore",
    platforms: [
        .macOS(.v13)
    ],
    products: [
        .library(name: "GatewayCore", targets: ["GatewayCore"])
    ],
    dependencies: [
        .package(path: "../GatepostCore")
    ],
    targets: [
        .target(
            name: "GatewayCore",
            dependencies: [
                .product(name: "GatepostCore", package: "GatepostCore")
            ]
        ),
        .testTarget(
            name: "GatewayCoreTests",
            dependencies: ["GatewayCore"],
            // Fixtures are copied verbatim (same rationale as GatepostCore):
            // transcript bytes must reach tests unmodified.
            resources: [.copy("Fixtures")]
        )
    ]
)
