# App Store metadata: MailSentry 1.0

Everything App Store Connect needs, drafted under the CLAUDE.md precision rules. Copy from
here verbatim; do not improvise claims in Connect. Rewritten 2026-08-26 for the M7 local
Safe Mailbox (no separate account; local-only serving). The only value not in this doc is
the demo app password, which goes directly into Connect at submission time.

## Identity

- **Name:** MailSentry
- **Subtitle** (30 chars max): `Hidden-text scanner for Mail`
- **Category:** Utilities
- **Price:** Free (confirmed 2026-08-26)
- **Copyright:** © 2026 Akash Sathish (set in project; Connect field should match)
- **Version:** 1.0

## Description

> Email is untrusted input to AI systems. MailSentry detects hidden AI-directed
> instructions in newly downloaded Apple Mail messages, explains the evidence, and can
> quarantine them, entirely on-device.
>
> Attackers hide instructions in email where people can't see them but AI assistants can:
> invisible Unicode characters, CSS-hidden text, HTML comments, and oversized metadata.
> MailSentry's Mail extension scans each new message Apple Mail processes after you enable
> it, flags what it finds directly in your inbox, and shows you the exact hidden content as
> evidence: highlighted, with the detector and confidence level that produced it.
>
> WHAT IT DETECTS
> • Invisible Unicode characters (zero-width runs)
> • Text hidden with CSS (display:none, zero-size, off-screen)
> • Instruction-length HTML comments
> • Abnormally long alt/title/aria attributes
> • Model-directed phrasing ("ignore previous instructions"), experimental and clearly labeled
>
> FOR AI AGENT USERS
> Connect AI agents (like Claude) through MailSentry's local gateway instead of handing
> them your mailbox password. Agents read your mail with hidden content already removed,
> and every action they request (sending, moving, flagging) waits for your explicit
> approval, with rate limits even after you approve. You can also enable the Safe Mailbox:
> MailSentry continuously copies sanitized versions of new inbox mail into a local,
> read-only mailbox on your Mac and serves it to agents over a local-only connection with
> app-generated credentials, so any agent, in any app, can read the sanitized copies
> without ever holding credentials to your real mailbox. There is no second account to
> create, and sanitized copies never leave your Mac.
>
> HONEST LIMITS
> • The Mail extension scans new messages processed by Apple Mail after you enable it; it
>   cannot scan your existing inbox, and it is not a firewall: apps holding their own mail
>   credentials read your mail directly, outside MailSentry's control.
> • Detection scanning happens on your Mac. Safe Mailbox copies are stored on your Mac
>   and served only over a connection that never leaves it; MailSentry operates no
>   servers and receives nothing.
> • Quarantine is best-effort (moves flagged mail to Junk); sanitized does not mean
>   trustworthy; instructions written in visible text pass through.
> • Nothing is collected: no analytics, no accounts, and the Mail extension has no network
>   access at all.

Banned phrasings (never use in any Connect field): "firewall", "every incoming email",
"blocks AI agents", "military-grade"/"bulletproof", and never "entirely on-device" in a
sentence that covers the Safe Mailbox.

## Keywords (100 chars max)

`email,security,prompt injection,AI,agent,hidden text,scanner,mail extension,MCP,privacy`
(87 chars; verify in Connect, commas count. `phishing` was removed 2026-08-26: the app
deliberately does no phishing/spam detection, so the keyword was both a guideline 2.3.7
risk and a precision-rule violation. Do not reintroduce it.)

## URLs

- **Support URL:** https://github.com/Akash-Sathish8/MailSentry/issues (repo public as of 2026-08-26)
- **Privacy Policy URL:** https://akash-sathish8.github.io/MailSentry/privacy.html (GitHub Pages, main:/docs; also linked in-app under Settings → General → About)
- **Marketing URL** (optional): none needed for 1.0

## Privacy

- **Privacy label:** Data Not Collected (truthful: no analytics SDK, nothing reaches the
  developer; extension has no network entitlement; helper's network use is solely the
  user's own IMAP/SMTP servers with user-supplied credentials stored in the local keychain).
- **Privacy policy text** (host at the URL above):

> **MailSentry Privacy Policy**
>
> MailSentry does not collect, transmit, or receive any data. There are no analytics, no
> accounts, and no servers operated by the developer.
>
> Message scanning happens on your Mac. The Mail extension has no network access by
> construction (it holds no network entitlement). Short, sanitized evidence excerpts of
> flagged content are stored on your Mac in the app's private container (never full
> message bodies), and you can erase them at any time in Settings.
>
> If you set up the agent gateway or the Safe Mailbox, your mail credentials are stored
> only in the macOS keychain on your Mac and are used only to connect directly to your own
> mail provider. Safe Mailbox copies are stored on your Mac and served to your local AI
> tools only over a connection that never leaves your Mac (127.0.0.1). Nothing is ever
> sent to the developer.
>
> Contact: akakash.sathish@gmail.com

## Export compliance

`ITSAppUsesNonExemptEncryption = NO` is set in the project (standard TLS only, exempt).
Answer "No" to the non-exempt encryption question at upload.

## Screenshots (1280×800 or 2880×1800; shot list in capture order)

Seed real-looking data first (send test messages with payloads; run one gateway session).

1. **Evidence view**: the centerpiece. A flagged message open in the detail pane: hidden
   span highlighted, detector name, confidence badge, raw MIME disclosure collapsed.
