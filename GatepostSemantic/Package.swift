// swift-tools-version: 6.2
import PackageDescription

// The on-device semantic layer. Separate from GatepostCore on purpose: this is
// the only package that imports FoundationModels, so GatepostCore stays pure
// Foundation and fully testable anywhere. Everything model-free here (chunking,
// aggregation, error mapping) is tested with fakes; tests that need the real
// model run only when MAILSENTRY_LIVE_MODEL=1 and the model is available.
let package = Package(
    name: "GatepostSemantic",
    platforms: [
        // The app's deployment target. FoundationModels exists from macOS 26;
        // newer APIs (tokenCount, 26.4) are used behind availability checks.
        .macOS(.v26)
    ],
    products: [
        .library(name: "GatepostSemantic", targets: ["GatepostSemantic"])
    ],
    dependencies: [
        .package(path: "../GatepostCore")
    ],
    targets: [
        .target(
            name: "GatepostSemantic",
            dependencies: [.product(name: "GatepostCore", package: "GatepostCore")]
        ),
        .testTarget(
            name: "GatepostSemanticTests",
            dependencies: ["GatepostSemantic"]
        ),
    ]
)
