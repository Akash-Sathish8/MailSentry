# App Store metadata: MailSentry 1.1

Everything App Store Connect needs, drafted under the CLAUDE.md precision rules. Copy from
here verbatim; do not improvise claims in Connect. Rewritten 2026-12-20 for 1.1 (build 4,
the v2 branch): Safe Mailbox removed, agents read from the extension's scrubbed store,
on-device model check, agent actions off until allowed. The only value not in this doc is
the demo app password, which stays in Connect's review-notes field only.

## Identity

- **Name:** MailSentry
- **Subtitle** (30 chars max): `Hidden-text scanner for Mail`
- **Category:** Utilities
- **Price:** Free (confirmed 2026-08-26)
- **Copyright:** © 2026 Akash Sathish (set in project; Connect field should match)
- **Version:** 1.1 (build 4)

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
> • On Macs with Apple Intelligence: an on-device language-model check for text written
>   to an AI assistant. It runs on your Mac with Apple's Foundation Models framework; on
>   other Macs MailSentry uses its rule-based detectors only.
>
> FOR AI AGENT USERS
> Connect AI agents (like Claude) through MailSentry's local gateway instead of handing
> them your mailbox password. Agents read a scrubbed copy of your new mail, with hidden
> content removed and text the rules recognize as aimed at AI assistants taken out; a message the on-device
> check flags is withheld from them. Agent actions (sending, moving, flagging) are off
> until you allow them, and each one waits for your explicit approval. Agents see only
> mail addressed to your main address; mail to your aliases stays private.
>
> HONEST LIMITS
> • The Mail extension scans new messages processed by Apple Mail after you enable it; it
>   cannot scan your existing inbox, and it is not a firewall: apps holding their own mail
>   credentials read your mail directly, outside MailSentry's control.
> • Detection scanning happens on your Mac. The gateway connects only to your own mail
>   provider, and only for actions you approve; MailSentry operates no servers and
>   receives nothing.
> • The detectors miss some attacks, especially instructions written as ordinary
>   requests with no AI addressed, and occasionally flag normal mail.
> • Quarantine is best-effort (moves flagged mail to Junk); sanitized does not mean
>   trustworthy; some instructions written in visible text pass through.
> • Nothing is collected: no analytics, no accounts, and the Mail extension has no network
>   access at all.

Banned phrasings (never use in any Connect field): "firewall", "every incoming email",
"blocks AI agents", "military-grade"/"bulletproof", and never "entirely on-device" in a
sentence that covers the gateway.

## Keywords (100 chars max)

`email,security,prompt injection,AI,agent,hidden text,scanner,mail extension,MCP,privacy`
(87 chars; verify in Connect, commas count. `phishing` was removed 2026-08-26: the app
deliberately does no phishing/spam detection, so the keyword was both a guideline 2.3.7
risk and a precision-rule violation. Do not reintroduce it.)

## URLs

- **Support URL:** https://github.com/Akash-Sathish8/MailSentry/issues (repo public as of 2026-08-26)
- **Privacy Policy URL:** https://akash-sathish8.github.io/MailSentry/privacy.html (GitHub Pages, main:/docs; also linked in-app under Settings → General → About)
- **Marketing URL** (optional): none

## What's New in 1.1

> • New on-device check: on Macs with Apple Intelligence, MailSentry uses Apple's
>   on-device language model to spot text written to an AI assistant, in addition to its
>   rule-based detectors. Nothing leaves your Mac.
> • AI agents now read a scrubbed copy of your new mail kept on your Mac, instead of
>   logging in to your mail server. Messages the on-device check flags are withheld
>   from them.
> • Agent actions (send, move, flag, mark read) are off until you allow them in
>   Approvals, and still need your approval one by one.
> • Removed the Safe Mailbox: MailSentry no longer runs any background service or
>   listens on any port.
> • After updating, quit and reopen Mail so it loads the new extension.

## Privacy

- **Privacy label:** Data Not Collected (truthful: no analytics SDK, nothing reaches the
  developer; extension has no network entitlement; the on-device model runs locally;
  helper's network use is solely the user's own IMAP/SMTP servers, for approved actions,
  with user-supplied credentials stored in the local keychain).
- **Privacy policy text** (host at the URL above):

> **MailSentry Privacy Policy**
>
> MailSentry does not collect, transmit, or receive any data. There are no analytics, no
> accounts, and no servers operated by the developer.
>
> Message scanning happens on your Mac. The Mail extension has no network access by
> construction (it holds no network entitlement). On Macs with Apple Intelligence, an
> additional check runs Apple's on-device language model on your Mac; no message text
> leaves your Mac for it. Short, sanitized evidence excerpts of flagged content are
> stored on your Mac in the app's private container.
>
> If you set a main address for AI agents, the extension also keeps a scrubbed copy
> (hidden content removed) of new mail addressed to that address, on your Mac, so
> connected agents can read it through MailSentry. These copies follow the retention
> setting, and you can erase them, with all other history, at any time in Settings.
>
> If you set up the agent gateway's actions, your mail credentials are stored only in
> the macOS keychain on your Mac and are used only to connect directly to your own mail
> provider. Nothing is ever sent to the developer.
>
> Contact: akakash.sathish@gmail.com

