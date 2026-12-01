# Phase 3 — Agent-Safe Mailbox (on-device mirror)

> **REMOVED 2026-12-01 (build 3, owner decision).** Kept as history; none of this ships.
> The gateway already sanitizes on read, so the mirror mainly served agents that speak
> only IMAP, at the cost of a second copy of the mail, two background items, and a local
> server. Default-private address attribution survives in the gateway
> (`GatewayCore/Sources/GatewayCore/Policy/AddressAttribution.swift`).
> Correction: "physically cannot read raw mail" below overclaims. It held only for agents
> whose sole route to mail was the safe-mailbox credentials; an agent with Full Disk
> Access can read Apple Mail's local store directly.

Status: **M7 code complete, 2026-08-25** (M7a–M7g: local safe mailbox replacing the external account — owner decision 2026-08-25 supersedes separate-account mode; external-destination code removed, git history preserves it). Next: live smoke (enable in Settings, agent read via imaplib), then the compressed soak below, then submission packaging. One product — detector + gateway + safe mailbox — in one submission (~Sep 5–8 target).

Deviations recorded during M2/M3 (both strengthen or simplify; spec wording above is authoritative otherwise):
- Preserved headers are stripped of invisible scalars, not just control characters. Detectors scan text leaves only, so a zero-width payload in a preserved Subject would otherwise reach agents undetected. Subjects are RFC 2047-decoded before the strip so encoded words can't smuggle invisibles past it.
- M4 process shape will be launchd `StartInterval=60` + `KeepAlive=false` with one cycle per launch and exit, not a long-running 60 s loop (supersedes the plist comment). Matches fresh-TLS-per-cycle, no sleep management, crash self-heals at the next interval; the flock still guards overlap from slow cycles.

## What it is

