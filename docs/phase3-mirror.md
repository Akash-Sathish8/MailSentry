# Phase 3 — Agent-Safe Mailbox (on-device mirror)

Status: **M0 in progress**, 2026-08-24. Ships in the same initial App Store submission as the detector and gateway (owner decision: one complete product; target early-mid Oct).

## What it is

MailSentry continuously mirrors NEW inbox mail into a separate, low-privilege mail account (the "safe mailbox") the user creates at any provider. Per message: fetch read-only (BODY.PEEK) → sanitize (MessageSanitizer/VisibleText) → rebuild as clean text/plain RFC 5322 → IMAP APPEND into the safe account. Agents get credentials ONLY to the safe account: any agent, any client, physically cannot read raw mail. No servers.

Complements phase 2: gateway = sanitized read + approval-gated actions for MCP agents; mirror = sanitized read for everything else.

**Precision rules:**
- Never claim "entirely on-device" unqualified: scanning happens on the Mac, but sanitized copies are stored in the user's own provider account. MailSentry operates no servers and receives nothing.
- The guarantee is read-isolation from the real account. Safe-account credentials can still send from, delete from, and read everything in THAT account; action-safety is the gateway's job, and the threat-model page says so.
- Sanitized does not mean trustworthy: only hidden-text vectors are removed; instructions in visible text pass through.
- Honest limits, stated in-app: Mac must be on, logged in, awake; up to 60 s lag; new mail only, INBOX only; no read/delete sync in either direction; attachments, HTML formatting, and link destinations are removed.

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

## Task order

M0 spec + launchd probe (this doc; probe from the launchd-spawned context — G1 validated the Claude-Desktop launcher, launchd is a different context) → M1 IMAP APPEND/UIDNEXT/INTERNALDATE → M2 MirrorMessageBuilder (+ corpus invariant: every rebuilt message must itself scan clean) → M3 MirrorState/MirrorEngine (two-transport scripted tests) → M4 helper `--mirror` runtime + second credential slot → M5 setup/status UI → M6 hardening + live soak (submission gate together with the phase 2 soak).

## M0 probe findings

_Pending: register the agent, approve in System Settings, collect results here. Gate: no M4+ until keychain/app group/TLS all pass from the launchd context._
