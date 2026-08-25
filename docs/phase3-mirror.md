# Phase 3 — Agent-Safe Mailbox (on-device mirror)

Status: **M0–M5 code complete, 2026-08-25** (M0 verdict PASS from launchd; M4 runtime + M5 Safe Mailbox settings tab, main-window halt banner, mirror activity log viewer). Next: M5 live smoke with a real destination account, then M6 hardening + soak. Ships in the same initial App Store submission as the detector and gateway (owner decision: one complete product; target early-mid Oct).

Deviations recorded during M2/M3 (both strengthen or simplify; spec wording above is authoritative otherwise):
- Preserved headers are stripped of invisible scalars, not just control characters. Detectors scan text leaves only, so a zero-width payload in a preserved Subject would otherwise reach agents undetected. Subjects are RFC 2047-decoded before the strip so encoded words can't smuggle invisibles past it.
- M4 process shape will be launchd `StartInterval=60` + `KeepAlive=false` with one cycle per launch and exit, not a long-running 60 s loop (supersedes the plist comment). Matches fresh-TLS-per-cycle, no sleep management, crash self-heals at the next interval; the flock still guards overlap from slow cycles.

## What it is

MailSentry continuously mirrors NEW inbox mail into a separate, low-privilege mail account (the "safe mailbox") the user creates at any provider. Per message: fetch read-only (BODY.PEEK) → sanitize (MessageSanitizer/VisibleText) → rebuild as clean text/plain RFC 5322 → IMAP APPEND into the safe account. Agents get credentials ONLY to the safe account: any agent, any client, physically cannot read raw mail. No servers.

Complements phase 2: gateway = sanitized read + approval-gated actions for MCP agents; mirror = sanitized read for everything else.

The mirror is also the privacy boundary. Give out an alias (Gmail `+tag`, iCloud alias, Hide My Email, custom domain) instead of your main address: that mail still lands in your real inbox as normal, but it is never mirrored and never returned by gateway read tools — agents can't see it. MailSentry doesn't create or manage aliases; it only decides what agents see.