2. **Findings list**: several findings with red/orange dots, status banner "Active".
3. **Message flagged in Apple Mail**: Mail inbox with the red background/flag applied.
4. **Approvals tab**: one pending send with full body visible + Approve/Deny, plus history.
5. **Gateway settings**: account form + MCP config snippet (redact real address).
6. **Safe Mailbox settings**: enabled, local connection details visible (host/port/
   username, regenerate password), status section populated with mirrored/kept-private
   counts.
7. **Onboarding threat screen**: the "Email is untrusted input to AI systems" explainer.

## Demo video (required — attach in App Store Connect or link in review notes)

Reviewers often cannot easily test Mail-extension apps (2.1 "unable to verify
functionality" is the most likely real-world rejection). One continuous screen
recording defuses it and shows the helper-exec and Login Items flows as
user-configured. Five shots, in order:

1. Mail → Settings → Extensions → enabling MailSentry.
2. "Create Test Message" in onboarding → the message arriving flagged in the inbox.
3. The finding's evidence view (hidden text made visible, detector + confidence).
4. Gateway setup: config snippet copied into an MCP client, an agent action landing
   in Approvals, and the approve/deny click.
5. Safe Mailbox: enabling it, approving the two Login Items in System Settings, and
   an IMAP client connecting to 127.0.0.1:1143 with the app-generated credentials.

Same redaction rules as screenshots: demo account only, no personal mail, password
fields hidden.

## App Review notes (paste into the Review Notes field)

> MailSentry has three cooperating pieces, all in this one app:
>
> 1. A Mail extension (MEMessageActionHandler) that scans new messages Apple Mail
>    downloads and flags ones containing hidden text aimed at AI assistants. It is
>    sandboxed with NO network entitlement; it cannot phone home by construction.
> 2. A companion app that shows the evidence for each finding.
> 3. An embedded helper (Contents/Helpers) used two ways, both optional and user-configured:
>    an MCP stdio server that AI agent apps (e.g. Claude Desktop) launch so agents read
>    sanitized mail and need the user's approval in-app for every send/move/flag action;
>    and two background LaunchAgents (SMAppService, user-approvable in System Settings →
>    Login Items, embedded plists in Contents/Library/LaunchAgents): one copies sanitized
>    versions of new inbox mail every 60 seconds into a local, read-only "Safe Mailbox"
>    in the app's container, and one serves that mailbox over a loopback-only IMAP
>    endpoint (127.0.0.1:1143) with app-generated credentials, so AI tools never need
>    real mailbox credentials. No second account is involved; sanitized copies never
>    leave the Mac.
>
> Why the app asks for mail credentials: the helper connects directly to the user's own
> IMAP/SMTP servers (TLS, ports 993/465) using an app-specific password the user creates.
> Credentials are stored only in the keychain (shared access group between app and helper),
> never in files, never transmitted anywhere except the user's own mail server. No
> developer servers exist; the privacy label "Data Not Collected" is accurate because
> nothing ever reaches the developer.
>
> To test the Mail extension: add any IMAP account to Apple Mail, then Mail → Settings →
> Extensions → enable MailSentry. Use the app's onboarding "Create Test Message" button to
> send yourself a benign message containing hidden zero-width characters; when Mail
> downloads it, it is flagged and appears in the app's Findings list.
>
> To test the gateway/Safe Mailbox (optional): Settings → Gateway, enter an IMAP account
> and app password (demo account below). Then Settings → Safe Mailbox → enable, and
> approve the two background items in System Settings → Login Items. Connection details
> for the local read-only endpoint (host, port, username, password regeneration) appear
> in the same Safe Mailbox pane; any IMAP client or agent on the machine can connect to
> 127.0.0.1:1143 with them to read the sanitized copies.
>
> About the helper's com.apple.security.network.server entitlement: the Safe Mailbox
> feature serves sanitized mail copies to the user's local AI tools over a
> loopback-only IMAP endpoint (bound to 127.0.0.1, loopback interface required,
> login with app-generated credentials). It is off by default, enabled only by the
> user in Settings, and accepts no inbound network connections from other machines.
> Nothing is transmitted to the developer; the app has no analytics.
>
> About other apps launching the helper: MCP clients (e.g. Claude Desktop) launch
> the configured server binary and speak JSON-RPC over stdin/stdout — the standard
> MCP mechanism — and only after the user pastes the snippet from MailSentry's
> Settings into the client's own config. The helper is sandboxed, signed with our
> Team ID, uses only public API, and gives agents less access, not more: sanitized
> reads, and no send/move/flag without per-action approval in the app.
>
> Demo account for review: agentakash305@gmail.com (IMAP: imap.gmail.com:993) with an
> app-specific password. SECURITY: generate a fresh app password at submission time and
> paste it ONLY into the App Store Connect review-notes field. This repo is public;
> credentials must never appear here.
> A demo video is attached; it shows the full test flow (shot list in this doc).

## Submission checklist (Connect side)

- [ ] App record created (bundle id com.akashsathish.mailsentry)
- [ ] Description / subtitle / keywords pasted from this doc
- [ ] Support + privacy policy URLs live (curl 200 before submitting)
- [ ] Privacy label: Data Not Collected
- [ ] Screenshots uploaded (list above)
- [ ] Demo video recorded per the shot list above and attached (or linked in review notes)
- [ ] Review notes pasted + fresh demo app password (Connect field only, never this repo)
- [ ] Export compliance: No
- [ ] Pricing: Free
- [ ] DSA trader status declared (non-trader) under Business → Agreements → Compliance
- [ ] Age rating questionnaire (expanded 2025/26 version; all content = None)
- [ ] Build uploaded from Xcode Organizer (Release, all targets 1.0/1)
