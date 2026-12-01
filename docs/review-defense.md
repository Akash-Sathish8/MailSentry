# App Review defense pack

Pre-drafted replies for the most likely rejection themes, so a rejection
costs hours, not days. Paste, adapt the greeting, and attach the referenced
evidence (file pointers in the appendix at the bottom). Everything claimed
here is verifiable in the public repo.

## Rejection theme 1: "Why does a third-party app launch your helper binary?"

(Likely cited as 2.5.1 or a general 'clarify this behavior' request about
`Contents/Helpers/MailSentryGateway.app` being executed by MCP clients such
as Claude Desktop.)

> Thank you for the question — this is the core of the app's AI-agent
> protection, so we want to explain it precisely.
>
> MailSentry's helper is an MCP (Model Context Protocol) stdio server. MCP is
> the standard by which AI agent apps (Claude Desktop, Claude Code, and
> others) connect to local tools: the *client app* launches the configured
> server binary and speaks JSON-RPC over stdin/stdout. The user explicitly
> configures this by copying a snippet from MailSentry's Settings into their
> AI client's own configuration file; no third-party app launches the helper
> without that step. To be complete about launch paths: the helper's only
> other launcher is MailSentry itself, via NSWorkspace: a one-shot connection
> test from Settings, and carrying out an action the user just approved. In
> every path the helper is inert until the user has saved mail credentials in
> MailSentry.
>
> Security properties, all verifiable in the binary:
> - The helper is sandboxed (com.apple.security.app-sandbox) and keeps its
>   sandbox when exec'd by a third-party app — we verified sandbox
>   enforcement, keychain access-group scoping, and app-group isolation under
>   exactly this launch path on hardware before shipping.
> - It uses only public API: Foundation, Network.framework, Security.
> - Its purpose is to give agents LESS access, not more: agents that connect
>   through it read sanitized mail and cannot send, move, or flag anything
>   without per-action user approval inside the MailSentry app.
>
> The alternative — users pasting raw mailbox passwords into arbitrary AI
> tools — is the risk this design removes.

## Rejection theme 2: "Why does the app ask for the user's mail credentials?"

(Likely cited as 5.1.1 or a general privacy question about the IMAP/SMTP
account form.)

> The credentials are the user's own app-specific mail password, used for one
> purpose: the helper connects directly to the user's own IMAP/SMTP servers
> (TLS, ports 993/465) to read mail for sanitization and to submit sends the
> user has individually approved. They are stored only in the macOS keychain
> (an access group shared by the app and helper, both signed with our Team
> ID), never written to files, and never sent anywhere except the user's own
> mail server. There are no developer servers; the privacy label "Data Not
> Collected" is accurate because nothing ever reaches the developer.
>
> To be precise about scope: the gateway connects to the user's mail
> provider, and an approved send does leave the machine through the user's own SMTP server —
> that is the feature working as described, not data collection.
>
> There is no MailSentry account and no sign-in; the mail account form is
> optional and only needed for the gateway. The detection features work
> without it.

## Rejection theme 3: "We were unable to verify the app's functionality"

(A 2.1 completeness rejection — realistic for a Mail-extension app, because
testing requires adding an IMAP account to Apple Mail and enabling the
extension there.)

> Understood — the Mail extension requires two steps inside Apple Mail that
> are easy to miss. The fastest path on the review machine:
>
> 1. Add the demo account (credentials in the review notes) to Apple Mail.
> 2. Mail → Settings → Extensions → enable MailSentry.
> 3. Open MailSentry and press "Create Test Message" in onboarding; send the
>    pre-filled draft to the same account.
> 4. When Mail downloads it, the message is flagged in the inbox and the
>    finding — with the hidden text made visible — appears in MailSentry's
>    Findings list.
>
> The demo video attached to the submission shows this exact flow end to end,
> plus the optional gateway setup, so each step can be
> compared against a known-good run. The extension has no network entitlement
> at all, so every scan is local and reproducible on the review machine.

## If a call is offered

Take it. The three sentences that matter: (1) the Mail extension has no
network entitlement at all, so scanning is provably local; (2) the helper
only ever talks to the user's own mail server with the user's own app
password, stored in the keychain; (3) every agent-initiated action requires
per-action approval inside the app, with rate limits even after approval.

## Evidence appendix: claim → code

Verified 2026-08-28; trimmed 2026-12-01 when the Safe Mailbox was removed. Line numbers may drift with
future edits — grep the quoted identifiers if a pointer goes stale. Every
path is in the public repo.

| Claim | Where |
|---|---|
| Public API only (imports are Foundation, Network, Security) | `grep -rhE '^import ' GatewayCore/Sources MailSentryGateway` |
| Helper launch paths (MCP config, one-shot check, post-approval sweep) | `MailSentry/AgentConnectHub.swift`; `HelperProcess` in `MailSentry/AccountFormFields.swift` |
| Mail extension has no network entitlement | `MailSentryExtension/MailSentryExtension.entitlements` |
| Helper entitlements (sandbox + network.client; no network.server) | `MailSentryGateway/MailSentryGateway.entitlements` |
| Export compliance (ITSAppUsesNonExemptEncryption = NO) | `MailSentry.xcodeproj/project.pbxproj` (all four configurations) |
