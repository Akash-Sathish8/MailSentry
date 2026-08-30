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
> other launchers are MailSentry itself (a one-shot connection test from
> Settings, via NSWorkspace) and the two Login Items agents the user approves
> in System Settings for the Safe Mailbox feature. In every path the helper
> is inert until the user has saved mail credentials in MailSentry.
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

## Rejection theme 2: "Why does the helper have the network-server entitlement?"

(Likely cited against `com.apple.security.network.server` on the helper.)

> The entitlement exists for one user-enabled feature: the Safe Mailbox, a
> local read-only IMAP endpoint that serves sanitized copies of the user's
> own mail to AI tools on the same Mac (the same pattern as Proton Mail
> Bridge).
>
> Scope, all enforceable in code:
> - The listener binds 127.0.0.1 explicitly AND requires the loopback
>   interface; it does not accept connections from other machines.
> - Login is required, with app-generated credentials the user copies from
>   Settings. Client input is capped (64 KB literals), sessions idle out at
>   15 minutes, and connections are capped at 32.
> - The endpoint is read-only by construction: every mutating IMAP command
>   (APPEND, STORE, EXPUNGE, COPY, MOVE, CREATE, DELETE, RENAME) is answered
>   with NO — no code path exists that can modify, send, or delete anything.
>   Three failed logins disconnect the session.
> - It is OFF by default; the user enables it in Settings and separately
>   approves the two background items (the mirror and the local server) in
>   System Settings → Login Items.
> - Nothing is transmitted to the developer by any component; the app has no
>   analytics and the privacy label "Data Not Collected" is accurate.
>
> A demo account and step-by-step testing instructions are in the review
> notes; the endpoint can be exercised with any IMAP client on the review
> machine at 127.0.0.1:1143.

## Rejection theme 3: "Why does the app ask for the user's mail credentials?"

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
> To be precise about scope: sanitized Safe Mailbox copies never leave the
> Mac, but the gateway does connect to the user's mail provider, and an
> approved send does leave the machine through the user's own SMTP server —
> that is the feature working as described, not data collection.
>
> There is no MailSentry account and no sign-in; the mail account form is
> optional and only needed for the gateway and Safe Mailbox features. The
> detection features work without it.

## Rejection theme 4: "Why does the app install background Login Items?"

(Likely a 2.4.5 or 2.5.x question about the two LaunchAgent plists embedded
in Contents/Library/LaunchAgents.)

> Both background items exist for one user-enabled feature, the Safe Mailbox,
> and use SMAppService, the sanctioned registration path: they are
> unregistered by default, registered only when the user turns the feature on
> in Settings, visible and revocable in System Settings → Login Items, and
> unregistered again when the user turns the feature off.
>
> What each one does:
> - com.akashsathish.mailsentry.mirror — launched by launchd every 60 seconds
>   (StartInterval), copies sanitized versions of new inbox mail into the
>   local Safe Mailbox, then exits. It is not resident.
> - com.akashsathish.mailsentry.imapd — the loopback-only IMAP server for the
>   Safe Mailbox (KeepAlive; see the network-server entitlement reply). It
>   runs only while the feature is enabled.
>
> Both run the same sandboxed helper binary bundled inside the app and signed
> with the app's Team ID; nothing is downloaded or installed elsewhere.

## Rejection theme 5: "We were unable to verify the app's functionality"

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
> plus the optional gateway and Safe Mailbox setup, so each step can be
> compared against a known-good run. The extension has no network entitlement
> at all, so every scan is local and reproducible on the review machine.

## If a call is offered

Take it. The three sentences that matter: (1) the Mail extension has no
network entitlement at all, so scanning is provably local; (2) the helper
only ever talks to the user's own mail server with the user's own app
password, stored in the keychain; (3) every agent-initiated action requires
per-action approval inside the app, with rate limits even after approval.

## Evidence appendix: claim → code

Verified 2026-08-28 against the shipping tree. Line numbers may drift with
future edits — grep the quoted identifiers if a pointer goes stale. Every
path is in the public repo.

| Claim | Where |
|---|---|
| Read-only by construction (all mutating commands answer NO) | `GatewayCore/Sources/GatewayCore/IMAPServer/IMAPServerSession.swift:122-124` |
| 64 KB client-literal cap | `IMAPServerSession.swift:21,64,80` |
| Three failed logins disconnect | `IMAPServerSession.swift:18,155-162` |
| Binds 127.0.0.1 explicitly AND requires the loopback interface | `GatewayCore/Sources/GatewayCore/Transport/TCPServerListener.swift:45,49` |
| 32-connection cap, 15-minute idle timeout | `TCPServerListener.swift:18-19,60` |
| Constant-time credential compare, re-read per connection | `MailSentryGateway/main.swift:333-339` |
| Public API only (imports are Foundation, Network, Security) | `grep -rhE '^import ' GatewayCore/Sources MailSentryGateway` |
| Off by default; SMAppService registration is user-initiated | `MailSentry/MirrorModel.swift:169-221` |
| Helper launch paths (MCP config, one-shot check, Login Items) | `MailSentry/AgentConnectHub.swift:31-106`; `MailSentry/AccountFormFields.swift:114-124`; `MailSentry/LaunchAgents/*.plist` |
| Mail extension has no network entitlement | `MailSentryExtension/MailSentryExtension.entitlements` |
| Helper entitlements (sandbox + network.client + network.server) | `MailSentryGateway/MailSentryGateway.entitlements` |
| Export compliance (ITSAppUsesNonExemptEncryption = NO) | `MailSentry.xcodeproj/project.pbxproj` (all four configurations) |
