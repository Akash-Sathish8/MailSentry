// swift-tools-version: 6.0
import PackageDescription

// GatepostCore holds ALL of MailSentry's analysis logic. It depends only on
// Foundation so every code path is exercised by `swift test` with no MailKit,
// AppKit, or SwiftUI in the loop. The app and the Mail extension consume it as
// a local package; neither adds logic of its own.
let package = Package(
    name: "GatepostCore",
    platforms: [
        // Kept intentionally low: the package is pure Foundation, so tests run
        // on any recent macOS toolchain even though the shipping app targets a
        // newer OS.
        .macOS(.v13)
    ],
    products: [
        .library(name: "GatepostCore", targets: ["GatepostCore"])
    ],
    targets: [
        .target(name: "GatepostCore"),
        .testTarget(
            name: "GatepostCoreTests",
            dependencies: ["GatepostCore"],
            // Fixtures are copied verbatim so the .eml bytes reach tests
            // unmodified (SwiftPM would otherwise try to "process" resources).
            resources: [.copy("Fixtures")]
        )
    ]
)
