import Foundation

/// Pure setup validation shared by the Settings UI and the mirror runtime, on
/// top of `AddressAttribution.canonical`. Returns user-facing copy, nil = OK.
public enum MirrorConfig {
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
