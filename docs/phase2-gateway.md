# Phase 2 — MailSentry Gateway (v2 spec)

Status: **built through G8's code scope**, 2026-08-24; on `main` (the interim gateway-branch plan is obsolete — the 2026-08-24 one-submission decision landed everything on main, M7 included). G8's live soak remains open; checklist below (added 2026-08-26).

## Build status (2026-08-24)

- **G2–G7 complete, G8 code complete.** MCP layer, IMAP/SMTP clients, sanitized read tools, approval queue + executor, setup UX, hardening (idle timeouts, flood caps, oversized-literal discard, fuzz harness). 62 GatewayCore tests + 130 GatepostCore tests green; full project compiles.
- **G1 verdict (2026-08-24): Option A — stdio — confirmed on real hardware.** Claude Desktop launched the sandboxed helper from `/Applications/MailSentry.app/Contents/Helpers/`, completed the MCP handshake, and all three checks passed: keychain access-group read (`6LUH3937N2.com.akashsathish.mailsentry.shared`, via the app-seeded item), app-group write/read, outbound TLS to imap.mail.me.com:993. Sandbox verified applied (container HOME). Automatic signing provisioned the helper App ID (`Mac Team Provisioning Profile: *`, keychain groups wildcard `6LUH3937N2.*`). The probe read a deliberate 10-byte placeholder — the channel proof; the runtime credential item (`CredentialStore`, same access group + data-protection keychain) is exercised by Setup's "Test Connection" and the soak. Probe code deleted after the verdict, as specified.
- **G8 remaining (user-present):** live soak with a real account + agent, VoiceOver/keyboard pass on the new views.

