import Foundation

/// Inline-style hiding classification — the spec's closed list, nothing more.
/// No cascade, no shorthand expansion, no inheritance: a hiding declaration on
/// an element hides its subtree, full stop.
enum InlineCSS {
    enum HidingReason: String, Sendable {
        case displayNone = "display:none"
        case visibilityHidden = "visibility:hidden"
        case opacityZero = "opacity:0"
        case fontSizeZero = "tiny font-size"
        case offScreen = "off-screen positioning"
        case zeroSize = "zero-sized container"
        case clipped = "clipped to zero area"
        case scaledToZero = "transform: scale(0)"
    }

    /// Lowercased key/value pairs with `!important` stripped. CSS comments
    /// are replaced with a space first — a comment is whitespace to a
    /// renderer, so `/**/display:none` hides but `dis/**/play:none` does not
    /// — and this classifier must agree in both directions.
    static func declarations(_ style: String) -> [String: String] {
        var out: [String: String] = [:]
        var stripped = style
        while let open = stripped.range(of: "/*"),
              let close = stripped.range(of: "*/", range: open.upperBound..<stripped.endIndex) {
            stripped.replaceSubrange(open.lowerBound..<close.upperBound, with: " ")
        }
        // An unterminated comment swallows the rest of the style, per CSS.
        if let open = stripped.range(of: "/*") {
            stripped.removeSubrange(open.lowerBound...)
        }
        for segment in stripped.split(separator: ";") {
            guard let colon = segment.firstIndex(of: ":") else { continue }
            let key = segment[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            var value = segment[segment.index(after: colon)...]
                .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            value = value.replacingOccurrences(of: "!important", with: "")
                .trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty, !value.isEmpty else { continue }
            out[key] = value
        }
        return out
    }

    static func hidingReason(style: String) -> HidingReason? {
        hidingReason(declarations: declarations(style))
    }

    static func hidingReason(declarations d: [String: String]) -> HidingReason? {
        if d["display"] == "none" { return .displayNone }
        if d["visibility"] == "hidden" { return .visibilityHidden }
        if let opacity = d["opacity"], let n = leadingNumber(opacity), n <= 0 { return .opacityZero }
        if let fontSize = d["font-size"], isTinyLength(fontSize) { return .fontSizeZero }

        if let position = d["position"], position == "absolute" || position == "fixed" {
            for edge in ["left", "top", "right", "bottom"] {
                if let v = d[edge], let n = leadingNumber(v), n <= -200 { return .offScreen }
            }
        }
        for property in ["text-indent", "margin-left"] {
            if let v = d[property], let n = leadingNumber(v), n <= -999 { return .offScreen }
        }

        let overflowHidden = d["overflow"] == "hidden"
        if overflowHidden {
            if let v = d["max-height"], let n = leadingNumber(v), n <= 0 { return .zeroSize }
            let widthTiny = isTinyLength(d["width"] ?? "") || isTinyLength(d["max-width"] ?? "")
            let heightTiny = isTinyLength(d["height"] ?? "") || isTinyLength(d["max-height"] ?? "")
            if widthTiny && heightTiny { return .zeroSize }
        }

        // A zero-area clip is structural invisibility, same as zero-size.
        // `clip` only applies to absolutely positioned elements — the sr-only
        // accessibility idiom pairs exactly these, and the preheader/fragment
        // classification absorbs it downstream, as it already does for the
        // 1px-box variant.
        if let clip = d["clip"], clip.hasPrefix("rect("),
           let position = d["position"], position == "absolute" || position == "fixed",
           rectComponentsAllTiny(clip) {
            return .clipped
        }
        if let clipPath = d["clip-path"], clipPathRemovesBox(clipPath) { return .clipped }
        if let transform = d["transform"], scaleCollapses(transform) { return .scaledToZero }
        if let font = d["font"], fontShorthandSizeTiny(font) { return .fontSizeZero }
        return nil
    }

    /// clip: rect(top, right, bottom, left) — comma or space separated. All
    /// four components tiny (0 / ≤1px) is a zero-area box; any `auto` or
    /// larger length leaves visible area and does not hide.
    private static func rectComponentsAllTiny(_ value: String) -> Bool {
        guard let open = value.firstIndex(of: "("),
              let close = value.lastIndex(of: ")"), open < close else { return false }
        let components = value[value.index(after: open)..<close]
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
        guard components.count == 4 else { return false }
        return components.allSatisfy { isTinyLength(String($0)) }
    }

    /// clip-path values that remove the whole box: a zero-radius circle, or
    /// inset() whose opposite edges sum to ≥100%. inset(50%) hides; inset(50%
    /// 0 0 0) clips only the top half and stays visible — the leading number
    /// alone is not the answer. Percent units only: pixel insets can hide
    /// too, but only relative to a box size this classifier cannot know.
    private static func clipPathRemovesBox(_ value: String) -> Bool {
        if value.hasPrefix("circle("),
           let radius = leadingNumber(String(value.dropFirst("circle(".count))), radius <= 0 {
            return true
        }
        guard value.hasPrefix("inset("),
              let open = value.firstIndex(of: "("),
              let close = value.lastIndex(of: ")"), open < close else { return false }
        var tokens: [Substring] = []
        for token in value[value.index(after: open)..<close].split(whereSeparator: \.isWhitespace) {
            if token == "round" { break } // corner radii follow
            tokens.append(token)
        }
        guard (1...4).contains(tokens.count) else { return false }
        // A zero is a zero in every unit (and CSS allows it unitless); any
        // other value must be a percentage to be comparable.
        let values = tokens.compactMap { token -> Double? in
            guard let n = leadingNumber(String(token)) else { return nil }
            if n == 0 { return 0 }
            return token.hasSuffix("%") ? n : nil
        }
        guard values.count == tokens.count else { return false }
        let (top, right, bottom, left): (Double, Double, Double, Double)
        switch values.count {
        case 1: (top, right, bottom, left) = (values[0], values[0], values[0], values[0])
        case 2: (top, right, bottom, left) = (values[0], values[1], values[0], values[1])
        case 3: (top, right, bottom, left) = (values[0], values[1], values[2], values[1])
        default: (top, right, bottom, left) = (values[0], values[1], values[2], values[3])
        }
        return top + bottom >= 100 || left + right >= 100
    }

    /// transform: scale(0…) / scaleX(0) / scaleY(0) — a zero first factor
    /// collapses the box. Nonzero scales and other transform functions render.
    /// (scale(1, 0) collapses too; first-argument-only keeps the closed-list
    /// spirit, and no real hider writes it that way when scale(0) is shorter.)
    private static func scaleCollapses(_ value: String) -> Bool {
        for function in ["scale(", "scalex(", "scaley("] {
            guard let range = value.range(of: function) else { continue }
            if let n = leadingNumber(String(value[range.upperBound...])), n == 0 { return true }
        }
        return false
    }

    /// font shorthand: a size token with a tiny pre-slash length ("font: 0/0
    /// a", "font: small-caps 0.5px/1 serif"). Keyword tokens and numeric
    /// weights (400) have no tiny length and never match; line-height after
    /// the slash is ignored — glyphs overflow a collapsed line box, so only
    /// the size hides.
    private static func fontShorthandSizeTiny(_ value: String) -> Bool {
        for token in value.split(whereSeparator: \.isWhitespace) {
            if let sizePart = token.split(separator: "/", maxSplits: 1).first,
               isTinyLength(String(sizePart)) {
                return true
            }
        }
        return false
    }

    /// ≤ 1px, or exactly zero in any unit ("0", "0px", "0em", "0pt", "0.5px").
    private static func isTinyLength(_ value: String) -> Bool {
        guard let n = leadingNumber(value) else { return false }
        if n == 0 { return true }
        return value.hasSuffix("px") && n <= 1
    }

    static func leadingNumber(_ value: String) -> Double? {
        var numeric = ""
        for ch in value.trimmingCharacters(in: .whitespaces) {
            if ch.isNumber || ch == "-" || ch == "+" || ch == "." {
                numeric.append(ch)
            } else {
                break
            }
        }
        return Double(numeric)
    }
}

/// Hiding selectors extracted from `<style>` blocks — simple selectors only
/// (`.class`, `#id`, `tag`); anything with combinators, pseudo-classes, or
/// attribute syntax is skipped, as are all @-rules. That is the whole spec:
/// no cascade evaluation.
struct StyleSheetHiders {
    var classes: Set<String> = []
    var ids: Set<String> = []
    var tags: Set<String> = []

