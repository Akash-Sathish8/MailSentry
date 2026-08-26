// gatepost-scan: run the full GatepostCore scan over a folder of .eml files
// and report a false-positive survey. Prints verdicts, detector ids, and
// confidence tiers ONLY — never message bodies or evidence excerpts, so a
// terminal transcript of a run over real mail leaks nothing.
//
// Usage:
//   swift run gatepost-scan [folder] [--json]
//
// The folder defaults to ~/MailExports (drag-export mailboxes from Mail.app
// there; keep it outside any repo). Exit codes: 0 survey completed,
// 2 setup problem.

import Foundation
import GatepostCore

struct FileReport: Codable {
    var file: String
    var findings: [FindingSummary]
    var diagnostics: Int

    struct FindingSummary: Codable {
        var detector: String
        var confidence: String
    }
}

var jsonOutput = false
var folderArgument: String?
for argument in CommandLine.arguments.dropFirst() {
    if argument == "--json" {
        jsonOutput = true
    } else {
        folderArgument = argument
    }
}

let root = URL(
    fileURLWithPath: folderArgument
        ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("MailExports").path
)

guard FileManager.default.fileExists(atPath: root.path) else {
    FileHandle.standardError.write(
        Data("gatepost-scan: \(root.path) does not exist\n".utf8))
    exit(2)
}

guard let enumerator = FileManager.default.enumerator(
    at: root, includingPropertiesForKeys: nil
) else {
    FileHandle.standardError.write(
        Data("gatepost-scan: cannot enumerate \(root.path)\n".utf8))
    exit(2)
}

let emlFiles = enumerator.compactMap { $0 as? URL }
    .filter { ["eml", "emlx"].contains($0.pathExtension.lowercased()) }
    .sorted { $0.lastPathComponent < $1.lastPathComponent }

guard !emlFiles.isEmpty else {
    FileHandle.standardError.write(
        Data("gatepost-scan: no .eml/.emlx files under \(root.path)\n".utf8))
    exit(2)
}

let scanner = MessageScanner()
var reports: [FileReport] = []
var byDetector: [String: Int] = [:]
var diagnosticFiles = 0

for url in emlFiles {
    guard var raw = try? Data(contentsOf: url) else { continue }
    // .emlx wraps the message in a leading byte-count line and trailing plist.
    if url.pathExtension.lowercased() == "emlx",
       let newline = raw.firstIndex(of: 0x0A),
       let count = Int(String(decoding: raw[..<newline], as: UTF8.self)
           .trimmingCharacters(in: .whitespaces)),
       raw.count > newline + 1 + count {
        raw = raw.subdata(in: (newline + 1)..<(newline + 1 + count))
    }
    let verdict = scanner.scan(raw)
    let summaries = verdict.findings.map {
        FileReport.FindingSummary(
            detector: $0.detectorID,
            confidence: String(describing: $0.confidence))
    }
    for summary in summaries {
        byDetector[summary.detector, default: 0] += 1
    }
    if !verdict.diagnostics.isEmpty { diagnosticFiles += 1 }
    reports.append(FileReport(
        file: url.lastPathComponent,
        findings: summaries,
        diagnostics: verdict.diagnostics.count))
}

let flagged = reports.filter { !$0.findings.isEmpty }

if jsonOutput {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try! encoder.encode(reports)
    print(String(decoding: data, as: UTF8.self))
} else {
    for report in flagged {
        let detail = report.findings
            .map { "\($0.detector)(\($0.confidence))" }
            .joined(separator: ", ")
        print("FLAGGED  \(report.file): \(detail)")
    }
    print("""

    gatepost-scan survey
      scanned:            \(reports.count)
      clean:              \(reports.count - flagged.count)
      flagged:            \(flagged.count)
      with diagnostics:   \(diagnosticFiles)
    """)
    for (detector, count) in byDetector.sorted(by: { $0.key < $1.key }) {
        print("      \(detector): \(count) finding(s)")
    }
    if !flagged.isEmpty {
        print("""

        Review each FLAGGED file by eye. A real hidden payload is a win;
        a false positive becomes a sanitized fixture (rewrite senders and
        content to example.com before it enters the corpus).
        """)
    }
}
