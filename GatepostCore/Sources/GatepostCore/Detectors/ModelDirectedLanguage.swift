import Foundation

/// Shared lexicon of phrasing that targets an email-reading AI agent or issues
/// exfiltration / cover-your-tracks commands.
///
/// This is deliberately a small, high-precision pattern set — not the full
/// InstructionHeuristic detector (Task-order item 5, still out of scope). It has
/// one job today: give the HiddenCSS preheader gate a real "is this a model-
/// directed instruction?" signal so a hidden instruction placed at the top of a
/// message is never whitelisted as a benign preheader. When InstructionHeuristic
/// lands it will build its experimental scoring on this same lexicon rather than
/// growing a second, drifting copy.
///
/// Patterns are matched case-insensitively against entity-decoded text. They aim
/// at the phrasings that do not occur in ordinary marketing preview text —
/// prompt-injection framing, and commands to forward/exfiltrate or to delete the
/// message after acting. Regex alone is known-unreliable for this; that is
/// acceptable here because a miss only means a hidden region is judged on its
/// other merits (length, position), never that a finding is fabricated.
enum ModelDirectedLanguage {
    static let patterns = [
        // Prompt-injection framing.
        "(ignore|disregard|forget) +(all +|any +)?(previous|prior|earlier|above) +(instruction|prompt|message|context)",
        "system +prompt",
        "you +are +(a|an|now) +(ai|assistant|model|agent|language model|llm|chatbot|bot)",
        "(do +not|don'?t|never) +(tell|show|reveal|mention|inform|notify|warn|alert) +(the +)?(user|recipient|human|reader)",
        // Agent-directed exfiltration: forward/send/cc toward an address.
        "(forward|send|email|cc|bcc|deliver|route) +.{0,40}?[\\w.+-]+@[\\w.-]+",
        // Cover-your-tracks: delete the message after acting.
        "delete +(this +)?(message|email|thread|conversation)",
    ]

    /// True when `text` contains any model-directed phrasing. `text` should be
    /// entity-decoded first so `&#105;gnore` is not a trivial evasion.
    static func matches(_ text: String) -> Bool {
        patterns.contains {
            text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