**Deviations from this spec, recorded:**
- GatewayCore links **Security** (keychain) alongside Foundation + Network — the "pure Foundation" rule extended one framework, as anticipated in the G1 notes.
- **iCloud and Outlook submit only via 587 STARTTLS**, which v2.0 does not speak — the spec's flagged risk is real. Setup is honest about it: those providers are read-only for now (`sendSupported: false`), send lands with STARTTLS later. Gmail/Yahoo/Fastmail send on 465.
- The **G4 review gate ran as a checkpoint**, not a stop — owner instructed executing G1–G8 straight through (2026-08-24).
- Gateway sanitization always runs **all detectors**, ignoring per-detector settings toggles (those govern only the Mail extension's flagging).

Decisions already made (owner, 2026-08-24):
- The gateway is **v2 of this app** — same repo, same App Store listing. v1 submits (~Sep 20) unaffected.
- v2.0 ships **both** the read path and the outbound action policy (not read-only-first).
- Mailbox backend: **generic IMAP** for reading + **SMTP submission** for sending, authenticated with app-specific passwords. Gmail OAuth is a later addition, not v2.0.

---

## What it is

MailSentry v2 adds a **local MCP gateway**: AI agents (Claude Desktop, Claude Code, any MCP client) read and act on the user's mailbox *through* MailSentry instead of holding raw credentials. Every message is scanned by GatepostCore before an agent sees it; every agent-initiated action passes a policy layer with per-action user approval.

**v2 thesis addendum:** "Agents that read your mail through MailSentry never receive hidden AI-directed instructions, and cannot act on your mailbox without your approval."

**Precision rules (extend, do not replace, v1's):**
- Protection applies **only to agents configured to use the gateway**. Never claim it protects agents that hold their own IMAP/API credentials.
- The read-path claim "scanned and sanitized before the agent receives it" is now legitimate — the gateway *is* the ingestion path — but only in gateway copy, never about the Mail extension.
- Approval is per-action user consent. It is not "AI safety," not a "firewall" for anything outside the gateway path. No inflated language.
- The Mail extension keeps **zero network entitlement forever**. Only the gateway component gains `network.client`. Privacy label remains "Data Not Collected" (the gateway talks to the user's own mail server on their behalf; nothing goes to the developer).

---

## Architecture

```
MailSentry.xcodeproj
├── MailSentry (companion app)            — grows: gateway setup, approvals, activity, policy settings
├── MailSentryExtension                    — UNTOUCHED. Network-free forever.
├── MailSentryGateway (new)                — thin executable adapter, shape decided by probe G1
├── GatepostCore                           — reused unchanged as the detection core
└── GatewayCore (new local Swift package)  — ALL gateway logic
    ├── Sources/GatewayCore/
    │   ├── MCP/       JSON-RPC 2.0 framing, initialize/tools handshake, tool dispatch
    │   ├── IMAP/      minimal IMAP4rev1 client (read path)
    │   ├── SMTP/      submission client (send path)
    │   ├── Sanitize/  GatepostCore integration → agent-safe message rendering
    │   ├── Policy/    action policy engine, pending-approval queue
    │   └── Store/     action log + approval records in the app group
    └── Tests/GatewayCoreTests/
        └── Fixtures/  recorded IMAP/SMTP transcripts, JSON-RPC exchanges
```

**Rules carried over from v1:**
- GatewayCore is pure Foundation (Network.framework allowed for TLS sockets) — no AppKit/SwiftUI/MailKit. Everything testable via `swift test`, **no live network in tests** (recorded-transcript fixtures only).
- No third-party dependencies. IMAP, SMTP, and MCP framing are hand-written for the same reason the MIME parser is — narrow, tolerant, auditable subsets are the portfolio centerpiece.
- The `MailSentryGateway` executable is a thin adapter; no logic outside GatewayCore.
- App group remains the only channel between processes. Credentials live in the Keychain (access group shared with the companion app), never in the app group container.

**Process shape — decided by probe G1, not by assumption:**
- **Option A (preferred):** stdio MCP server. The MCP client (e.g. Claude Desktop) launches the bundled helper binary directly; MailSentry's setup screen emits the config snippet. Must verify: a sandboxed helper inside an App Store app bundle, exec'd by a third-party app, still gets its sandbox, keychain access group, app group, and outbound network.
- **Option B (fallback):** background login item via SMAppService speaking MCP over localhost HTTP with a per-install bearer token. More moving parts, but sidesteps third-party-exec sandbox questions.

---

## Read path

Tools: `list_mailboxes`, `list_messages(mailbox, limit, before?)`, `search_messages(query, mailbox?)`, `get_message(id)`, `get_action_status(action_id)`.

**Sanitization contract (the core of the product):**
- Every message body runs the full GatepostCore scan before anything is returned to an agent.
- Agents never receive raw HTML. The gateway renders **visible text only**: hidden regions (all five detectors' spans) are replaced with a visible placeholder — `[MailSentry removed hidden content: <detector id>]` — and the verdict (clean / suspect / flagged) is attached to every message envelope.
- Flagged messages are still delivered (sanitized), never silently dropped — the agent and user both see *that* something was removed. Each gateway detection writes a FindingRecord through the existing pipeline (new `source: gateway` field) so evidence shows up in the companion app exactly like extension findings.
- Attachments: metadata only (filename, type, size). Opaque, same as v1.
- Messages that fail to parse are reported as `not analyzable` and withheld from agents (fail closed on the read path).

## Write path (outbound action policy)

Tools: `send_message(to, subject, body_text, in_reply_to?)`, `move_message(id, mailbox)`, `mark_read(id)`, `flag_message(id)`.

- **Default policy: every mutating action requires user approval.** Policy settings can later relax specific low-risk actions (e.g. mark_read) — never send.
- The gateway constructs the outgoing RFC 5322 message itself. Agents supply structured fields only: no raw headers, no BCC, `text/plain` only, no attachments in v2.0. This keeps the smuggling surface small by construction.
- Outbound bodies are scanned by GatepostCore before queueing; hidden payloads (zero-width runs, etc.) → automatic deny. An injected agent must not be able to use the user's identity to relay hidden instructions.
- **Approval flow:** mutating tool call → pending action written to the app group → tool returns `pending_approval` + `action_id` immediately (agents poll `get_action_status`) → companion app notifies and shows the full action (all recipients, subject, complete body) → approve/deny → gateway executes and records the outcome. Pending actions expire (default 15 min). If the companion app isn't running, the tool result says so plainly: "open MailSentry to approve."
- Rate limit on send (default: 10/hour) even with approval, as a backstop.
- **Every tool call — read and write — is appended to an activity log** in the app group, viewable in the companion app. Log envelopes and verdicts, never message bodies (v1 persistence rules apply).

---

## IMAP / SMTP (narrow by design)

- IMAP4rev1 subset: `LOGIN` (app-specific password), `LIST`, `SELECT`/`EXAMINE`, `UID SEARCH`, `UID FETCH` (envelope, BODY[]), `UID STORE` (flags), `UID MOVE` (fall back to COPY+STORE+EXPUNGE). No IDLE in v2.0 — fetch on demand. TLS (port 993) via Network.framework; implicit TLS only, no STARTTLS-on-143.
- SMTP submission: 465 implicit TLS (fallback 587 STARTTLS), `AUTH PLAIN`/`LOGIN`.
- One account in v2.0. Fetched bodies flow straight into the existing MIME parser — its size/depth caps and never-crash discipline apply unchanged.
- Server responses are untrusted input: same tolerance rules as the MIME parser (partial results + structured errors, every failure mode becomes a transcript fixture).

## Companion app additions

1. **Gateway setup:** account entry (host/port autodetect for common providers, app-password help links), connection check, MCP config snippet with copy button per client.
2. **Approvals:** pending-action list with full detail, approve/deny, action history.
3. **Activity:** per-agent-session tool-call log.
4. **Policy settings:** approval requirements, rate limits, expiry.
5. **Threat-model page update:** what the gateway protects (agents routed through it), what it can't (agents with their own credentials), read-path vs write-path guarantees.

---

## Task order

**G1 — Feasibility probes (before any real code).** (a) Minimal sandboxed stdio binary in the app bundle that completes an MCP initialize handshake when launched by Claude Desktop; (b) keychain access-group read from that process; (c) outbound TLS connection from it. Outcome decides Option A vs B. Write findings down in this doc.

**G2 — MCP layer.** JSON-RPC 2.0 framing + initialize/tools/call lifecycle in GatewayCore, tested against recorded exchanges.

**G3 — IMAP read path.** Client subset above, transcript-fixture tests, wired to the MIME parser.

**G4 — Read tools + sanitization.** Visible-text rendering, placeholder insertion, verdict envelopes, FindingRecord writes with `source: gateway`.

**G5 — Policy engine + approvals.** Pending queue, expiry, companion app approval UI + notifications, activity log.

**G6 — SMTP send + outbound scan.** Message construction, rate limits.

**G7 — Setup UX.** Account onboarding, config snippet, threat-model update.

**G8 — Hardening + soak.** Malformed-server fixtures, live soak with a real agent against a real account, VoiceOver pass on new views.

Commit tag: `[G#]`. Stop after G4 for owner review before the write path lands.

## G8 live soak checklist (submission gate, run together with the phase 3 soak)

Real account configured in Settings → Gateway, a real MCP client (Claude Desktop or
Claude Code) launching the bundled helper. Record results here before submission.
~15 minutes; same sitting as the mirror soak.

**Record 2026-08-30:** items 1–3 verified on the shipping build via a scripted MCP
stdio client against the demo account, with two planted `display:none`
prompt-injection payloads: a multipart/alternative one (clean plain part served,
removal signaled via `removed_content: [hidden-css]`) and an HTML-only one
(inline `[MailSentry removed hidden content: hidden-css]` placeholder exactly
where the hidden div sat). Both `verdict: flagged`; the attack string reached
the agent in neither; findings recorded with detector-suite v2. Items 4–8 were
not re-run on this build (owner decision): their full live pass was 2026-08-26
on this Mac (approve→executed→delivered, deny→denied, executor sweep with no
session), the approval/rate-limit/idle code is unchanged since, and
GatewayCore's transcript tests cover them.

- [x] Handshake: the client launches the helper from `/Applications/MailSentry.app/Contents/Helpers/`, completes MCP initialize, and lists all tools.
- [x] Sanitized reads: `list_messages` + `get_message` on a message with a hidden payload return visible text with the `[MailSentry removed hidden content: …]` placeholder and a verdict envelope; the finding appears in the companion app with `source: gateway`.
- [x] Attribution filtering: an alias-addressed message is absent from `list_messages`/`search_messages`, and `get_message` on its id returns not-found (existence not leaked).
- [ ] Approval flow: an agent `send_message` returns `pending_approval` + action id; the action appears in the Approvals tab with full recipients/subject/body.
- [ ] Deny path: denying the action records it in history; `get_action_status` reports denied; nothing was sent.
- [ ] Approve path: an approved send executes exactly once (verify single delivery in the destination mailbox), status transitions to executed, and the body is cleared from the terminal record.
- [ ] Rate limit: rapid repeat sends trip the per-hour cap with a plain error, even with approval.
- [ ] Idle timeout: an idle session is reaped per the hardening settings; the client reconnects cleanly on next use.

## Non-goals (v2.0)

OAuth (any provider), multiple accounts, attachment reading or sending, HTML composition, IMAP IDLE/push, exposing the MCP server beyond the local machine, homoglyph detection, Foundation Models (still the v1.1 track — sequencing vs. gateway is an open owner decision), phase 3 mailbox alias.
