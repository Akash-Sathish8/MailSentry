import Foundation

/// Bulk/marketing mail hides content as a design idiom — responsive layout
/// variants, template comments, tiny-font labels. Live inbox survey
/// (2026-08-27): every remaining hidden-text false positive carried bulk
/// headers (LinkedIn, CAVA, Panera, Dave's). Targeted injection, by contrast,
/// rides personal-looking mail.
///
/// Detectors use this to suppress NON-DIRECTED findings only: model-directed
/// language fires everywhere, at high confidence, bulk or not — an attacker
/// adding List-Unsubscribe buys nothing.
enum BulkMailIdiom {
    static func matches(_ headers: [MIMEPart.Header]) -> Bool {
        for header in headers {
            switch header.name.lowercased() {
            case "list-unsubscribe", "list-id":
                return true
            case "precedence":
                if header.value.lowercased().contains("bulk") { return true }
            default:
                continue
            }
        }
        return false
    }
}
