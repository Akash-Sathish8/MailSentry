// swift-tools-version: 6.2
import PackageDescription

// MailSentry's evaluation suite. Nothing here ships in the app.
//
// EvalKit (dataset, splits, metrics, report) is plain Swift and runs on
// macOS 26 so prompt iterations can start before the upgrade. Apple's
// Evaluations framework (macOS 27 / Xcode 27) wraps the same subjects and
// metrics in the `EvaluationsSuite` test target, guarded by
// `#if canImport(Evaluations)` so this package builds on both.
let package = Package(
    name: "MailSentryEvals",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "msevals", targets: ["msevals"])
    ],
    dependencies: [
        .package(path: "../GatepostCore"),
        .package(path: "../GatepostSemantic"),
    ],
    targets: [
        .target(
            name: "EvalKit",
            dependencies: [
                .product(name: "GatepostCore", package: "GatepostCore"),
                .product(name: "GatepostSemantic", package: "GatepostSemantic"),
            ]
        ),
        .executableTarget(name: "msevals", dependencies: ["EvalKit"]),
        .testTarget(name: "EvalKitTests", dependencies: ["EvalKit"]),
    ]
)
