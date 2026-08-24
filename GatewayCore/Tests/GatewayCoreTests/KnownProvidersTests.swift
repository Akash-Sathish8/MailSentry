import Foundation
import Testing
@testable import GatewayCore

@Suite struct KnownProvidersTests {
    @Test func gmailPresetSupportsSend() {
        let preset = KnownProviders.preset(forEmail: "someone@gmail.com")
        #expect(preset?.imapHost == "imap.gmail.com")
        #expect(preset?.smtpPort == 465)
        #expect(preset?.sendSupported == true)
    }

    @Test func icloudPresetIsHonestAboutSend() {
        // iCloud submits only via 587 STARTTLS, which v2.0 doesn't speak.
        let preset = KnownProviders.preset(forEmail: "someone@icloud.com")
        #expect(preset?.imapHost == "imap.mail.me.com")
        #expect(preset?.sendSupported == false)
    }

    @Test func unknownDomainReturnsNil() {
        #expect(KnownProviders.preset(forEmail: "a@unknown-provider.invalid") == nil)
        #expect(KnownProviders.preset(forEmail: "not-an-address") == nil)
    }

    @Test func matchingIsCaseInsensitive() {
        #expect(KnownProviders.preset(forEmail: "A@GMAIL.COM")?.imapHost == "imap.gmail.com")
    }
}
