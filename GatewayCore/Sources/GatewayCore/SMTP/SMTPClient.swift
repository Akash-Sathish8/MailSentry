import Foundation

public struct SMTPError: Error, Sendable, CustomStringConvertible {
    public enum Phase: String, Sendable {
        case greeting, ehlo, auth, mailFrom, rcptTo, data, body
    }

    public var phase: Phase
    public var message: String
    public var serverReply: String?

    public var description: String {
        serverReply.map { "\(phase.rawValue): \(message) (server: \($0))" }
            ?? "\(phase.rawValue): \(message)"
    }
}

/// Minimal SMTP submission client (465 implicit TLS is the primary path; the
/// transport owns TLS entirely). Same discipline as the IMAP client: server
/// bytes are untrusted, every reply is parsed tolerantly, and failures are
/// structured per phase.
public actor SMTPClient {
    private let transport: any StreamTransport
    private var framer = LineFramer()
    private var pendingLines: [String] = []

    public init(transport: any StreamTransport) {
        self.transport = transport
    }

    public func connect() async throws {
        let reply = try await readReply(phase: .greeting)
        guard reply.code == 220 else {
            throw SMTPError(phase: .greeting, message: "unexpected greeting", serverReply: reply.text)
        }
    }

    /// Returns advertised capabilities (the EHLO continuation lines).
    @discardableResult
    public func ehlo(hostname: String = "mailsentry.local") async throws -> [String] {
        try await sendLine("EHLO \(hostname)")
        let reply = try await readReply(phase: .ehlo)
        guard reply.code == 250 else {
            throw SMTPError(phase: .ehlo, message: "EHLO rejected", serverReply: reply.text)
        }
        return Array(reply.lines.dropFirst())
    }

    /// AUTH PLAIN first; on any rejection, one AUTH LOGIN attempt.
    public func authenticate(username: String, password: String) async throws {
        let plain = Data("\u{0}\(username)\u{0}\(password)".utf8).base64EncodedString()
        try await sendLine("AUTH PLAIN \(plain)")
        let reply = try await readReply(phase: .auth)
        if reply.code == 235 { return }

        try await sendLine("AUTH LOGIN")
        let challenge = try await readReply(phase: .auth)
        guard challenge.code == 334 else {
            throw SMTPError(phase: .auth, message: "authentication failed", serverReply: challenge.text)
        }
        try await sendLine(Data(username.utf8).base64EncodedString())
        let passwordChallenge = try await readReply(phase: .auth)
        guard passwordChallenge.code == 334 else {
            throw SMTPError(
                phase: .auth, message: "authentication failed", serverReply: passwordChallenge.text)
        }
        try await sendLine(Data(password.utf8).base64EncodedString())
        let outcome = try await readReply(phase: .auth)
        guard outcome.code == 235 else {
            throw SMTPError(phase: .auth, message: "authentication failed", serverReply: outcome.text)
        }
    }

    /// MAIL FROM / RCPT TO / DATA with dot-stuffing. `messageData` is the
    /// complete RFC 5322 bytes from the builder.
    public func send(from: String, to recipients: [String], messageData: Data) async throws {
        try await sendLine("MAIL FROM:<\(from)>")
        let mailReply = try await readReply(phase: .mailFrom)
        guard mailReply.code == 250 else {
            throw SMTPError(phase: .mailFrom, message: "sender rejected", serverReply: mailReply.text)
        }
        for recipient in recipients {
            try await sendLine("RCPT TO:<\(recipient)>")
            let reply = try await readReply(phase: .rcptTo)
            guard reply.code == 250 || reply.code == 251 else {
                throw SMTPError(
                    phase: .rcptTo, message: "recipient rejected: \(recipient)",
                    serverReply: reply.text)
            }
        }
        try await sendLine("DATA")
        let dataReply = try await readReply(phase: .data)
        guard dataReply.code == 354 else {
            throw SMTPError(phase: .data, message: "DATA refused", serverReply: dataReply.text)
        }
        try await transport.send(Self.dotStuffed(messageData))
        let outcome = try await readReply(phase: .body)
        guard outcome.code == 250 else {
            throw SMTPError(phase: .body, message: "message rejected", serverReply: outcome.text)
        }
    }

    public func quit() async {
        try? await sendLine("QUIT")
        _ = try? await readReply(phase: .greeting)
        await transport.close()
    }

    /// Lines starting with '.' are doubled; the terminator is appended after a
    /// guaranteed CRLF.
    static func dotStuffed(_ message: Data) -> Data {
        var out = Data()
        var atLineStart = true
        for byte in message {
            if atLineStart, byte == UInt8(ascii: ".") {
                out.append(UInt8(ascii: "."))
            }
            out.append(byte)
            atLineStart = byte == 0x0A
        }
        if out.last != 0x0A {
            out.append(contentsOf: [0x0D, 0x0A])
        }
        out.append(contentsOf: Data(".\r\n".utf8))
        return out
    }

    // MARK: - Wire

    private func sendLine(_ line: String) async throws {
        try await transport.send(Data("\(line)\r\n".utf8))
    }

    private struct Reply {
        var code: Int
        var lines: [String]
        var text: String { lines.joined(separator: " / ") }
    }

    /// Reads one complete reply, following `250-…` continuations to the
    /// `250 …` terminal line.
    private func readReply(phase: SMTPError.Phase) async throws -> Reply {
        var lines: [String] = []
        while true {
            let line = try await nextLine(phase: phase)
            lines.append(line)
            guard line.count >= 4, let code = Int(line.prefix(3)) else {
                // Tolerated: a short or malformed line ends the reply with
                // whatever code it carries; garbage is a structured error.
                guard let code = Int(line.prefix(3)) else {
                    throw SMTPError(phase: phase, message: "unparseable reply", serverReply: line)
                }
                return Reply(code: code, lines: lines)
            }
            if line[line.index(line.startIndex, offsetBy: 3)] != "-" {
                return Reply(code: code, lines: lines)
            }
        }
    }

    private func nextLine(phase: SMTPError.Phase) async throws -> String {
        while pendingLines.isEmpty {
            guard let chunk = try await transport.receive() else {
                throw SMTPError(phase: phase, message: "connection closed by server")
            }
            do {
                pendingLines.append(
                    contentsOf: try framer.append(chunk).map { String(decoding: $0, as: UTF8.self) })
            } catch {
                throw SMTPError(phase: phase, message: "reply line exceeded the size cap")
            }
        }
        return pendingLines.removeFirst()
    }
}
