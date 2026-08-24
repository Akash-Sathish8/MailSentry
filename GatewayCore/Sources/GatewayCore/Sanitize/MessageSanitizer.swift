import Foundation
import GatepostCore

public struct AttachmentInfo: Sendable, Equatable {
    public var name: String?
    public var mediaType: String?
    public var sizeBytes: Int
}

/// What an agent is allowed to see of one message.
public struct SanitizedContent: Sendable, Equatable {
    public enum Tier: String, Sendable {
        case clean
        case suspect
        case flagged
    }

    public var tier: Tier
    /// Visible text only. nil when the message is not analyzable (fail
    /// closed: an unparseable message never reaches an agent).
    public var bodyText: String?
    /// Detector ids whose findings were redacted out of the body.
    public var removedContent: [String]
    public var attachments: [AttachmentInfo]
    public var notAnalyzable: Bool
    public var subject: String?
    public var from: String?
}

/// Raw bytes → GatepostCore scan → agent-safe rendering. The gateway always
/// runs the full detector set: per-detector settings govern the Mail
/// extension's flagging, not what agents are protected from.
public struct MessageSanitizer: Sendable {
    public init() {}

    public func sanitize(raw: Data) -> (content: SanitizedContent, verdict: Verdict, parsed: ParsedMessage) {
        let parsed = MIMEParser().parse(raw)
        let verdict = MessageScanner().scan(parsed: parsed)

        let tier: SanitizedContent.Tier
        switch verdict.recommendedAction {
        case .none: tier = .clean
        case .markSuspicious: tier = .suspect
        case .markDangerous: tier = .flagged
        }

        var content = SanitizedContent(
            tier: tier,
            bodyText: nil,
            removedContent: Array(Set(verdict.findings.map(\.detectorID))).sorted(),
            attachments: attachments(in: parsed.root),
            notAnalyzable: false,
            subject: parsed.root.decodedHeaderValue(named: "Subject"),
            from: parsed.root.decodedHeaderValue(named: "From"))

        let leaves = parsed.textLeaves().filter { $0.part.decodedText != nil }
        guard let chosen = leaves.first(where: { $0.part.contentType?.subtype != "html" })
            ?? leaves.first
        else {
            // No decodable text at all. With parser diagnostics this is a
            // malformed message and it is withheld outright.
            content.notAnalyzable = !parsed.diagnostics.isEmpty
            return (content, verdict, parsed)
        }

        let text = chosen.part.decodedText ?? ""
        let isHTML = chosen.part.contentType?.subtype == "html"

        var redactions = verdict.findings
            .filter { $0.span.partPath == chosen.path }
            .map { VisibleText.Redaction(range: $0.span.start..<$0.span.end, label: $0.detectorID) }
        if isHTML {
            // Benign hidden regions (newsletter preheaders) are omitted the
            // way a human reader never sees them — silently, no placeholder.
            let benign = HiddenCSSDetector().analyze(parsed).benignHiddenSpans
                .filter { $0.partPath == chosen.path }
            redactions += benign.map { VisibleText.Redaction(range: $0.start..<$0.end, label: nil) }
        }

        content.bodyText = isHTML
            ? VisibleText.render(html: text, redactions: redactions)
            : VisibleText.render(plain: text, redactions: redactions)
        return (content, verdict, parsed)
    }

    private func attachments(in part: MIMEPart) -> [AttachmentInfo] {
        var result: [AttachmentInfo] = []
        if part.isOpaque {
            var name = part.contentType?.parameters["name"]
            if name == nil, let disposition = part.firstHeaderValue(named: "Content-Disposition"),
               let range = disposition.range(of: "filename=") {
                name = disposition[range.upperBound...]
                    .split(separator: ";").first.map {
                        $0.trimmingCharacters(in: CharacterSet(charactersIn: "\" "))
                    }
            }
            result.append(
                AttachmentInfo(
                    name: name, mediaType: part.contentType?.mediaType,
                    sizeBytes: part.rawBody.count))
        }
        for child in part.children {
            result.append(contentsOf: attachments(in: child))
        }
        return result
    }
}
