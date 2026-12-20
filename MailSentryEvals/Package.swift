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
        .package(path: "../GatewayCore"),
    ],
    targets: [
        .target(
            name: "EvalKit",
            dependencies: [
                .product(name: "GatepostCore", package: "GatepostCore"),
                .product(name: "GatepostSemantic", package: "GatepostSemantic"),
            ]
        ),
        // Evaluation C's harness: an on-device agent with tools that speak
        // MCP JSON-RPC to the real GatewayCore server. Plain Swift (runs on
        // macOS 26); the Evaluations-framework wrapper lives in the suite.
        .target(
            name: "AgentEval",
            dependencies: [
                "EvalKit",
                .product(name: "GatewayCore", package: "GatewayCore"),
            ]
        ),
        .executableTarget(name: "msevals", dependencies: ["EvalKit", "AgentEval"]),
        .testTarget(name: "EvalKitTests", dependencies: ["EvalKit", "AgentEval"]),
        // Apple's Evaluations framework (Xcode 27 / macOS 27). Opt-in, slow
        // (it drives the live model): MAILSENTRY_EVALUATIONS=A|C|all.
        .testTarget(name: "EvaluationsSuite", dependencies: ["EvalKit", "AgentEval"]),
    ]
)
