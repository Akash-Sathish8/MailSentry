import Foundation
import Testing
@testable import GatepostCore

@Suite struct BodyRequestPolicyTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func newMailGetsItsBody() {
        #expect(BodyRequestPolicy.shouldRequestBody(receivedAt: now.addingTimeInterval(-60), now: now))
        #expect(BodyRequestPolicy.shouldRequestBody(receivedAt: now.addingTimeInterval(-6 * 86_400), now: now))
    }

    @Test func oldMailBeingSyncedIsLetGo() {
        #expect(!BodyRequestPolicy.shouldRequestBody(receivedAt: now.addingTimeInterval(-8 * 86_400), now: now))
        #expect(!BodyRequestPolicy.shouldRequestBody(receivedAt: now.addingTimeInterval(-400 * 86_400), now: now))
    }

    @Test func missingDateIsNeverSkipped() {
        #expect(BodyRequestPolicy.shouldRequestBody(receivedAt: nil, now: now))
    }
}
