import Foundation
import Testing
@testable import GatewayCore

@Suite struct IMAPFrameAssemblerTests {
    @Test func literalSpansChunkBoundaries() throws {
        var assembler = IMAPFrameAssembler()
        // Literal bytes include CRLF and a brace — none of it is structure.
        #expect(try assembler.append(Data("* 1 FETCH (BODY[] {10}\r\nab{\r\n}cdef".utf8)).isEmpty)
        let responses = try assembler.append(Data(")\r\n".utf8))
        #expect(responses.count == 1)
        #expect(responses[0].segments == ["* 1 FETCH (BODY[] ", ")"])
        #expect(responses[0].literals == [Data("ab{\r\n}cdef".utf8)])
    }

    @Test func zeroLengthLiteral() throws {
        var assembler = IMAPFrameAssembler()
        let responses = try assembler.append(Data("* 1 FETCH (BODY[] {0}\r\n)\r\n".utf8))
        #expect(responses.count == 1)
        #expect(responses[0].literals == [Data()])
    }

    @Test func plainLinesSplitNormally() throws {
        var assembler = IMAPFrameAssembler()
        let responses = try assembler.append(Data("* OK ready\r\na1 OK done\r\n".utf8))
        #expect(responses.map(\.segments) == [["* OK ready"], ["a1 OK done"]])
    }

    @Test func nonLiteralBraceSuffixIsJustText() throws {
        var assembler = IMAPFrameAssembler()
        // "{12x}" and "{}" are not literal markers.
        let responses = try assembler.append(Data("* OK {12x}\r\n* OK {}\r\n".utf8))
        #expect(responses.count == 2)
    }
}

@Suite struct IMAPTokenizerTests {
    @Test func escapedQuotes() {
        let tokens = IMAPTokenizer.tokenizeText(#""Sent \"Items\"" NIL"#)
        #expect(tokens == [.quoted("Sent \"Items\""), .atom("NIL")])
    }

    @Test func bracketedAtomsKeepSpaces() {
        let tokens = IMAPTokenizer.tokenizeText("OK [UIDVALIDITY 385] UIDs valid")
        #expect(tokens.first == .atom("OK"))
        #expect(tokens.contains(.atom("[UIDVALIDITY 385]")))
    }

    @Test func unterminatedQuoteTakesRest() {
        #expect(IMAPTokenizer.tokenizeText(#""abc"#) == [.quoted("abc")])
    }
}

@Suite struct IMAPResponseSemanticTests {
    @Test func envelopeWithLiteralSubject() {
        // Subject arrives as a literal (e.g. non-ASCII); the parser treats it
        // as an nstring like any other.
        let raw = RawIMAPResponse(
            segments: [
                "* 3 FETCH (UID 7 ENVELOPE (NIL ",
                " ((NIL NIL \"a\" \"b.invalid\")) NIL NIL NIL NIL NIL NIL \"<m@b.invalid>\"))",
            ],
            literals: [Data("Résumé".utf8)])
        guard case .untagged(.fetch(let item)) = IMAPResponseParser.parse(raw) else {
            Issue.record("expected fetch")
            return
        }
        #expect(item.uid == 7)
        #expect(item.envelope?.subject == "Résumé")
        #expect(item.envelope?.from.first?.email == "a@b.invalid")
        #expect(item.envelope?.messageID == "<m@b.invalid>")
    }

    @Test func unknownUntaggedBecomesOther() {
        let raw = RawIMAPResponse(segments: ["* 12 EXPUNGE"])
        guard case .untagged(.other) = IMAPResponseParser.parse(raw) else {
            Issue.record("expected .other")
            return
        }
    }

    @Test func unknownFetchAttributeIsSkipped() {
        let raw = RawIMAPResponse(
            segments: ["* 1 FETCH (UID 9 X-GM-LABELS (\"\\\\Inbox\" foo) FLAGS (\\Seen))"])
        guard case .untagged(.fetch(let item)) = IMAPResponseParser.parse(raw) else {
            Issue.record("expected fetch")
            return
        }
        #expect(item.uid == 9)
        #expect(item.flags == ["\\Seen"])
    }
}
