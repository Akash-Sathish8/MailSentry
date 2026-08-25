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
        return nil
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