## Export compliance

`ITSAppUsesNonExemptEncryption = NO` is set in the project (standard TLS only, exempt).
Answer "No" to the non-exempt encryption question at upload.

## Screenshots (1280×800 or 2880×1800; shot list in capture order)

1.1: delete the 1.0 "Safe Mailbox" screenshot in Connect (the feature is gone); the other
six still show the shipping app.

Seed real-looking data first (send test messages with payloads; run one gateway session).

1. **Evidence view**: the centerpiece. A flagged message open in the detail pane: hidden
   span highlighted, detector name, confidence badge, raw MIME disclosure collapsed.
2. **Findings list**: several findings with red/orange dots, status banner "Active".
3. **Message flagged in Apple Mail**: Mail inbox with the red background/flag applied.
4. **Approvals tab**: one pending send with full body visible + Approve/Deny, plus history.
5. **Gateway settings**: account form + MCP config snippet (redact real address).
6. **Onboarding threat screen**: the "Email is untrusted input to AI systems" explainer.

## Demo video (required — attach in App Store Connect or link in review notes)

Reviewers often cannot easily test Mail-extension apps (2.1 "unable to verify
functionality" is the most likely real-world rejection). One continuous screen
recording defuses it and shows the helper-exec flow as user-configured. The existing
`demo/` video shows the removed Safe Mailbox and must be re-cut before use. Four shots,
in order:

1. Mail → Settings → Extensions → enabling MailSentry.
2. "Create Test Message" in onboarding → the message arriving flagged in the inbox.
3. The finding's evidence view (hidden text made visible, detector + confidence).
4. Gateway setup: config snippet copied into an MCP client, an agent action landing
   in Approvals, and the approve/deny click.

Same redaction rules as screenshots: demo account only, no personal mail, password
fields hidden.

## App Review notes (paste into the Review Notes field)

> MailSentry has three cooperating pieces, all in this one app:
>
> 1. A Mail extension (MEMessageActionHandler) that scans new messages Apple Mail
>    downloads and flags ones containing hidden text aimed at AI assistants. It is
>    sandboxed with NO network entitlement. On Macs with Apple Intelligence it also runs
>    an on-device Foundation Models check after Mail has its decision; without Apple
>    Intelligence it uses its rules only.
> 2. A companion app that shows the evidence for each finding and the Approvals queue.
> 3. An embedded helper (Contents/Helpers), optional and user-configured: an MCP stdio
>    server that AI agent apps (e.g. Claude Desktop) launch. Agents read a scrubbed copy
>    of mail addressed to the user's main address that the extension keeps in the app
>    group; reading needs no mail login and no network.
>
> Changed in 1.1: the Safe Mailbox is gone. The app installs no background items, listens
> on no port, and holds no com.apple.security.network.server entitlement. Agent actions
> (send, move, flag, mark read) are hidden from agents until the user turns on "Allow
> agent actions" in the Approvals tab (it expires after 15 minutes or 10 actions), and
> every action still waits for the user's approval in the app.
>
> Why the app asks for mail credentials: only to carry out actions the user approves. The
> helper connects directly to the user's own IMAP/SMTP servers (TLS, ports 993/465) using
> an app-specific password the user creates. Credentials are stored only in the keychain
> (shared access group between app and helper), never in files, never transmitted
> anywhere except the user's own mail server. No developer servers exist; the privacy
> label "Data Not Collected" is accurate because nothing ever reaches the developer.
>
> To test the Mail extension: add any IMAP account to Apple Mail, then Mail → Settings →
> Extensions → enable MailSentry. Use the app's onboarding "Create Test Message" button to
> send yourself a benign message containing hidden zero-width characters; when Mail
> downloads it, it is flagged and appears in the app's Findings list.
>
> To test the gateway (optional): Settings → Gateway, set the main address to the Mail
> account you are testing with and copy the config snippet into an MCP client such as
> Claude Desktop; the agent can then list and read new mail to that address. To test
> actions, enter the demo account below, press Test Connection, and turn on "Allow agent
> actions" in Approvals.
>
> About other apps launching the helper: MCP clients (e.g. Claude Desktop) launch
> the configured server binary and speak JSON-RPC over stdin/stdout — the standard
> MCP mechanism — and only after the user pastes the snippet from MailSentry's
> Settings into the client's own config. The helper is sandboxed, signed with our
> Team ID, uses only public API, and gives agents less access, not more: scrubbed
> reads, and no send/move/flag without per-action approval in the app.
>
> Demo account for review: agentakash305@gmail.com (IMAP: imap.gmail.com:993) with an
> app-specific password (kept in this field from 1.0; SECURITY: never in this repo).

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
- [ ] Build uploaded (Release, all targets 1.1/4)
- [ ] 1.1: Safe Mailbox screenshot deleted; What's New pasted
