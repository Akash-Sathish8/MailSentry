// swift-tools-version: 6.0
import PackageDescription

// Standalone false-positive survey tool. Depends on GatepostCore by path and
// is NOT part of the Xcode project or any App Store target — it exists so
// real exported mailboxes can be scanned in bulk before submission.
let package = Package(
    name: "gatepost-scan",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(path: "../../GatepostCore")
    ],
    targets: [
        .executableTarget(
            name: "gatepost-scan",
            dependencies: [.product(name: "GatepostCore", package: "GatepostCore")]
        )
    ]
)
