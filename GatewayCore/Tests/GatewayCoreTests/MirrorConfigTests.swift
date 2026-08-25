import Foundation
import Testing
@testable import GatewayCore

@Suite struct MirrorConfigTests {
    @Test func aliasValidation() {
        #expect(MirrorConfig.aliasError("akash+news@gmail.com", mainAddress: "akash@gmail.com") == nil)
        #expect(MirrorConfig.aliasError("other@example.com", mainAddress: "akash@gmail.com") == nil)
        // The main address (under normalization) is not an alias.
        #expect(MirrorConfig.aliasError("Akash@gmail.com", mainAddress: "akash@gmail.com") != nil)
        #expect(MirrorConfig.aliasError("ak.ash@gmail.com", mainAddress: "akash@gmail.com") != nil)
        #expect(MirrorConfig.aliasError("nonsense", mainAddress: "akash@gmail.com") != nil)
    }
}
