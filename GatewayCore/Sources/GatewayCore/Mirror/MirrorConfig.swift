import Foundation

/// Pure setup validation shared by the Settings UI and the mirror runtime, on
/// top of `AddressAttribution.canonical`. Returns user-facing copy, nil = OK.
///
/// Plus-tagged variants of the source address are deliberately NOT refused
/// here: plus-tags are the alias mechanism (the locked normalization list
/// excludes them), and the runtime loop guard — `X-MailSentry-Mirrored` skip
/// plus the recent-Message-ID LRU — covers that corner.
public enum MirrorConfig {
    /// Separate-account mode only: refuse a destination that is the source
    /// under case, googlemail.com, or Gmail-dot normalization.
    public static func destinationError(source: String, destination: String) -> String? {
        guard destination.contains("@") else {
            return "Enter the safe mailbox's email address."
        }
        if AddressAttribution.canonical(source) == AddressAttribution.canonical(destination) {
            return "This is the same account as your mail account. The safe mailbox must be a separate account."
        }
        return nil
    }

    /// Aliases exist for labeling, not privacy; one equal to the main address
    /// is a configuration mistake, not an alias.
    public static func aliasError(_ alias: String, mainAddress: String) -> String? {
        guard alias.contains("@") else {
            return "An alias must be a full email address."
        }
        if AddressAttribution.canonical(alias) == AddressAttribution.canonical(mainAddress) {
            return "This is your main address, not an alias."
        }
        return nil
    }
}
