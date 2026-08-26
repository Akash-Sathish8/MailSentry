import Foundation
import Testing
import GatepostCore
@testable import GatewayCore

@Suite struct AddressAttributionTests {
    // MARK: - Canonical form

    @Test func canonicalLowercasesAndTrims() {
        #expect(AddressAttribution.canonical("  AKASH@Example.COM ") == "akash@example.com")
    }

    @Test func googlemailAliasesToGmail() {
        #expect(AddressAttribution.canonical("user@googlemail.com") == "user@gmail.com")
    }

    @Test func gmailDotsStrippedBeforePlusOnly() {
        #expect(AddressAttribution.canonical("u.se.r@gmail.com") == "user@gmail.com")
        #expect(AddressAttribution.canonical("u.ser+t.ag@gmail.com") == "user+t.ag@gmail.com")
    }

    @Test func plusTagNeverEqualsMain() {
        // This inequality IS the alias mechanism.
        #expect(
            AddressAttribution.canonical("user+tag@gmail.com")
                != AddressAttribution.canonical("user@gmail.com"))
    }

    @Test func dotsPreservedOnNonGmailDomains() {
        #expect(AddressAttribution.canonical("u.ser@example.com") == "u.ser@example.com")
    }

    // MARK: - Extraction

    @Test func extractsAngleBracketAndBareAddresses() {
        let value = "Ann Example <ann@example.com>, \"Smith, Bob\" <bob@example.com>, carol@example.com"
        #expect(
            AddressAttribution.addresses(inHeaderValue: value)
                == ["ann@example.com", "bob@example.com", "carol@example.com"])
    }

    @Test func malformedValuesExtractNothing() {
        #expect(AddressAttribution.addresses(inHeaderValue: "Undisclosed recipients:;").isEmpty)
        #expect(AddressAttribution.addresses(inHeaderValue: "Ann Example").isEmpty)
        #expect(AddressAttribution.addresses(inHeaderValue: "broken <no-at-sign>").isEmpty)
    }

    // MARK: - The rule

    private let attribution = AddressAttribution(
        mainAddress: "akash@example.com", aliases: ["akash+shop@example.com"])

    @Test func mainInToAttributes() {
        #expect(attribution.isAttributed(to: ["akash@example.com"], cc: [], deliveredTo: []))
        #expect(attribution.isAttributed(to: ["Akash@EXAMPLE.com"], cc: [], deliveredTo: []))
    }

    @Test func mainInCcOrDeliveredToAttributes() {
        #expect(attribution.isAttributed(to: ["list@example.com"], cc: ["akash@example.com"], deliveredTo: []))
        #expect(attribution.isAttributed(to: ["list@example.com"], cc: [], deliveredTo: ["akash@example.com"]))
    }

    @Test func aliasAndUnattributableStayPrivate() {
        #expect(!attribution.isAttributed(to: ["akash+shop@example.com"], cc: [], deliveredTo: []))
        // BCC shape: main appears nowhere.
        #expect(!attribution.isAttributed(to: ["someone@example.com"], cc: [], deliveredTo: []))
        #expect(!attribution.isAttributed(to: [], cc: [], deliveredTo: []))
    }

    @Test func gmailDotVariantAttributes() {
        let gmail = AddressAttribution(mainAddress: "some.mailbox.owner@gmail.com")
        #expect(gmail.isAttributed(to: ["somemailboxowner@gmail.com"], cc: [], deliveredTo: []))
        #expect(!gmail.isAttributed(to: ["somemailboxowner+news@gmail.com"], cc: [], deliveredTo: []))
    }

    @Test func matchedAliasLabelsKnownAliases() {
        #expect(
            attribution.matchedAlias(to: ["akash+shop@example.com"], cc: [], deliveredTo: [])
                == "akash+shop@example.com")
        #expect(
            attribution.matchedAlias(to: ["akash+unlisted@example.com"], cc: [], deliveredTo: [])
                == nil)
    }

    @Test func fullHeaderPathUsesToCcAndDeliveredTo() {
        let raw = Data("""
        Delivered-To: akash@example.com\r
        From: list@example.com\r
        To: list-members@example.com\r
        \r
        Body.\r
        """.utf8)
        let parsed = MIMEParser().parse(raw)
        #expect(attribution.isAttributed(headers: parsed.root.headers))

        let bccRaw = Data("From: a@example.com\r\nTo: someone@example.com\r\n\r\nBody.\r\n".utf8)
        #expect(!attribution.isAttributed(headers: MIMEParser().parse(bccRaw).root.headers))
    }

    // MARK: - Settings

    @Test func fromSettingsDefaultsToAccountAddress() {
        let settings = Settings(suiteName: "attr-test-\(UUID().uuidString)")
        let derived = AddressAttribution.fromSettings(settings, defaultMainAddress: "acct@example.com")
        #expect(derived.mainAddress == "acct@example.com")
        #expect(derived.aliases.isEmpty)

        settings.setMirrorMainAddress("real@example.com")
        settings.setMirrorAliases(["real+shop@example.com"])
        let overridden = AddressAttribution.fromSettings(settings, defaultMainAddress: "acct@example.com")
        #expect(overridden.mainAddress == "real@example.com")
        #expect(overridden.aliases == ["real+shop@example.com"])
    }
}
