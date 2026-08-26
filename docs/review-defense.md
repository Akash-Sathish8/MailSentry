# App Review defense pack

Pre-drafted replies for the two most likely rejection themes, so a rejection
costs hours, not days. Paste, adapt the greeting, and attach the referenced
evidence. Everything claimed here is verifiable in the public repo.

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
> AI client's own configuration file; nothing launches the helper otherwise,
> and the helper is inert until the user has also saved mail credentials in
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
> - The endpoint is read-only by construction: the server implements no
>   command that can modify, send, or delete anything.
> - It is OFF by default; the user enables it in Settings and separately
>   approves the background item in System Settings → Login Items.
> - Nothing is transmitted to the developer by any component; the app has no
>   analytics and the privacy label "Data Not Collected" is accurate.
>
> A demo account and step-by-step testing instructions are in the review
> notes; the endpoint can be exercised with any IMAP client on the review
> machine at 127.0.0.1:1143.

## If a call is offered

Take it. The three sentences that matter: (1) the Mail extension has no
network entitlement at all, so scanning is provably local; (2) the helper
only ever talks to the user's own mail server with the user's own app
password, stored in the keychain; (3) every agent-initiated action requires
per-action approval inside the app, with rate limits even after approval.
