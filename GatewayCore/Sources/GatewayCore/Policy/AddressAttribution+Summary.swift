import Foundation
import GatepostCore

extension AddressAttribution {
    /// Summary path (list/search): envelope To/Cc plus the Delivered-To
    /// values fetched alongside the envelope.
    public func isAttributed(_ summary: MessageSummary) -> Bool {
        isAttributed(
            to: summary.envelope?.to.compactMap(\.email) ?? [],
            cc: summary.envelope?.cc.compactMap(\.email) ?? [],
            deliveredTo: summary.deliveredTo.flatMap(Self.addresses(inHeaderValue:)))
    }
}
