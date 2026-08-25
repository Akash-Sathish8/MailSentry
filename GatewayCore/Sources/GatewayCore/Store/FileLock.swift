import Foundation

/// Advisory cross-process mutex via `flock(2)` on a file in the app group.
/// The kernel releases the lock when the holding process dies, so a crashed
/// holder never leaves a stale lock behind — the property the one-cycle
/// mirror runtime and the multi-process gateway both rely on.
public final class FileLock: @unchecked Sendable {
    private let fd: Int32

    public init?(url: URL) {
        let fd = open(url.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        self.fd = fd
    }

    deinit {
        close(fd)
    }

    /// Non-blocking acquire; false means another process holds it.
    public func tryAcquire() -> Bool {
        flock(fd, LOCK_EX | LOCK_NB) == 0
    }

    /// Blocking acquire, for short critical sections.
    public func acquire() {
        _ = flock(fd, LOCK_EX)
    }

    public func release() {
        _ = flock(fd, LOCK_UN)
    }

    /// Runs `body` under the lock (blocking acquire).
    public func withLock<T>(_ body: () throws -> T) rethrows -> T {
        acquire()
        defer { release() }
        return try body()
    }
}