**Precision rules:**
- Never claim "entirely on-device" unqualified: scanning happens on the Mac, but sanitized copies are stored in the user's own provider account. MailSentry operates no servers and receives nothing.
- The guarantee is read-isolation from the real account. Safe-account credentials can still send from, delete from, and read everything in THAT account; action-safety is the gateway's job, and the threat-model page says so.
- Sanitized does not mean trustworthy: only hidden-text vectors are removed; instructions in visible text pass through.
- Honest limits, stated in-app: Mac must be on, logged in, awake; up to 60 s lag; new mail only, INBOX only; no read/delete sync in either direction; attachments, HTML formatting, and link destinations are removed.
- Attribution is header-based and fails closed: the agent may see less than your inbox, never more. Mail without positive attribution to the main address (BCC'd mail, some mailing-list mail on providers that add no `Delivered-To`) stays private. State this in-app; never claim the agent sees "everything except aliases."

## Decisions (locked at design review, 2026-08-24)

- **Separate-account mode only.** Setup refuses source == destination (normalized: case, gmail.com/googlemail.com aliasing, Gmail dot-insensitivity). Runtime loop guard independent of config: skip any source message bearing `X-MailSentry-Mirrored`, plus a persisted LRU of recently mirrored Message-IDs.
- **Preserve** Message-ID, In-Reply-To, the full References chain, and raw Subject/From/To/Cc/Date (unfolded, control-stripped; headers are data). Agent replies thread correctly in the real world; crash-recovery dedup keys on Message-ID (the only header Gmail's IMAP SEARCH honors). Added headers: `X-MailSentry-Verdict` (clean|suspect|flagged), `X-MailSentry-Mirrored`, `X-MailSentry-Sanitized` (+ one-line visible banner when content was removed). Fallback ID when the source has none: `<mailsentry-mirror-{uidvalidity}-{uid}@mirror.invalid>`.
- Attachments dropped with a visible stub; oversize (>15 MB fetch gate) and not-analyzable messages become honest stub messages. Fail closed; never silently skip a message.
- APPEND with **no flags** (copies arrive unread). INTERNALDATE passed through only when it matches a strict RFC 3501 date-time shape (validate-or-omit; server data is never interpolated into a command unchecked). Built copies capped at 1 MB.
- **Watermark** per source mailbox `{uidvalidity, lastMirroredUID}`, advanced per message only AFTER APPEND OK. `inFlight` journal written before APPEND; unclean start → dedup against the destination's recent summaries by Message-ID. Failure direction is duplicate-not-gap, by design.
- UIDVALIDITY change on source → reset watermark to UIDNEXT−1 (fallback: max of UID SEARCH ALL) + append one notice message to the safe mailbox; never mass re-mirror.
- `UID SEARCH UID N:*` returns the highest existing UID when nothing is new (RFC 3501 range semantics) — client-side `uid > watermark` filter is mandatory; fixture pins it.
- Poll every 60 s; fresh TLS+LOGIN per cycle (deliberate trade against stale-session complexity); batch cap 50 messages/cycle (provider throttling); retry-then-stub on persistent APPEND failure; halt with an app-visible error rather than advancing past an unmirrored message.
- The mirror writes its own `Gateway/mirror-activity.log` (ActivityLog is single-process); FindingRecords deduped by fingerprint, new `source: .mirror`.
- Runs as a launchd agent: `SMAppService.agent(plistName:)` (NOT `.loginItem` — the helper lives in Contents/Helpers), plist embedded at `Contents/Library/LaunchAgents/com.akashsathish.mailsentry.mirror.plist`, `BundleProgram` pointing at the existing helper, mode selected via `MAILSENTRY_MODE=mirror` environment variable. Single-instance via flock on `Gateway/mirror.lock`.

### Private-alias channel (owner decision, 2026-08-24)

- **Default-private attribution.** A message is agent-visible ONLY when positively attributed to the configured main address: the normalized main address appears in `To`, `Cc`, or `Delivered-To`. Everything else — alias-addressed, BCC'd, unattributable — is skipped by the mirror and filtered from gateway reads. Fail closed: ambiguity means private.
- **Normalization for attribution** reuses the source==destination rules (case, googlemail.com aliasing, Gmail dot-insensitivity) with one deliberate exception: plus-tags are NOT stripped. `user+tag@` is an alias channel by definition, so it never matches the main address.
- **Config = main address + optional alias list.** Main address defaults to the account address in `GatewayAccount`, user-overridable. The alias list is not required for privacy (default-private already excludes unlisted aliases); it exists for labeling — status UI can show "N messages kept private" per alias — and setup validation (an alias equal to the normalized main address is rejected).
- **One shared implementation.** A pure `AddressAttribution` function in GatewayCore, used by both MirrorEngine (skip before fetch/sanitize where headers allow, otherwise after header fetch) and gateway ReadTools. `list_messages`/`search_messages` drop non-attributed messages from results; `get_message` on one returns not-found (existence is not leaked). Enforcement lives in the gateway/mirror processes; agents never hold real-inbox credentials.
- Skipped-by-attribution messages advance the watermark normally (they are deliberately private, not failures) and are counted in `mirror-activity.log` without recording sender/subject.

## Task order

M0 spec + launchd probe (this doc; probe from the launchd-spawned context — G1 validated the Claude-Desktop launcher, launchd is a different context) → M1 IMAP APPEND/UIDNEXT/INTERNALDATE → M2 MirrorMessageBuilder (+ corpus invariant: every rebuilt message must itself scan clean) → M2a `AddressAttribution` in GatewayCore + applied in gateway ReadTools (ships privacy for MCP agents before the mirror exists; fixtures: plus-tag, dot-variant, Delivered-To-only, BCC, list mail) → M3 MirrorState/MirrorEngine incl. attribution skip (two-transport scripted tests) → M4 helper `--mirror` runtime + second credential slot → M5 setup/status UI incl. main address + alias list (+ "kept private" counts) → M6 hardening + live soak (submission gate together with the phase 2 soak).

## M0 probe findings

**Verdict: PASS on all three checks — M4+ unblocked (2026-08-25).** Probe ran from the
launchd-spawned context (ppid=1, `MAILSENTRY_MODE=mirror`, sandbox container
`com.akashsathish.mailsentry.gateway`), registered via `SMAppService.agent` and approved
in System Settings → Login Items:

- `keychain: PASS` — access group reachable (item-not-found, distinct from
  errSecMissingEntitlement; no account was saved at probe time)
- `app-group: PASS` — nonce write/read-back in the group container
- `tls: PASS` — greeting from imap.mail.me.com:993

Probe scaffolding (runMirrorProbe + the DEBUG Settings section) deleted after this
verdict, same as G1.

## M6 soak checklist (submission gate, together with the phase 2 G8 soak)

Multi-day, real accounts, mirror enabled, results recorded here before submission. Watch
`mirror-activity.log` via the app's Activity tab (Mirror log).

- [ ] Normal flow: inbound mail to the main address appears sanitized in the safe mailbox ≤60 s; threading headers preserved (reply from an agent to a mirrored message threads correctly in the real mailbox).
- [ ] Privacy: mail to a plus-alias and a BCC'd message never appear in the safe mailbox; kept-private counts increment; nothing about them (sender/subject) in the activity log.
- [ ] Oversize: a >15 MB message arrives as an honest stub, watermark advances.
- [ ] Sleep/wake: close the lid mid-hour; cycles resume after wake with no gap and no duplicate beyond the designed duplicate-not-gap window.
- [ ] Network drop mid-cycle: disconnect Wi-Fi during a cycle; halt or clean retry, `lastError` (if any) surfaces in Settings + main-window banner, clears on the next good cycle.
- [ ] Crash recovery: `kill -9` the helper between journal write and APPEND (or simulate via a long cycle); next cycle dedups against the destination — duplicate-not-gap holds.
- [ ] Overlap guard: a slow cycle plus the 60 s interval never produces two concurrent cycles (flock; check the activity log for interleaved cycles).
- [ ] Misconfiguration: point destination at the source account via keychain edit → mirroring halts with the app-visible error; fixing config clears it.
- [ ] Provider throttling: a burst of 60+ new messages drains in batches of ≤50/cycle with no halt.