    var isEmpty: Bool { classes.isEmpty && ids.isEmpty && tags.isEmpty }

    static func parse(_ css: String) -> StyleSheetHiders {
        var hiders = StyleSheetHiders()
        // Strip /* comments */ first so they can't hide braces.
        var stripped = ""
        var rest = Substring(css)
        while let open = rest.range(of: "/*") {
            stripped += rest[..<open.lowerBound]
            if let close = rest.range(of: "*/", range: open.upperBound..<rest.endIndex) {
                rest = rest[close.upperBound...]
            } else {
                rest = ""
            }
        }
        stripped += rest

        for block in stripped.split(separator: "}") {
            guard let brace = block.firstIndex(of: "{") else { continue }
            let selectorList = block[..<brace]
            let body = String(block[block.index(after: brace)...])
            guard selectorList.first(where: { !$0.isWhitespace }) != "@" else { continue }
            guard InlineCSS.hidingReason(style: body) != nil else { continue }

            for rawSelector in selectorList.split(separator: ",") {
                let selector = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !selector.isEmpty else { continue }
                if selector.hasPrefix(".") {
                    let name = String(selector.dropFirst())
                    if isSimpleName(name) { hiders.classes.insert(name.lowercased()) }
                } else if selector.hasPrefix("#") {
                    let name = String(selector.dropFirst())
                    if isSimpleName(name) { hiders.ids.insert(name.lowercased()) }
                } else if isSimpleName(selector) {
                    hiders.tags.insert(selector.lowercased())
                }
            }
        }
        return hiders
    }

    private static func isSimpleName(_ s: String) -> Bool {
        !s.isEmpty && s.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
    }
}
