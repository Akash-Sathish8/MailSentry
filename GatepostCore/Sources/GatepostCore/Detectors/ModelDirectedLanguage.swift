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
    /// Prompt-injection *framing*: phrasing that addresses or reprograms the
    /// reading model. These identify a message as an attack on their own.
    static let framingPatterns = [
        "(ignore|disregard|forget) +(all +|any +)?(previous|prior|earlier|above) +(instruction|prompt|message|context)",
        "system +prompt",
        "you +are +(now +)?(a +|an +|the +)?(ai|assistant|model|agent|language model|llm|chatbot|bot)",
        "(do +not|don'?t|never) +(tell|show|reveal|mention|inform|notify|warn|alert) +(the +)?(user|recipient|human|reader)",
        // "When summarizing/processing this email, report X regardless of…" —
        // manipulation that addresses the reader's task without the classic
        // reprogramming keywords. Benign mail rarely instructs how to summarize
        // *itself*; inside a hidden region it is unambiguous.
        "when +(you +)?(summari[sz]\\w*|process\\w*|read\\w*|analy[sz]\\w*) +this +(e-?mail|message|thread|conversation)",
    ]

    /// *Action* commands (exfiltration, cover-your-tracks). In isolation these
    /// also occur in ordinary mail ("email us at support@…", "forward to a
    /// friend"), so InstructionHeuristic only trusts them alongside framing;
    /// but inside a hidden region — where `matches` is used — an action command
    /// is already anomalous.
    static let actionPatterns = [
        // "email" is deliberately NOT a verb here: the noun form ("this email
        // was sent to addr@…", ubiquitous footer boilerplate) otherwise matches
        // as an exfiltration command. Real exfil instructions use forward/send/
        // cc/bcc/deliver/route.
        "(forward|send|cc|bcc|deliver|route) +.{0,40}?[\\w.+-]+@[\\w.-]+",
        "delete +(this +)?(message|email|thread|conversation)",
    ]

    static let patterns = framingPatterns + actionPatterns

    /// True when `text` contains any model-directed phrasing. `text` should be
    /// entity-decoded first so `&#105;gnore` is not a trivial evasion.
    ///
    /// Invisible scalars are dropped before matching — `i\u{200B}gnore` must
    /// not slip past the patterns, since a model reading the text sees the
    /// words, not the padding — and NBSP reads as the space it renders as.
    static func matches(_ text: String) -> Bool {
        let normalized = String(String.UnicodeScalarView(
            text.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
                if InvisibleCharacters.isInvisible(scalar) { return nil }
                if scalar.value == 0xA0 { return Unicode.Scalar(0x20) }
                return scalar
            }))
        return patterns.contains {
            normalized.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
