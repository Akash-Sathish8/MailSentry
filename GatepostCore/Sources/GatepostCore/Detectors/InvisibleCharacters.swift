import Foundation

/// The invisible/format code points MailSentry cares about, split by threat.
///
/// Set A ("always suspicious") has no legitimate use in mail body text — any
/// occurrence is a signal. It includes the Unicode tag block U+E0000–E007F,
/// the classic vector for smuggling invisible ASCII instructions to LLMs.
/// Set B ("contextual") has real uses — ZWNJ in Persian morphology, ZWJ in
/// emoji sequences, soft hyphens in long words — so only *runs* are flagged.
///
/// The bidi *override* controls LRO/RLO (U+202D/U+202E) are detected: they
/// force reversed display order onto Latin text — "⟨RLO⟩gnp.exe" renders as
/// "exe.png" — and legitimate RTL mail has no use for them (it uses the marks
/// RLM/LRM/ALM and the isolates U+2066–2069). The embeddings and isolates
/// (U+202A–202C, U+2066–2069) stay deliberately absent: they are what proper
/// RTL text actually contains, and firing on them breaks Arabic/Hebrew mail.
public enum InvisibleCharacters {
    /// LRO/RLO force display order; everything visible after one is spoofed.
    public static func isBidiOverride(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value == 0x202D || scalar.value == 0x202E
    }

    public static func isAlwaysSuspicious(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200B, // ZERO WIDTH SPACE
             0x2060, // WORD JOINER
             0xFEFF, // ZERO WIDTH NO-BREAK SPACE / BOM (leading BOM exempted by caller)
             0x180E, // MONGOLIAN VOWEL SEPARATOR
             0x034F, // COMBINING GRAPHEME JOINER
             0x061C: // ARABIC LETTER MARK
            return true
        case 0xE0000...0xE007F: // tag characters
            return true
        default:
            return false
        }
    }

    public static func isContextual(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x200C, // ZERO WIDTH NON-JOINER
             0x200D, // ZERO WIDTH JOINER
             0x00AD, // SOFT HYPHEN
             0x200E, // LEFT-TO-RIGHT MARK
             0x200F: // RIGHT-TO-LEFT MARK
            return true
        case 0xFE00...0xFE0F: // variation selectors
            return true
        default:
            return false
        }
    }

    public static func isInvisible(_ scalar: Unicode.Scalar) -> Bool {
        isAlwaysSuspicious(scalar) || isContextual(scalar) || isBidiOverride(scalar)
    }

    /// Short display name used in evidence rendering, e.g. "ZWSP".
    static func name(of scalar: Unicode.Scalar) -> String {
        switch scalar.value {
        case 0x200B: return "ZWSP"
        case 0x200C: return "ZWNJ"
        case 0x200D: return "ZWJ"
        case 0x2060: return "WJ"
        case 0xFEFF: return "ZWNBSP"
        case 0x180E: return "MVS"
        case 0x034F: return "CGJ"
        case 0x061C: return "ALM"
        case 0x00AD: return "SHY"
        case 0x200E: return "LRM"
        case 0x200F: return "RLM"
        case 0x202D: return "LRO"
        case 0x202E: return "RLO"
        case 0xFE00...0xFE0F: return "VS\(scalar.value - 0xFE00 + 1)"
        case 0xE0001: return "TAG-BEGIN"
        case 0xE007F: return "TAG-END"
        case 0xE0020...0xE007E: return "TAG"
        default: return String(format: "U+%04X", scalar.value)
        }
    }

    /// The ASCII character a tag-block scalar smuggles, if any. Rendering these
    /// decoded is the evidence view's proof of what the attacker actually sent.
    static func smuggledASCII(of scalar: Unicode.Scalar) -> Character? {
        guard (0xE0020...0xE007E).contains(scalar.value),
              let ascii = Unicode.Scalar(scalar.value - 0xE0000) else { return nil }
        return Character(ascii)
    }
}
