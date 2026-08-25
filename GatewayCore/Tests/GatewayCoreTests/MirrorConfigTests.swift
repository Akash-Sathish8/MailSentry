import Foundation
import Testing
@testable import GatewayCore

@Suite struct MirrorConfigTests {
    @Test func sameAccountRefusedUnderNormalization() {
        // Case, googlemail aliasing, and Gmail dot-insensitivity all count as
        // the same account.
        #expect(MirrorConfig.destinationError(
            source: "akash@gmail.com", destination: "Akash@GMAIL.com") != nil)
        #expect(MirrorConfig.destinationError(
            source: "akash@gmail.com", destination: "akash@googlemail.com") != nil)
        #expect(MirrorConfig.destinationError(
            source: "ak.ash@gmail.com", destination: "akash@gmail.com") != nil)
        #expect(MirrorConfig.destinationError(
            source: "user@example.com", destination: "USER@example.com") != nil)
    }

    @Test func differentAccountsAccepted() {
        #expect(MirrorConfig.destinationError(
            source: "akash@gmail.com", destination: "akash-mirror@gmail.com") == nil)
        #expect(MirrorConfig.destinationError(
            source: "akash@gmail.com", destination: "akash@icloud.com") == nil)
        // Dots are only insensitive on Gmail.
        #expect(MirrorConfig.destinationError(
            source: "ak.ash@example.com", destination: "akash@example.com") == nil)
    }

    @Test func plusTaggedSourceVariantIsNotRefused() {
        // Locked design: plus-tags define the alias channel, so
        // canonicalization keeps them — the runtime loop guard (mirrored
        // header + Message-ID LRU) covers this corner, not setup validation.
        #expect(MirrorConfig.destinationError(
            source: "akash@gmail.com", destination: "akash+mirror@gmail.com") == nil)
    }

    @Test func malformedDestinationRefused() {
        #expect(MirrorConfig.destinationError(
            source: "akash@gmail.com", destination: "not-an-address") != nil)
    }

    @Test func aliasValidation() {
        #expect(MirrorConfig.aliasError("akash+news@gmail.com", mainAddress: "akash@gmail.com") == nil)
        #expect(MirrorConfig.aliasError("other@example.com", mainAddress: "akash@gmail.com") == nil)
        // The main address (under normalization) is not an alias.
        #expect(MirrorConfig.aliasError("Akash@gmail.com", mainAddress: "akash@gmail.com") != nil)
        #expect(MirrorConfig.aliasError("ak.ash@gmail.com", mainAddress: "akash@gmail.com") != nil)
        #expect(MirrorConfig.aliasError("nonsense", mainAddress: "akash@gmail.com") != nil)
    }
}
