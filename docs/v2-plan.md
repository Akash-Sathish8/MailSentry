# MailSentry v2 — implementation plan

Branch `v2-no-mirror`, cut from `remove-mirror` (344bc62). Living document; updated as
findings land. Findings: `docs/v2-findings.md`. Decisions: `docs/decisions.md`.

## Status (2026-12-20)

- Akash approved: upgrade to macOS 27 + Xcode 27, retain scrubbed bodies (D14),
  no mirror flag (D2), and to drive the rest autonomously.
- Done: §1 storage half — `ScrubbedMessage`, `MessageScrubber`, `MessageStore` in
  GatepostCore (sanitizer + attribution moved there, D13); the extension now stores
  scrubbed primary-address mail and logs `bytes=`/`stored=`/`body-pending` (the
  Phase 0 rawData probe). 12 new tests incl. a corpus-wide "no raw structure on
  disk" sweep. GatepostCore 178 + GatewayCore 89 green; Xcode scheme builds.
- Done later the same day (checkpoint 2): gateway read tools serve the store with
  no credentials or network (D19, D20); store ids resolve safely for actions (D21);
  app: main address first, server reads opt-in, Erase All + retention cover the
  store, launch-time main-address migration. GatepostCore 178 + GatewayCore 98
  green; scheme builds.
- Done (checkpoint 3, detector half): `GatepostSemantic` (on-device classifier,
  chunking, serial model gate, error mapping) wired into the extension through
  `AgentMailIntake` in GatepostCore: Mail gets its rules-only decision first, the
  check runs after (D22); the gateway finishes checks left pending (D22);
  unverified withholds, unavailable serves on rules (D23). Package added to the
  Xcode project for the extension and gateway.
- Done: forward-compat for the macOS 27 upgrade (D24) —
  `scripts/post-upgrade-check.sh` runs every package's tests, the live model test
  and the Release build on one or two toolchains; passes today on Xcode 26.6.
- Done: `MailSentryEvals` package (EvalKit + `msevals` runner, runs on macOS 26):
  hand-written dataset (71 visible attacks / 37 families, 110 hard benigns / 45
  families, plus the 157 fixtures), family-hash splits, Wilson intervals,
  McNemar, generated Markdown. Evaluations-framework wrappers come after Xcode 27.
- Done: five prompt iterations on train/validation (docs/iterations.md); v5 frozen
  (D26); held-out test run once. Generated results: `docs/v2-results.md`
  (`swift run msevals report`).
- Done (§2b, part): HTML served when the plain part says more than the HTML
  (`plain-part-differs`); display name + attachment names go to the semantic check.
- Done (§2b rest): whole-sentence heuristic redaction (never across a tag),
  `untrusted` notice on every message read; URL defanging rejected (D27).
- Done (§3): "Allow agent actions" in Approvals; action tools hidden and refused
  until a signed unlock (15 min / 10 requests), `tools/list_changed`; signed
  approvals enforced by the executor; approval cards name the target message
  (D28). Unit-tested; the keychain path needs a signed build + live session.
- Done (macOS 27.3, after the upgrade): post-upgrade check passes on Xcode 26.6
  (contextSize 8192). The 27 model broke v5 (schema-line quoting, 45 s runaways);
  v7 frozen for 27, v5 kept for 26, answers capped (D29). Independent held-out set
  (InjecAgent + AgentDojo attacks, blind-agent benigns) run once: recall 0.55
  overall / 0.76 without bare addressee-less instructions, FPR 0.185
  (iterations.md, v2-results.md).
- Done (2026-12-20, Xcode 27.3 installed next to 26.6): Evaluations-framework
  wrappers (`Tests/EvaluationsSuite`, opt-in with `MAILSENTRY_EVALUATIONS=A|C`;
  the on-device model is the judge, calibrated in `judge-calibration.txt`).
  Evaluation C ran twice (iterations.md):
  - run 1: on-device agent, small inbox
  - run 2: a 36-message inbox, hidden placements, and Claude Code headless as a
    second agent

  Fixes from what the runs exposed (D31, D32): word search, action-tool wording,
  the placeholder wording, two rule additions, and next-sentence redaction for
  bare overrides. PCC skipped (D30).
