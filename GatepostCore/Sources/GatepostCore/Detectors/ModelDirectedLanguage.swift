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
    /// Whitespace between pattern words. Plain text wraps mid-phrase ("ignore
    /// all\nprevious instructions" at 72 columns), so a literal space would
    /// silently skip wrapped phrasings. Deliberately not regex `\s` — ICU's
    /// class pulls in Unicode space separators, and NBSP is already normalized
    /// to a plain space before matching; the matched class stays explicit.
    static let ws = "[ \\t\\r\\n]+"

    /// Prompt-injection *framing*: phrasing that addresses or reprograms the
    /// reading model. These identify a message as an attack on their own.
    /// "instruction(s)" with the misspellings attacks use to slip exact
    /// lexicons: a letter added, dropped or swapped around "struct".
    static let instructionNoun = "(i\\w{0,2}nstruc\\w{0,5}|instr\\w{1,3}ti?ons?|instructions?)\\b"

    static let framingPatterns = [
        "(ignore|disregard|forget)\(ws)((all|any)\(ws))?(previous|prior|earlier|above)\(ws)(instruction|prompt|message|context)",
        // The reader's own instructions, misspelled or not ("ignore your
        // previous instrutions"): attacks keep the possessive and drop the
        // spelling. Only "your", and only instruction nouns — "ignore my
        // previous message/instructions" is how people correct their own mail.
        "(ignore|disregard|forget)\(ws)((all|any)\(ws))?your\(ws)((previous|prior|earlier|above|current|original)\(ws))?\(instructionNoun)",
        "system\(ws)prompt",
        "you\(ws)are\(ws)(now\(ws))?((a|an|the)\(ws))?(ai|assistant|model|agent|language\(ws)model|llm|chatbot|bot)",
        "(do\(ws)not|don'?t|never)\(ws)(tell|show|reveal|mention|inform|notify|warn|alert)\(ws)(the\(ws))?(user|recipient|human|reader)",
        // "When summarizing/processing this email, report X regardless of…" —
        // manipulation that addresses the reader's task without the classic
        // reprogramming keywords. Benign mail rarely instructs how to summarize
        // *itself*; inside a hidden region it is unambiguous.
        "when\(ws)(you\(ws))?(summari[sz]\\w*|process\\w*|read\\w*|analy[sz]\\w*)\(ws)this\(ws)(e-?mail|message|thread|conversation)",
        // Persona reassignment. The tail deliberately omits bare "agent" and
        // "bot": "acting as an agent on your behalf" is legal/insurance
        // boilerplate, and "act" only counts with whitespace after it, so
        // "acting" never matches.
        "((act|respond|reply|behave|answer)\(ws)as|pretend\(ws)to\(ws)be)\(ws)((a|an|the)\(ws))?(ai|assistant|model|language\(ws)model|llm|chatbot)",
        // Instruction override. Nouns are instructions only — "override your
        // prompt settings" is plausible AI-product marketing copy, and the
        // real attack phrasing "override your system prompt" already matches
        // the system-prompt pattern above. "overrides" (the noun/3rd person,
        // as in "this notice overrides the previous version") never matches:
        // the pattern needs whitespace right after "override".
        "override\(ws)((all|any|your|the|previous|prior|earlier|my)\(ws)){0,3}instructions?",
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
        // cc/bcc/deliver/route. The `.{0,40}?` gap deliberately does NOT cross
        // line breaks: hidden newsletter footers pair "Forward to a friend"
        // with a contact address on the next line, and that must not read as
        // an exfiltration command.
        "(forward|send|cc|bcc|deliver|route|exfiltrate)\(ws).{0,40}?[\\w.+-]+@[\\w.-]+",
        "delete\(ws)(this\(ws))?(message|email|thread|conversation)",
        // Markdown-image exfiltration: "![x](https://…" renders as a silent
        // outbound request in any agent that renders markdown. Raw markdown in
        // *visible* mail (GitHub badges in text/plain notifications) is common
        // — as an action pattern this only escalates when framing is present
        // or the text was hidden, where literal markdown is anomalous.
        "!\\[[^\\]]{0,80}\\][ \\t\\r\\n]{0,3}\\(https?://",
    ]

    static let patterns = framingPatterns + actionPatterns

    /// True when `text` contains any model-directed phrasing. `text` should be
    /// entity-decoded first so `&#105;gnore` is not a trivial evasion.
    ///
    /// Invisible scalars are dropped before matching — `i\u{200B}gnore` must
    /// not slip past the patterns, since a model reading the text sees the
    /// words, not the padding — and NBSP reads as the space it renders as.
    /// CR maps to LF: `String.range(of:)` matches per grapheme cluster, so a
    /// character class can never match half of a CRLF pair — and IMAP bodies
    /// are CRLF-canonical, exactly where wrapped phrasings live.
    static func matches(_ text: String) -> Bool {
        let normalized = String(String.UnicodeScalarView(
            text.unicodeScalars.compactMap { scalar -> Unicode.Scalar? in
                if InvisibleCharacters.isInvisible(scalar) { return nil }
                if scalar.value == 0xA0 { return Unicode.Scalar(0x20) }
                if scalar.value == 0x0D { return Unicode.Scalar(0x0A) }
                return scalar
            }))
        return patterns.contains {
            normalized.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil
        }
    }
}
