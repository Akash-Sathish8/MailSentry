import Foundation

/// The HTML-side detectors all need the same judgment: of the characters in a
/// candidate region, how many would a reader actually perceive? Invisible code
/// points, NBSP padding, and whitespace are layout material, not content — a
/// region made only of them is spacing, and thresholds ("substantive",
/// "instruction-length", "beyond descriptive length") must count what remains.
enum SignificantText {
    /// A scalar a reader perceives as content: not invisible, not NBSP, not
    /// whitespace.
    static func isSignificant(_ scalar: Unicode.Scalar) -> Bool {
        !InvisibleCharacters.isInvisible(scalar)
            && scalar.value != 0xA0
            && !CharacterSet.whitespacesAndNewlines.contains(scalar)
    }

    /// Scalars left after dropping invisibles, NBSP, and whitespace.
    static func scalars(in text: String) -> [Unicode.Scalar] {
        text.unicodeScalars.filter(isSignificant)
    }

    static func string(in text: String) -> String {
        String(String.UnicodeScalarView(scalars(in: text)))
    }

    static func count(in text: String) -> Int {
        scalars(in: text).count
    }
}
