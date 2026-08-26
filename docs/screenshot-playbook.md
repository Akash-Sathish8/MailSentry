# Screenshot playbook (real data, no seeding)

Produces the 7 shots listed in `docs/appstore-metadata.md` from *genuine* app
state — real sends, real scans, real approvals. Nothing writes to the app's
stores except the app itself, so nothing can pollute the soak-verified state
or leave a fake pending action behind.

Run this AFTER the soak (the safe-mailbox counts it leaves behind are exactly
the "status section populated" the shot list wants).

## Prep (15 min)

1. `export MAILSENTRY_SOAK_SMTP_*` as in `docs/soak-runbook.md`, then:

   ```sh
   python3 scripts/screenshot-seeds.py
   ```

   It sends five clearly-labeled demo messages to the demo account, one per
   detector (zero-width run, hidden-CSS block, instruction-length comment,
   oversized alt text, visible model-directed phrasing). When Apple Mail
   downloads them the extension flags them and the Findings list populates
   with a red/orange variety.
2. In a real MCP session (Claude Desktop → gateway), ask the agent to draft
   and send a short email. **Do not approve it.** That is shot 4's pending
   action, with a readable body.
3. Display: 2880×1800 works out to capturing on a Retina display with the
   window sized generously. Use ⇧⌘5 window capture (keeps the shadow) or
   ⇧⌘4+space. Light Mode, default accent color.

## Shot order

| # | Shot | Where | Watch for |
|---|---|---|---|
| 1 | Evidence view | Findings → the hidden-CSS finding | Highlighted hidden span, detector name, confidence badge, raw MIME disclosure collapsed |
| 2 | Findings list | Findings tab | Red + orange dots visible, status banner "Active" |
| 3 | Flag in Apple Mail | Mail.app inbox | The seeded messages with red/orange backgrounds; hide any personal mail (use the demo account's Mail profile only) |
| 4 | Approvals | Approvals tab | The unapproved send with full body + Approve/Deny; at least one history row |
| 5 | Gateway settings | Settings → Gateway | Config snippet visible; **redact the account address** if not the demo one |
| 6 | Safe Mailbox settings | Settings → Safe Mailbox | Connection details, mirrored + kept-private counts non-zero (left over from the soak) |
| 7 | Onboarding threat screen | Re-run onboarding (or fresh user account) | The "Email is untrusted input to AI systems" explainer |

## Redaction checklist (before upload)

- No personal email addresses anywhere (demo account only).
- No real names in message senders other than the demo identity.
- The Safe Mailbox password stays hidden (bullets) in shot 6.
- Menu bar clock/battery are fine; hide personal menu bar extras.

## After

Deny the pending approval from step 2 (leaves an honest history row), and
delete the five demo messages from the demo inbox if you want it tidy — the
FindingRecords they produced are real evidence and can stay.
