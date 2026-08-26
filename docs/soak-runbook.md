# Soak runbook (operator guide)

One continuous ~50-minute sitting closes both submission gates: the 12-item Safe
Mailbox soak (`docs/phase3-mirror.md`) and the 8-item gateway soak
(`docs/phase2-gateway.md`). The conductor automates 8 of 12 mirror items when
send credentials are provided; you handle four prompts and the gateway pass.

## Before the sitting (10 min, once)

1. MailSentry installed and running from `/Applications`; **Login Items ON**
   (System Settings → General → Login Items). As of 2026-08-26 the imapd is
   running on this Mac but the mirror last cycled 2026-08-25 — open Settings →
   Safe Mailbox and make sure mirroring is enabled against the **demo account**
   (never a personal inbox; destructive timing games run during the soak).
2. Export the environment in the terminal you'll run from:

   ```sh
   export MAILSENTRY_LOCAL_USER=agent
   export MAILSENTRY_LOCAL_PASS=<Settings → Safe Mailbox → password (copy button)>
   export MAILSENTRY_SOAK_SMTP_HOST=smtp.gmail.com
   export MAILSENTRY_SOAK_SMTP_USER=<demo account address>
   export MAILSENTRY_SOAK_SMTP_PASS=<demo account app password>
   export MAILSENTRY_SOAK_ALIAS=<demo+soak@... plus-alias of the demo address>
   ```

   Without the `SOAK_SMTP_*` vars the conductor still runs; send-dependent
   items (S1–S4, S7, S12) report `blocked` and you cover them by sending
   marked messages manually when prompted.
3. Sanity: `python3 scripts/soak/soak.py run --dry-run` (walks the plan, no
   side effects).

## The sitting

```sh
python3 scripts/soak/soak.py run
```

Order: automated items first (markers are sent early so their timers overlap),
then the four operator moments, in this order:

1. **S10** — click Regenerate Password when prompted; paste the new one (it is
   not stored).
2. **S11** — toggle MailSentry off/on in Login Items when prompted; eyeball
   that the app shows the stopped state honestly.
3. **S6** — the conductor turns Wi-Fi off for ~30 s (it asks first).
4. **S5** — close the lid ~2 min, wake, press Enter. This is last on purpose;
   the sitting ends with it.

If an automated item reports `skipped` with "rerun the item" (S7/S9 race
losses), run just that one again: `python3 scripts/soak/soak.py item S7`.

## The gateway pass (~15 min, same sitting)

Work through the 8-item G8 checklist in `docs/phase2-gateway.md` manually with
Claude Desktop or Claude Code connected to the gateway (Settings → Gateway →
copy config snippet). It needs a human because the point is a *real* MCP
client and your approvals.

## After

- `python3 scripts/soak/soak.py report` — summary of the latest run.
- On ALL PASS: tick the checkboxes in `docs/phase3-mirror.md` and
  `docs/phase2-gateway.md` with the run date. Evidence stays in
  `~/MailSentrySoak/<date>/` — **never commit it** (it contains real message
  metadata).
- Any FAIL: the per-item `before/` and `after/` snapshots in the evidence
  directory plus `mirror-activity.tail` are the triage inputs. Fix, then
  re-run the failed items, then re-run the FULL session clean before
  submission (the gate is a clean run, not a patchwork of passes).