MailSentry continuously mirrors NEW inbox mail into a **local safe mailbox on this Mac**. Per message: fetch read-only (BODY.PEEK) → sanitize (MessageSanitizer/VisibleText) → rebuild as clean text/plain RFC 5322 → append into `Gateway/SafeMailbox/` in the app group. A localhost-only IMAP server (the helper's imapd mode, 127.0.0.1:1143, app-generated credentials — the Proton Mail Bridge pattern) serves the store read-only. Agents get those credentials ONLY: any agent, any IMAP client, physically cannot read raw mail — and cannot change or send anything through the safe mailbox either. No account to create, no servers, and sanitized copies never leave the Mac.

### Local safe mailbox architecture (M7)

```
mirror agent (launchd, 60 s one-shot)          imapd agent (launchd, KeepAlive)
  source IMAP → sanitize → LocalMailStore ──→    serves Gateway/SafeMailbox/ read-only
                (append under flock)              on 127.0.0.1:1143, LOGIN required
```

Cross-process concurrency contract (mirror writes while imapd reads, separate processes):
- Single writer (the mirror, flock on `SafeMailbox/store.lock`); readers hold nothing.
- `messages/<uid>.eml` files are immutable once published; UIDs are monotonic and never reused.
- `index.json` is rewritten whole via atomic rename — a reader sees the old index or the new one, never a torn one. eml is written before the index that references it; a crash between leaves an invisible orphan, overwritten on the retried append.
- imapd re-reads the index per SELECT/EXAMINE/STATUS and holds that snapshot for the session. Pruning (500 messages / 90 days) publishes the shrunken index before deleting files; a stale snapshot FETCHing a pruned UID legally gets an empty response.
- Corrupt/missing index rebuilds EMPTY with a strictly increasing UIDVALIDITY (sidecar survives corruption), so clients discard stale UIDs instead of misreading them.

Credentials: username `agent` + a 160-bit base32 password generated on first enable, stored in the keychain's third slot, shown in Settings with copy buttons. The imapd LOGIN check re-reads the keychain per attempt (constant-time compare), so Regenerate Password applies at the next login without a restart. Client literals are capped at 64 KB; the listener binds 127.0.0.1 AND requires the loopback interface, caps connections at 32, and reaps sessions idle 15 min. Port conflicts retry in-process with 30 s backoff (never a nonzero exit under KeepAlive) and surface via `Gateway/imapd-state.json`.

M7d probe verdict (M0/G1 convention, scaffolding deleted): **PASS 2026-08-25** — the signed sandboxed helper binds 127.0.0.1:1143 with `com.apple.security.network.server`; python imaplib completes greeting, wrong-password refusal, LOGIN/SELECT/SEARCH/STATUS against the real store.

Complements phase 2: gateway = sanitized read + approval-gated actions for MCP agents; mirror = sanitized read for everything else.

The mirror is also the privacy boundary. Give out an alias (Gmail `+tag`, iCloud alias, Hide My Email, custom domain) instead of your main address: that mail still lands in your real inbox as normal, but it is never mirrored and never returned by gateway read tools — agents can't see it. MailSentry doesn't create or manage aliases; it only decides what agents see.

**Precision rules (updated for M7):**
- The mirror's copies never leave the Mac — with M7 this claim is truthful and used in-app. The gateway's claims stay qualified as before (it still connects to the provider, and approved sends leave the machine by definition).
- The guarantee is read-isolation from the real account, and (new with M7) the safe mailbox itself is read-only for agents: no send, delete, or flag changes through it. Action-safety remains the gateway's job.
- Sanitized does not mean trustworthy: only hidden-text vectors are removed; instructions in visible text pass through.
- Honest limits, stated in-app: Mac must be on, logged in, awake — both for mirroring AND for agents to read the safe mailbox; up to 60 s lag; new mail only, INBOX only; no read/delete sync in either direction; attachments, HTML formatting, and link destinations are removed; the safe mailbox retains at most 500 messages / 90 days.
- Attribution is header-based and fails closed: the agent may see less than your inbox, never more. Mail without positive attribution to the main address (BCC'd mail, some mailing-list mail on providers that add no `Delivered-To`) stays private. State this in-app; never claim the agent sees "everything except aliases."

## Decisions (locked at design review 2026-08-24; amended 2026-08-25)

> **Amendment 2026-08-25:** separate-account mode is superseded by the local
> safe mailbox above. Items below referencing the external destination now
> apply to `LocalMailStore` (watermark, crash dedup, UIDVALIDITY notice,
> batch caps) or are void by construction (source==destination refusal —
> there is no destination account; APPEND flags — the local store has none).

- ~~**Separate-account mode only.**~~ Superseded (see amendment). The runtime loop guard survives unchanged: skip any source message bearing `X-MailSentry-Mirrored`, plus a persisted LRU of recently mirrored Message-IDs.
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

## M6/M7 soak checklist (submission gate, together with the phase 2 G8 soak)

Real source account, mirror + imapd enabled, an agent-side imaplib session in play,
results recorded here before submission. Watch `mirror-activity.log` via the app's
Activity tab (Mirror log); safe-mailbox reads via python imaplib against 127.0.0.1.

**PASSED 2026-08-30** (demo source account, conducted via `scripts/soak/soak.py`).
Ten items passed in one sitting (evidence `~/MailSentrySoak/2026-08-30-1123`);
Login Items disable and network drop passed as same-day single-item reruns
(`…-1203`, `…-1207`) after two harness calibration fixes — a 250 ms poll losing
imapd's ~100 ms rebind race, and grading recovery on the deliberately-failed
mid-outage cycle. No product code changed between the sitting and the reruns.

- [x] Normal flow: inbound mail to the main address appears sanitized in the safe mailbox ≤60 s (verified over IMAP from an agent-side session); threading headers preserved (reply from an agent to a mirrored message threads correctly in the real mailbox).
- [x] Privacy: mail to a plus-alias and a BCC'd message never appear in the safe mailbox; kept-private counts increment; nothing about them (sender/subject) in the activity log.
- [x] Oversize: a >15 MB message arrives as an honest stub, watermark advances.
- [x] Write-while-read: an imaplib session stays open across a mirror cycle that appends; the old snapshot stays consistent, re-EXAMINE shows the new mail.
- [x] Sleep/wake: close the lid mid-hour; cycles resume after wake with no gap and no duplicate beyond the designed duplicate-not-gap window; an open agent session survives wake or reconnects cleanly (watch for App Nap starving the listener).
- [x] Network drop mid-cycle: disconnect Wi-Fi during a cycle; halt or clean retry, `lastError` (if any) surfaces in Settings + main-window banner, clears on the next good cycle. The safe mailbox stays readable throughout — it needs no network.
- [x] Crash recovery: `kill -9` the mirror helper between journal write and append; next cycle dedups against the store — duplicate-not-gap holds.
- [x] Overlap guard: a slow cycle plus the 60 s interval never produces two concurrent cycles (flock; check the activity log for interleaved cycles).
- [x] Port conflict: occupy 1143 with another process before imapd starts → error surfaces in Settings via imapd-state.json; imapd recovers within ~30 s of the port freeing.
- [x] Password rotation: Regenerate Password → the old password is refused at the next login, the new one accepted, no imapd restart.
- [x] Login Items disable: turning MailSentry off in System Settings stops both agents; the app shows the state instead of pretending all is well.
- [x] Provider throttling: a burst of 60+ new messages drains in batches of ≤50/cycle with no halt.