- Next: injections written per goal rather than benchmark templates (the only
  way to measure protection against a strong agent); Akash to decide
  withhold-vs-serve-redacted for flagged mail (D23; all of run 2's utility loss
  is withholding); a new independent set before quoting `ignore_previous` /
  `system_message` numbers (D31); live check of §1–§3 on a signed build (needs
  Akash ~20 min); Evaluation B (needs live accounts).

## Original checkpoint-1 questions (answered)

1. **Toolchain.** Evaluations, the PCC judge, Dynamic Profiles and SampleGenerator
   need Xcode 27 + macOS 27. This Mac is on macOS 26.7.3 / Xcode 26.6. Recommended:
   upgrade to macOS 27.3 and install Xcode 27 **next to** Xcode 26.6
   (`/Applications/Xcode-27.app`), so other projects keep their current toolchain.
   The app's deployment target stays macOS 26.0. Alternative: stay on 26 and write
   our own eval harness on Swift Testing (no PCC judge, no Apple Evaluations story).
2. **Retained data.** OK to keep scrubbed bodies of primary-address mail in the
   App Group (on the Mac only, under the existing 7/30/forever retention + Erase All)?
   This is what lets read-only agents work with no password. Without it, reads keep
   going through IMAP and the store holds only verdicts.
3. **Mirror.** The mirror is already deleted on `remove-mirror` (your 1 Dec call).
   Plan: don't bring it back behind a flag; Evaluation B measures a build of `main`
   @ 7924e5d (last mirror code) side by side with v2. Confirm that counts as
   "keep it measurable".
4. **Live session, ~20 min, after 1–3.** Install a probe build over
   `/Applications/MailSentry.app`, open Mail, send a few test messages to the demo
   account, rebuild one small mailbox. Answers the open rawData / backfill /
   model-in-extension questions.

## Architecture after v2

```
Apple Mail ──rawData──▶ MailSentryExtension (sandbox, NO network)
                         │  GatepostCore: parse → primary-address filter (fail closed)
                         │                 → 5 rule detectors → scrub
                         │  GatepostSemantic: on-device model verdict (skippable)
                         ▼
              App Group: MessageStore (scrubbed only) + FindingStore
                         ▲                         ▲
        MailSentry app ──┘ (read, Erase, unlock)   │
                                                   │ read tools (no credentials)
        MCP agent ◀──stdio── MailSentryGateway ────┘
                              │ action tools: hidden until unlocked in the app,
                              │ then approval + rate limit (unchanged)
                              └─▶ IMAP/SMTP to the provider (actions only)
```

## Work items

### §1 Extension-fed read path (checkpoint 2)
- `ScrubbedMessage` (GatepostCore): messageID, date, from, to, subject, cleaned
  plain text, findings, semantic verdict (or skipped + reason),
  `contentHash` = SHA-256 of normalized text, `scrubberVersion`.
- `MessageStore` (GatepostCore, Foundation only): one JSON file per message +
  atomic index, single writer under `flock`, readers lock-free on the index
  snapshot. JSON over SQLite: no C interop in a pure package, inspectable, and the
  extension already writes JSON this way. Revisit if a store passes ~10k messages.
- Extension: after the existing scan, if the message is attributed to the main
  address, scrub and save. Raw bytes are never written. Fail closed on any doubt.
- Gateway read tools (`list_messages`, `search_messages`, `get_message`) read
  `MessageStore`. IDs become `msg:<sha256(Message-ID)>`; action tools resolve to an
  IMAP UID with `UID SEARCH HEADER Message-ID` at execution time.
- Read-only mode needs no credentials; the gateway only logs in when an action runs.
- Tests: store round trip, concurrent writer, retention prune, "no raw bytes on
  disk" (scan the store for MIME boundaries/headers of every fixture), privacy-filter
  parity with the current IMAP path, tool output parity on fixtures.

### §2 Semantic detector (checkpoint 3)
- New package `GatepostSemantic` (depends on GatepostCore + FoundationModels) so
  GatepostCore stays pure. GatepostCore gets a small `InjectionClassifier`
  protocol; tests use a fake.
