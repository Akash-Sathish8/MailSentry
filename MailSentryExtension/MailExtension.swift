import Foundation
import MailKit

/// Principal class Mail loads for the extension. It only vends a message-action
/// handler; MailSentry has no compose-side or content-blocker behavior in v1.
final class MailExtension: NSObject, MEExtension {
    func handlerForMessageActions() -> MEMessageActionHandler {
        MessageActionHandler()
    }
}

/// Thin adapter between Mail and `GatepostCore`. The scan/verdict wiring lands in
/// Task 7 (extension adapter); for now the target exists and compiles so the
/// project structure — target, app group, package linkage — can be verified.
/// Returning no decision leaves messages untouched.
final class MessageActionHandler: NSObject, MEMessageActionHandler {
    func decideAction(
        for message: MEMessage,
        completionHandler: @escaping (MEMessageActionDecision?) -> Void
    ) {
        completionHandler(nil)
    }
}
