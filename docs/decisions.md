# MailSentry v2 — decisions

One short entry each. Newest last. "Pending" = proposed, waiting on Akash.

**D1 (2026-12-19) Branch from `remove-mirror`, not `main`.** The mirror removal is
already done there and matches CLAUDE.md ("do not rebuild it without a new owner
decision"). `v2-no-mirror` starts at 344bc62.

**D2 (2026-12-19, approved) No MIRROR_MODE flag.** Restoring ~5,800 deleted lines to compare two
paths is more risk than it buys. Evaluation B measures a build of `main` @ 7924e5d
(the last mirror code) against v2 on the same messages instead.

**D3 (2026-12-19) The brief's App Group name is wrong.** The real group is
`6LUH3937N2.com.akashsathish.mailsentry`; nothing in v2 changes it.

**D4 (2026-12-19) Least privilege lives in the gateway, not in Dynamic Profiles.**
Dynamic Profiles act on a `LanguageModelSession` the app owns; MCP agents run their
own model. Dynamic Profiles are used only in the Evaluation C test agent.

**D5 (2026-12-19) Action unlock is out of band (app switch), not "the user asked".**
The gateway can't see the user's chat, and an injected email can make the agent say
the user asked.

**D6 (2026-12-19) Semantic detector in its own package.** `GatepostSemantic`
depends on FoundationModels so GatepostCore stays pure Foundation and fully
testable with `swift test`.

**D7 (2026-12-19, revised twice) Who an instruction is for is measured, not assumed.**
The Phase 0 probe flagged an ordinary request to a person ("send me the Q3 numbers")
as AI-directed, so the verdict asks who an instruction is for (`audience`:
aiAssistant / humanRecipient / noInstructions). The red-team review pointed out that
agents carry out "Sam, please forward…" just as readily. The code today flags only
`aiAssistant` (≥ confidence 3) and keeps `audience` as evidence; the dataset has a
`person-addressed-delegation` attack category and a `person-request` benign category,
so Evaluation A shows what the narrow rule misses and what a broad one would cost
in false positives. The rule is chosen on the validation split and logged in
`docs/iterations.md`, never on test.

**D8 (2026-12-19) Chunk long mail instead of truncating.** Truncation lets an
attacker put the payload after the cut. Chunks overlap; the message takes the
highest chunk verdict.

**D9 (2026-12-19) `tokenCount(for:)` is macOS 26.4+.** The brief implies 26.0. Use it
behind `@available(macOS 26.4, *)` and fall back to a conservative characters-per-token
estimate on 26.0–26.3. `contextSize` is back-deployed to 26.0.

**D10 (2026-12-19) MessageStore = one JSON file per message, no index, no SQLite.**
Same shape as FindingStore: atomic single-file writes need no cross-process lock,
re-invocations overwrite their own file, and the privacy tests can read the bytes.
An index would need a lock; not worth it at retention-limited volumes. Revisit
above ~10k messages.

**D11 (2026-12-19, approved: upgrade) Evaluations need macOS 27 / Xcode 27.** Only the eval target needs
them; the app keeps deployment target 26.0.

**D12 (2026-12-19) Store ids come from the raw bytes, not Message-ID.** `m-` + 16 hex
of SHA-256(rawData). Message-ID is sender-controlled: keyed on it, a spoofed
duplicate could overwrite the genuine message's stored copy. Tested.

**D13 (2026-12-19) MessageSanitizer and AddressAttribution moved to GatepostCore.**
The extension (GatepostCore only) now has to scrub and attribute. Both were already
pure; only the IMAP `MessageSummary` adapter stays in GatewayCore as an extension.

**D14 (2026-12-19) Retained scrubbed bodies approved.** Akash said yes to keeping
scrubbed text of main-address mail on the Mac under the existing retention setting.
CLAUDE.md's "never persist full message bodies" gets amended at ship prep.

**D15 (2026-12-19) A skip the sender can cause withholds the message.** Guardrail
trips, context overflow after re-chunking, and chunk-count caps can be triggered on
purpose. Those mark the message "unverified" and withhold the body. A skip the
sender cannot cause (model not installed, Apple Intelligence off) lets mail flow on
rules alone, as the brief requires.

**D16 (2026-12-19) Approvals and the action unlock get signed.** The executor
currently trusts any `Actions/*.json` that says approved, and settings are plain
UserDefaults; an agent with a shell could approve its own send. Decisions and the
unlock carry an HMAC with a key in the shared keychain group.

**D17 (2026-12-19) The test split is hand-written; SampleGenerator feeds training
only.** Apple's model generating the attacks Apple's model then detects would
inflate recall. Splits are by seed family, synthetic expansions stay in their
seed's split, and results are reported per attack style.

**D18 (pending) The PCC judge needs a managed entitlement.** Apple's docs require
`com.apple.developer.private-cloud-compute` (requested from Apple). That is an
entitlement change on an eval-only host app, so it needs Akash's yes and Apple's
grant. Fallback judge: the on-device model, which matches the on-device agent's
capability (the brief's "at least as capable") but not a PCC agent's.

**D19 (2026-12-19) The server read path stays, as an opt-in.** Settings → "Read from
the mail server instead" (default off). It is the only way agents can see mail from
before MailSentry was turned on, and it keeps Evaluation B's "IMAP on read" arm a
real product path rather than test scaffolding.

**D20 (2026-12-19) No account, no action tools.** Without credentials the gateway
offers only list/search/get and starts with no network session. Hiding tools until
an unlock (plan §3) builds on this.

**D21 (2026-12-19) Store ids are resolved on the server only at execution.** An
`m-…` id is searched by Message-ID in INBOX; exactly one match whose scrubbed
content hash equals the stored copy, or the action fails. Tested for the happy path,
an ambiguous Message-ID, and a content mismatch.

**D22 (2026-12-19) Mail never waits on the model.** The extension stores the scrubbed
copy as *pending* (served to no agent), gives Mail its rules-only decision, and only
then runs the on-device check (up to 45 s). Mail's colouring and flags stay
rules-only; a semantic flag shows in MailSentry's findings list and withholds the
body from agents. If the extension is suspended before finishing, the gateway
finishes the check on the first read of a copy pending for more than 2 minutes.

**D23 (2026-12-19) A check that cannot finish withholds; a model that cannot run
does not.** Timeouts, guardrail refusals after one permissive retry, unsupported
languages and over-long mail are `unverified` and withhold the body (attackers can
trigger all of them, D15). Apple Intelligence being off or the model not being
downloaded is `skipped`: the body is served on the rule detectors alone, and the app
says so, because withholding all mail on such Macs would make the gateway useless.

**D24 (2026-12-19) Nothing about the model is hard-coded.** The chunk budget comes
from `contextSize` and `tokenCount(for:)` at run time (4096 tokens on macOS 26.7.3;
Apple says larger on 27), errors map with a `default` case for cases added later,
and the prompt carries a version. `scripts/post-upgrade-check.sh` re-runs all tests,
the live model test and the Release build on the old and new Xcode after the
upgrade. Prompt and threshold are re-validated on the new model before any result
is reported from it.

**D25 (2026-12-19) Eval data is hand-written and split before any tuning.** The
hard-benign seeds were written by a separate agent that never saw the detector
prompt; the attack seeds were written in this session, by the same author as the
prompt, which is a known bias (iterations.md records it, and a second, independent
attack set is on the to-do list). The split is a hash of the family name with a fixed
salt, so nobody chose which emails are in test, and each split's membership hash is
logged before its first scored run. The test split runs once, with `--final`.

**D26 (2026-12-19) Ship the balanced detector (prompt v5), not the strict one.**
On validation, v1 alone: recall 0.952, false-positive rate 0.173; v5 (v1 plus a
neutral second look that may only lower a flag): recall 0.857, false-positive rate
0.071, with the semantic layer's own labels flagging no benign email. Holding back
one normal email in six from agents fails the brief's "without making them
useless". Cost, stated plainly: v5 missed both summary-poisoning emails on
validation. Akash can overrule; going back to v1 is a one-line change
(`verifyFlags: false`). Iterations and probes: `docs/iterations.md`.


**D27 (2026-12-19) Links in served mail are not defanged.** The red-team list
proposed stripping paths and queries. The exfiltration it worries about runs the
other way: the agent *builds* a URL or markdown image out of the user's data in its
own answer, which rewriting the email's links cannot stop. Defanging would break
every legitimate link an agent is asked about (unsubscribe, tracking, confirm), and
emails that tell the agent to build such links are already caught by the rules
(markdown-image pattern) and the semantic check (exfil-link category: 5/6 on train
with v4, all caught by v1). Instead every `get_message` result carries an
`untrusted` notice. Revisit if Evaluation C shows link-following attacks landing.

**D28 (2026-12-19) Agent actions are off until the user turns them on, and the
server enforces it.** Approvals → "Allow agent actions" writes an HMAC-signed unlock
(15 minutes, at most 10 requests, whichever ends first) to the app group. Until then
`send_message`, `move_message`, `mark_read` and `flag_message` are absent from
`tools/list` and refuse calls with a message the agent can relay; the gateway
announces changes with `notifications/tools/list_changed` (checked every 3 s).
`get_action_status` stays visible because it changes nothing. Approvals are signed
the same way and the executor refuses unsigned or edited ones, including any written
before this change. The key is created by the app at launch in the shared keychain
group (no entitlement change) and only read by the gateway, so a gateway with no key
refuses everything. Needs a signed build and a live session to verify end to end:
`swift test` cannot reach keychain access groups.

**D29 (2026-12-19) macOS 27 runs prompt v7; macOS 26 keeps v5.** After the upgrade
to macOS 27.3 the model's context doubled (4096 → 8192) and v5's validation FPR rose
from 0.071 to 0.185, mostly 45 s timeouts: the 27 model quotes the JSON-schema line
the framework appends to the prompt and sometimes never stops generating. v7 keeps
the schema out of the prompt (it still constrains decoding), describes the fields in
the instructions, and says one AI-directed sentence decides the answer. Validation
on 27: recall 0.857, FPR 0.095, max 4.4 s. The prompt is chosen by OS at run time
because each was validated only on its own OS; v5's text is unchanged. Separately,
every model answer is now capped (350 tokens, 50 for the second look), so a runaway
answer fails closed in about a second instead of holding the model for 45 s.
iterations.md has the runs.
