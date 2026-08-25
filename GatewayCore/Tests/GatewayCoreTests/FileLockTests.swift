import Foundation
import Testing
@testable import GatewayCore

@Suite struct FileLockTests {
    private func tempLockURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("lock-\(UUID().uuidString).lock")
    }

    @Test func secondHolderIsRefusedUntilRelease() throws {
        let url = tempLockURL()
        // flock attaches to the open file description, so two separate
        // opens contend even inside one process — CI-testable mutual
        // exclusion.
        let first = try #require(FileLock(url: url))
        let second = try #require(FileLock(url: url))

        #expect(first.tryAcquire())
        #expect(!second.tryAcquire())
        first.release()
        #expect(second.tryAcquire())
        second.release()
    }

    @Test func withLockRunsBodyAndReleases() throws {
        let url = tempLockURL()
        let lock = try #require(FileLock(url: url))
        let other = try #require(FileLock(url: url))

        let value = lock.withLock { 42 }
        #expect(value == 42)
        #expect(other.tryAcquire())
        other.release()
    }
}
