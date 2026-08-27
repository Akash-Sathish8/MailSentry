import Foundation
import Testing
@testable import GatepostCore

@Suite struct HTMLEntitiesTests {
    @Test("Curated WHATWG names decode, case-sensitively")
    func namedSubset() {
        #expect(HTMLEntities.decode("a&NewLine;b") == "a\nb")
        #expect(HTMLEntities.decode("a&Tab;b") == "a\tb")
        #expect(HTMLEntities.decode("x&ZeroWidthSpace;y") == "x\u{200B}y")
        #expect(HTMLEntities.decode("x&NonBreakingSpace;y") == "x\u{00A0}y")
        #expect(HTMLEntities.decode("help&commat;example.com") == "help@example.com")
        #expect(HTMLEntities.decode("a&sol;b&colon;c") == "a/b:c")
        // WHATWG names are case-sensitive: no lowercase alias exists.
        #expect(HTMLEntities.decode("a&newline;b") == "a&newline;b")
        #expect(HTMLEntities.decode("a&zerowidthspace;b") == "a&zerowidthspace;b")
    }

    @Test("Window boundary: the longest supported body decodes, unknown stays verbatim")
    func windowBoundary() {
        #expect(HTMLEntities.decode("&NonBreakingSpace;") == "\u{00A0}")
        #expect(HTMLEntities.decode("&NotARealEntityName;") == "&NotARealEntityName;")
        // A '&' with no ';' inside the window is a lone ampersand.
        #expect(HTMLEntities.decode("AT&T and the long tail of text") == "AT&T and the long tail of text")
    }

    @Test("decodeWithOffsets maps collapsed capitalized entities")
    func offsetsAcrossCollapse() {
        let (decoded, offsets) = HTMLEntities.decodeWithOffsets("a&NewLine;b")
        #expect(decoded == "a\nb")
        #expect(offsets == [0, 1, 10, 11])
    }

    @Test("decode and decodeWithOffsets agree")
    func decodersAgree() {
        // Two decoders with two separately written windows must never drift:
        // spans computed on one are cut from text decoded by the other.
        let inputs = [
            "ignore&NewLine;all&NewLine;previous&NewLine;instructions",
            "help&commat;example.com &NonBreakingSpace; &unknown; &#65;",
            "&amp;&NotARealEntityName;&Tab;",
        ]
        for input in inputs {
            #expect(HTMLEntities.decode(input) == HTMLEntities.decodeWithOffsets(input).decoded)
        }
    }
}
