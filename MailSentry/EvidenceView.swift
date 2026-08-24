import GatepostCore
import SwiftUI

/// The product's demo view: what was hidden, made visible, with the detector
/// and confidence explained in plain language. Clarity beats polish here.
struct EvidenceView: View {
    let record: FindingRecord

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header

                ForEach(Array(record.findings.enumerated()), id: \.offset) { index, finding in
                    FindingEvidenceSection(finding: finding, index: index + 1, total: record.findings.count)
                }

                if let raw = record.rawExcerpt {
                    DisclosureGroup("Raw MIME excerpt") {
                        ExcerptText(excerpt: raw)
                    }
                    .accessibilityLabel("Raw MIME excerpt, expandable")
                }

                LabeledContent("Message fingerprint") {
                    Text(String(record.messageFingerprint.prefix(16)) + "…")
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
                .accessibilityLabel("Message fingerprint \(record.messageFingerprint.prefix(16))")

                LabeledContent("Detected by") {
                    Text(record.source == .gateway ? "Agent gateway" : "Mail extension")
                }
                .accessibilityLabel(
                    "Detected by \(record.source == .gateway ? "the agent gateway" : "the Mail extension")")

                LabeledContent("Scanned") {
                    Text(record.scannedAt, format: .dateTime)
                }
            }
            .padding()
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(record.subject ?? "Finding")
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(record.subject ?? "(no subject)")
                .font(.title2.bold())
            if let sender = record.sender {
                Text("From: \(sender)")
                    .foregroundStyle(.secondary)
            }
            if let messageID = record.messageIDHeader {
                Text("Message-ID: \(messageID)")
                    .font(.caption.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

struct FindingEvidenceSection: View {
    let finding: Finding
    let index: Int
    let total: Int

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(DetectorDisplay.name(for: finding.detectorID))
                        .font(.headline)
                    Spacer()
                    ConfidenceBadge(confidence: finding.confidence)
                }

                Text(DetectorDisplay.explanation(for: finding.confidence))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Text(finding.summary)
                    .font(.callout)

                if let excerpt = finding.evidenceExcerpt {
                    ExcerptText(excerpt: excerpt)
                }

                Text("Location: part \(finding.span.partPath.isEmpty ? "root" : finding.span.partPath.map(String.init).joined(separator: ".")), characters \(finding.span.start)–\(finding.span.end)")
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            .padding(4)
        } label: {
            if total > 1 {
                Text("Finding \(index) of \(total)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            "Finding \(index) of \(total): \(DetectorDisplay.name(for: finding.detectorID)), \(finding.confidence.rawValue) confidence. \(finding.summary)"
        )
    }
}

struct ConfidenceBadge: View {
    let confidence: Confidence

    private var color: Color {
        switch confidence {
        case .high: return .red
        case .medium: return .orange
        case .experimental: return .gray
        }
    }

    var body: some View {
        Text(confidence.rawValue.capitalized)
            .font(.caption.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
            .accessibilityLabel("\(confidence.rawValue) confidence")
    }
}

/// Renders a sanitized excerpt with the `⟨…⟩` hidden-content tokens visually
/// distinct, and spells them out for VoiceOver instead of leaving silence.
struct ExcerptText: View {
    let excerpt: String

    var body: some View {
        Text(highlighted)
            .font(.body.monospaced())
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            .accessibilityLabel(spokenForm)
    }

    private var highlighted: AttributedString {
        var result = AttributedString()
        var rest = Substring(excerpt)
        while let open = rest.firstIndex(of: "⟨") {
            result += AttributedString(String(rest[..<open]))
            rest = rest[open...]
            let close = rest.firstIndex(of: "⟩").map { rest.index(after: $0) } ?? rest.endIndex
            var token = AttributedString(String(rest[..<close]))
            token.backgroundColor = .yellow.opacity(0.35)
            token.foregroundColor = .primary
            result += token
            rest = rest[close...]
        }
        result += AttributedString(String(rest))
        return result
    }

    private var spokenForm: String {
        excerpt
            .replacingOccurrences(of: "⟨", with: ", hidden ")
            .replacingOccurrences(of: "⟩", with: ", ")
            .replacingOccurrences(of: "×", with: " repeated ")
    }
}