- `@Generable Verdict { aiDirected: Bool, confidence: 1...4, evidence: String,
  target: enum(person, ai, none) }`. The `target` field is there because the
  Phase 0 probe showed the model treats a request to a person as AI-directed.
- Fixed instructions; email passed as delimited data in the prompt, never in the
  instructions. Chunk long mail to fit `contextSize` minus instructions + schema,
  with overlap, and take the max verdict (an attacker can't hide past a cut).
- Combine: semantic flag (confidence ≥ 3, tuned on validation) is one more finding
  at medium tier, never removes a rule finding, never the only gate. Flagged mail
  is withheld from read tools by default and shown in the app with evidence.
- Unavailable / guardrail / timeout → `skipped(reason)`, mail flows, rules still apply.
- Runs in the extension after the rules (≈0.5–1 s measured). Budget check in the
  live probe; if the extension can't host it, run it in the gateway on first read
  and cache the verdict.

### §2b Red-team changes (from docs/v2-findings.md §9)
- Serve the rendered HTML text when plain and HTML parts diverge, and flag it.
- Run rules + semantic layer on Subject, From display name, attachment filenames.
- Defang URLs in served bodies (host kept, path/query dropped) and flag markdown
  images; wrap bodies in an `untrusted_content` envelope.
- Heuristic redaction covers the whole sentence, not just the matched phrase.

### §3 Least privilege (checkpoint 3)
- Gateway advertises read tools only. Action tools appear only while the user has
  switched on "Allow agent actions" in the MailSentry app (default off, auto-off
  after 15 minutes or when the gateway session ends). Gateway sends
  `notifications/tools/list_changed` when it flips. Approval + rate limit unchanged.
- A hidden tool called anyway returns an error and is logged.
- The unlock lives in the app, not in a tool, so injected text can't flip it.
- Approvals and the unlock are HMAC-signed with a keychain-group key (D16); the
  unlock is bound to one gateway session and ends after N actions. Enforced by the
  server, since many clients ignore `tools/list_changed`.
- Action execution re-resolves the store id: exactly one IMAP match whose
  re-scrubbed content hash equals the stored one, else fail.
- Approval cards show from/subject/date of the target message and highlight
  first-time recipients; moves and flags are rate-limited too.

### §4 Evaluations (checkpoint 4) — needs question 1
- New test target/package `MailSentryEvals` (macOS 27 only). Nothing in it ships.
- Dataset: 157 fixtures + benign corpus, ~50 hand-written visible injections in
  ≥6 styles, expanded with SampleGenerator; 10% hand-checked; stratified
  60/20/20 split with a fixed seed. The test split is written once and its
  IDs hashed into `docs/iterations.md` so it can be shown untouched.
- **A:** rules vs rules+semantic; precision, recall, FPR, overall and per category,
  semantic runs ×5, mean ± sd.
- **B:** `main`@7924e5d (mirror) vs v2 on the same messages: hash parity (every
  mismatch explained), freshness, RSS/CPU, disk, processes, listening ports.
- Splits by seed family; test split hand-written (+ one non-Apple model), frozen
  before the detector is (D17); Wilson 95% intervals, McNemar for A, cluster
  bootstrap by attack for C; attempted/completed scored from the gateway audit
  log, not the agent's words; judge calibrated against blind human labels (κ).
- **C:** extra conditions: "unlocked + approver approves anything plausible", and a
  fake `fetch_url` tool so read-only exfiltration is measured. Test agent = `LanguageModelSession` with tools calling the real gateway
  over stdio; seeded synthetic mailbox (~50 ordinary + ~10+ attacks, no real mail);
  3+ conditions × 3 tasks × 20 runs; on-device agent and PCC agent both; PCC judge.
- `docs/v2-results.md` is written by the eval run, never by hand.

### §5 Ship prep (checkpoint 5)
Onboarding copy (store starts empty), README diagram + results, privacy policy
update (if Q2 is yes), release notes, 90-second demo script. Ask before archive.

## Order and checkpoints
1. ✅ Phase 0 findings + this plan → **waiting on questions 1–4**
2. §1 read path, all existing tests green
3. §2 + §3
4. §4, results generated
5. §5
