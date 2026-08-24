import Foundation
@testable import GatewayCore

enum ScriptEntry {
    /// Bytes the client is required to have sent before the server proceeds.
    case expectClient(Data)
    /// Bytes the scripted server emits.
    case serverSend(Data)
    /// Server closes the connection here (EOF), possibly mid-response.
    case drop
}

/// Transport driven by a recorded transcript. `receive()` refuses to hand out
/// server bytes until every preceding expected client write has arrived and
/// matched byte-for-byte — a mismatch or missing write is recorded and the
/// stream ends, which surfaces in the test as both a client error and a
/// non-empty `issues()`.
actor ScriptedTransport: StreamTransport {
    private var entries: [ScriptEntry]
    private var sentBuffer = Data()
    private var failures: [String] = []
    private var dropped = false

    init(entries: [ScriptEntry]) {
        self.entries = entries
    }

    func send(_ data: Data) async throws {
        sentBuffer.append(data)
    }

    func receive() async throws -> Data? {
        while let entry = entries.first {
            switch entry {
            case .expectClient(let expected):
                guard sentBuffer.count >= expected.count else {
                    failures.append(
                        "script stalled waiting for client bytes: \(printable(expected)) (got so far: \(printable(sentBuffer)))")
                    return nil
                }
                let actual = Data(sentBuffer.prefix(expected.count))
                guard actual == expected else {
                    failures.append(
                        "client sent \(printable(actual)), transcript expects \(printable(expected))")
                    return nil
                }
                sentBuffer.removeFirst(expected.count)
                entries.removeFirst()
            case .serverSend(let data):
                entries.removeFirst()
                return data
            case .drop:
                entries.removeFirst()
                dropped = true
                return nil
            }
        }
        return nil
    }

    func close() async {}

    /// Empty when the whole transcript played out and the client sent nothing
    /// beyond it.
    func issues() -> [String] {
        var all = failures
        // Trailing expectClient entries may legitimately remain when the
        // script ends in a drop the client reacts to; anything else must run dry.
        if !dropped, !entries.isEmpty {
            all.append("transcript has \(entries.count) unconsumed entries")
        }
        if !sentBuffer.isEmpty {
            all.append("client sent unexpected bytes: \(printable(sentBuffer))")
        }
        return all
    }

    private func printable(_ data: Data) -> String {
        String(decoding: data.prefix(200), as: UTF8.self)
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: "\n", with: "\\n")
    }
}

enum TranscriptError: Error {
    case missingFixture(String)
    case malformed(String)
}

/// Loads a `.transcript` fixture:
///   `C: text`  — expected client write (CRLF appended)
///   `S: text`  — server bytes (CRLF appended); `{SIZE}` in the line is
///                replaced by the byte count of a following `S<eml` entry
///   `S<eml f`  — the named .eml fixture's raw bytes as an IMAP literal
///   `!drop`    — server closes the connection
///   `#`, blank — ignored
func loadTranscript(_ name: String, subdirectory: String = "Fixtures/imap") throws -> [ScriptEntry] {
    guard let url = Bundle.module.url(forResource: name, withExtension: nil, subdirectory: subdirectory),
          let text = try? String(contentsOf: url, encoding: .utf8)
    else {
        throw TranscriptError.missingFixture(name)
    }

    var entries: [ScriptEntry] = []
    for rawLine in text.components(separatedBy: "\n") {
        let line = rawLine.hasSuffix("\r") ? String(rawLine.dropLast()) : rawLine
        if line.isEmpty || line.hasPrefix("#") { continue }

        if line.hasPrefix("C: ") || line == "C:" {
            entries.append(.expectClient(Data("\(line.dropFirst(3))\r\n".utf8)))
        } else if line.hasPrefix("S: ") || line == "S:" {
            entries.append(.serverSend(Data("\(line.dropFirst(3))\r\n".utf8)))
        } else if line.hasPrefix("S<eml ") {
            let fixtureName = String(line.dropFirst(6))
            guard let emlURL = Bundle.module.url(
                forResource: fixtureName, withExtension: nil, subdirectory: "Fixtures/eml"),
                let bytes = try? Data(contentsOf: emlURL)
            else {
                throw TranscriptError.missingFixture(fixtureName)
            }
            guard case .serverSend(let previous)? = entries.last,
                  let previousText = String(data: previous, encoding: .utf8),
                  previousText.contains("{SIZE}")
            else {
                throw TranscriptError.malformed("S<eml must follow an S: line containing {SIZE}")
            }
            entries[entries.count - 1] = .serverSend(
                Data(previousText.replacingOccurrences(of: "{SIZE}", with: "{\(bytes.count)}").utf8))
            entries.append(.serverSend(bytes))
        } else if line == "!drop" {
            entries.append(.drop)
        } else {
            throw TranscriptError.malformed("unrecognized transcript line: \(line)")
        }
    }
    return entries
}
