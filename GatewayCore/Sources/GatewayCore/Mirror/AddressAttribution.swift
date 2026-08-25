import Foundation
import GatepostCore

/// The private-alias channel's one rule, enforced in two places (mirror and
/// gateway read tools): a message is agent-visible ONLY when positively
/// attributed to the main address — the canonical main address appears in
/// To, Cc, or Delivered-To. Everything else (alias-addressed, BCC'd,
/// unattributable) stays private. Fail closed: ambiguity means private.
///
/// Out of scope by design: IDN/punycode equivalence and provider rules beyond
/// Gmail. A miss in either direction fails closed.
public struct AddressAttribution: Sendable, Equatable {
    public var mainAddress: String
    /// Known aliases, used only for labeling (kept-private counts) and setup
    /// validation — default-private already excludes unlisted aliases.
    public var aliases: [String]

    public init(mainAddress: String, aliases: [String] = []) {
        self.mainAddress = mainAddress
        self.aliases = aliases
    }

    /// One canonical form serves attribution matching, the mirror's
    /// source==destination refusal, and alias==main rejection: lowercase,
    /// googlemail.com → gmail.com, Gmail dot-insensitivity on the local part
    /// before any '+'. Plus-tags are NEVER stripped — `user+tag` not equaling
    /// `user` IS the alias mechanism.
    public static func canonical(_ address: String) -> String {
        let trimmed = address.trimmingCharacters(in: .whitespaces).lowercased()
        guard let at = trimmed.lastIndex(of: "@") else { return trimmed }
        var local = String(trimmed[..<at])
        var domain = String(trimmed[trimmed.index(after: at)...])
        if domain == "googlemail.com" { domain = "gmail.com" }
        if domain == "gmail.com" {
            if let plus = local.firstIndex(of: "+") {
                local = local[..<plus].replacingOccurrences(of: ".", with: "") + local[plus...]
            } else {
                local = local.replacingOccurrences(of: ".", with: "")
            }
        }
        return "\(local)@\(domain)"
    }

    /// Conservative RFC 5322 address-list extraction: angle-bracket contents
    /// when present, comma splits only outside quoted strings, and anything
    /// that doesn't look like an address yields nothing — a value we can't
    /// parse attributes to nobody (fail closed).
    public static func addresses(inHeaderValue value: String) -> [String] {
        var parts: [String] = []
        var current = ""
        var inQuotes = false
        for character in value {
            switch character {
            case "\"":
                inQuotes.toggle()
                current.append(character)
            case "," where !inQuotes:
                parts.append(current)
                current = ""
            default:
                current.append(character)
            }
        }
        parts.append(current)

        return parts.compactMap { part in
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { return nil }
            if let open = trimmed.lastIndex(of: "<") {
                guard let close = trimmed[open...].firstIndex(of: ">") else { return nil }
                let inner = trimmed[trimmed.index(after: open)..<close]
                    .trimmingCharacters(in: .whitespaces)
                return inner.contains("@") ? inner : nil
            }
            guard trimmed.contains("@"), !trimmed.contains(" ") else { return nil }
            return trimmed
        }
    }

    // MARK: - The rule

    public func isAttributed(to: [String], cc: [String], deliveredTo: [String]) -> Bool {
        let main = Self.canonical(mainAddress)
        return (to + cc + deliveredTo).contains { Self.canonical($0) == main }
    }

    /// Which configured alias this message matched, for kept-private counts.
    /// nil when it matched no listed alias (the "other" bucket).
    public func matchedAlias(to: [String], cc: [String], deliveredTo: [String]) -> String? {
        let known = aliases.map { (canonical: Self.canonical($0), original: $0) }
        for candidate in deliveredTo + to + cc {
            let form = Self.canonical(candidate)
            if let hit = known.first(where: { $0.canonical == form }) { return hit.original }
        }
        return nil
    }

    // MARK: - Adapters

    /// Summary path (list/search): envelope To/Cc plus the Delivered-To
    /// values fetched alongside the envelope.
    public func isAttributed(_ summary: MessageSummary) -> Bool {
        isAttributed(
            to: summary.envelope?.to.compactMap(\.email) ?? [],
            cc: summary.envelope?.cc.compactMap(\.email) ?? [],
            deliveredTo: summary.deliveredTo.flatMap(Self.addresses(inHeaderValue:)))
    }

    public func matchedAlias(_ summary: MessageSummary) -> String? {
        matchedAlias(
            to: summary.envelope?.to.compactMap(\.email) ?? [],
            cc: summary.envelope?.cc.compactMap(\.email) ?? [],
            deliveredTo: summary.deliveredTo.flatMap(Self.addresses(inHeaderValue:)))
    }

    /// Full-parse path (get_message and the mirror), over raw message headers.
    public func isAttributed(headers: [MIMEPart.Header]) -> Bool {
        isAttributed(
            to: values(named: "To", in: headers),
            cc: values(named: "Cc", in: headers),
            deliveredTo: values(named: "Delivered-To", in: headers))
    }

    private func values(named name: String, in headers: [MIMEPart.Header]) -> [String] {
        headers.filter { $0.name.caseInsensitiveCompare(name) == .orderedSame }
            .flatMap { Self.addresses(inHeaderValue: $0.value) }
    }

    // MARK: - Configuration

    /// Main address defaults to the account address, so a running gateway is
    /// always configured; the settings override exists for accounts whose
    /// login differs from their primary address.
    public static func fromSettings(
        _ settings: Settings = Settings(), defaultMainAddress: String
    ) -> AddressAttribution {
        AddressAttribution(
            mainAddress: settings.mirrorMainAddress ?? defaultMainAddress,
            aliases: settings.mirrorAliases)
    }
}
