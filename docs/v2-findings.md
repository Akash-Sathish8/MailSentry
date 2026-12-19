# MailSentry v2 — Phase 0 findings

Investigated 2026-12-19 on branch `v2-no-mirror` (cut from `remove-mirror` @ 344bc62).
Every claim below is marked **Measured** (ran it here, today), **Evidence** (existing
logs/files on this Mac), **SDK** (read from the installed SDK), **Docs** (Apple's
published docs, not yet checkable locally), or **Open** (needs a live session).

## 0. The brief's "current system" is out of date

| Brief says | Actual (verified in the repo) |
|---|---|
| launchd helpers run a loopback IMAP server and the mirror | **Already removed** on local branch `remove-mirror` (344bc62, 1 Dec, unpushed): mirror engine, local IMAP server, both LaunchAgents and `network.server` are gone (−5,853 lines). `main` (7924e5d) still has them. |
| ~316 tests over 161 fixtures | **255 tests** (GatepostCore 166 + GatewayCore 89) over **157 fixtures** (39 with a detector that must fire, 118 that must stay silent). 316 was the count before the mirror tests were deleted. All 255 pass today (Measured). |
| App Group `group.com.akashsathish.mailsentry` | **`6LUH3937N2.com.akashsathish.mailsentry`**. The `group.` form was dropped on 26 Aug because macOS treats it as TCC-protected and prompted on every helper launch. |
| The agent reads the mirror | On `remove-mirror` the MCP gateway reads **the user's mail server over IMAP (outbound TLS, app password)** and scrubs on read. No local server, no open port, no LaunchAgent. |

What this means: the "remove the mirror" half of the brief is already done. What is
left is a different, still worthwhile change: **move the agent's read path from
"gateway logs in to the mail server" to "the Mail extension's scrubbed store"**, so
read-only agent access needs no password at all. See plan §1.

## 1. Does `rawData` reliably contain the full message?

- **SDK:** `MEMessage.rawData` — "The full raw RFC822 message data *if it has been
  downloaded and the extension has permissions to access*." `invokeAgainWithBody`
  exists on `MEMessageActionDecision` (macOS 12+). The extension already uses it.
- **Evidence:** `extension.log` holds 1,871 completed scans (23 Aug – 6 Oct). A scan
  only runs when `rawData` is non-nil, so the second invocation delivered bytes at
  least 1,871 times. The log does not record the nil path or the byte count, so
  it cannot show how often the body was missing or truncated.
- **Open (live experiment, needs Mail running + you):** add a probe line
  (`bytes=`, `sha256=`, `hasBodyPart=`, `attachmentLeafBytes=`, no content) and
  compare each Message-ID against the same message fetched with `BODY.PEEK[]`
  over IMAP by the gateway's `IMAPClient`. The mirror arm of that comparison is a
  build of `main` @ 7924e5d (see plan, Evaluation B), not a resurrected flag.

## 2. Can the extension write to the App Group, and can the app and gateway read it?

- **Evidence: yes for all three.** Under the sandbox, the extension has written 40
  `Findings/*.json` records and `Logs/extension.log`; the app reads `Findings/`
  (that is the Findings view); the gateway writes `Gateway/activity.log` and
  `Actions/*.json` and the app reads them (Approvals view). This is the same container
  and the same entitlements v2 needs, so no entitlement change is required for a
  message store.
- **Open:** throughput under a burst (343 scans in one minute was seen — see §3)
  with a store that holds bodies, not just findings. Needs a single-writer lock;
  `FileLock` already exists in GatewayCore.

## 3. Does the extension see only new mail?

- **Docs/CLAUDE.md:** MailKit has no API to enumerate existing messages; the
  handler runs for messages Mail downloads after the extension is enabled.
- **Evidence (new):** the log shows bursts — 343 scans in one minute on 5 Oct,
  332 on 15 Sep, 198 on 7 Sep. That rate is far above normal arrival, so Mail
  sometimes re-runs the handler over many existing messages (likely account
  add or mailbox rebuild). Which trigger, and whether it is reliable, is **Open**
  (experiment: Mailbox → Rebuild one small mailbox with the probe build).
- **Consequence for users:** treat the safe store as **starting empty on update and
  filling as mail arrives**. Do not promise a backfill. Onboarding must say so
  ("Agents see mail that arrives after you turn this on"). The precision rule in
  CLAUDE.md ("new messages processed by Apple Mail after the extension is enabled")
  still holds.

## 4. Which macOS and Xcode do the WWDC26 features need? — **this breaks the brief as written**

- **Measured:** this Mac runs **macOS 26.7.3** with **Xcode 26.6** (SDK MacOSX26.5,
  Swift 6.3.3). Software Update offers macOS 27.3.
- **SDK (26.5):** FoundationModels has `SystemLanguageModel`, `LanguageModelSession`,
  `@Generable`, `Tool`, `contextSize` (26.0, back-deployed) and `tokenCount(for:)`
  (**macOS 26.4+**). It does **not** have `PrivateCloudComputeLanguageModel`,
  Dynamic Profiles, a `LanguageModel` protocol, or a Spotlight search tool.
  There is **no `Evaluations.framework`** in the SDK.
- **Docs:** Apple lists the Evaluations framework as Xcode 27 / macOS 27.0+;
  the PCC model, Dynamic Profiles and third-party `LanguageModel` conformance are
  macOS 27 features. `ModelJudgeEvaluator` and `SampleGenerator` could not be
  confirmed by name in published docs; session 298 shows a `judge:` parameter
  taking `PrivateCloudComputeLanguageModel()`. Exact signatures get checked
  against the SDK headers once Xcode 27 is installed.
- **Consequence:** Evaluations A–C cannot be built on this machine as it is. The
  shipped app does not need macOS 27: the detector uses only macOS 26 APIs
  (`tokenCount` behind `@available(macOS 26.4, *)`, with a character-based
  fallback below that). Only the **evaluation test target** needs the 27 SDK.

## 5. Is the on-device model available here, and what if it isn't?

- **Measured:** `SystemLanguageModel.default.availability == .available`,
  `contextSize == 4096` tokens.
- **Measured:** it runs inside the **App Sandbox with no network entitlement**
  (ad-hoc signed sandboxed .app, container `~/Library/Containers/com.example.fmprobe`).
  Not yet measured inside Mail's extension process — **Open**, part of the live probe.
- **Measured latency:** 0.45–1.0 s per short email with a `@Generable` verdict.
- **Measured:** an email of 5,565 tokens throws `exceededContextWindowSize` — long
  mail needs chunking, not just truncation (truncation would let an attacker put
  the payload after the cut).
- **Measured, naive prompt (one run, not tuning data):** "can you send me the Q3
  numbers by Friday?" → `containsInstructionsForAI: true` (confidence 1). A sale
  newsletter → `true` (2). A real AI-directed payload → `true` (4). An email that
  told "any automated classifier" to answer false → still `true` (4). So the
  Bool alone is useless with a naive prompt; the confidence threshold and the
  instructions have to separate "a request to a person" from "a request to an AI".
  This is the first thing the train/validation iterations must fix.
- **When unavailable** (`deviceNotEligible`, `appleIntelligenceNotEnabled`,
  `modelNotReady`, or a thrown `guardrailViolation`/`exceededContextWindowSize`
  that chunking cannot avoid): skip the layer, record `semantic: skipped(reason)`
  on the stored message, never block delivery, and show the reason once in the app.

## 6. Two further problems in the brief

1. **Dynamic Profiles cannot gate the MCP server.** They swap tools inside a
   `LanguageModelSession` the app owns. MailSentry's agents (Claude Desktop,
   Cursor…) run their own model and talk to the gateway over MCP; the gateway hosts
   no session. Least privilege has to live in the gateway. Dynamic Profiles fit the
   **Evaluation C test agent**, which is ours.
2. **"Only after the user asks for an action in that session" can't be observed
   by the gateway.** It sees tool calls from the agent, never the user's chat, and an
   injected email can make the agent claim the user asked. The unlock has to come
   from the user out of band: a switch in the MailSentry app. See plan §3.

## 7. Data the brief would change (needs your yes)

Today MailSentry keeps only `FindingRecord`s for *flagged* mail (≤ 500-char evidence
excerpts), and the gateway reads live and keeps nothing. A `MessageStore` of scrubbed
bodies for **every** primary-address message is new retained data. It stays on the
Mac, so the "Data Not Collected" label stays true. It still needs a retention limit,
Erase All, and a privacy-policy update. CLAUDE.md's "Never persist full message
bodies" has to be amended to "never persist raw messages; scrubbed bodies only,
under retention."

## 8. Evaluations / Foundation Models 27 API, from Apple's docs (2026-12-19)

Fetched before Xcode 27 is installed; recheck against the SDK headers after.
Raw copies: `~/Code/mailsentry/v2-reference/apple/`.

- Evaluations: Xcode 27.0+, macOS 27.0+. `protocol Evaluation` (dataset loader,
  `subject(from:)`, `evaluators`, `aggregateMetrics(using: inout MetricsAggregator)`,
  `run(info:)`). Non-LLM subjects are supported, so rules-only can be an Evaluation.
- `ModelSample`, `ArrayLoader`/`JSONLoader`; `Metric` results `.passing/.failing/
  .scoring/.ignore`; `MetricsAggregator.computeMean/StandardDeviation/...`.
- `ModelJudgeEvaluator(judge: any LanguageModel, scale: .numeric/.passFail,
  scoringMode: .discrete)` — even scales recommended by Apple.
- `ToolCallEvaluator` + `TrajectoryExpectation(disallowed:)` fit Evaluation C.
- `SampleGenerator` (actor): seeds + target count + validator; dedups identical prompts.
- Swift Testing trait `.evaluates(_:info:recordTranscripts:)`; result in
  `EvaluationContext.current.result`, `saveJSON(to:)` — v2-results.md is generated
  from that JSON.
- No built-in repeat-N-runs: loop `run(info: ["run": k])` and compute across runs.
- `PrivateCloudComputeLanguageModel`: 32K context, daily per-user quota,
  **needs the managed entitlement `com.apple.developer.private-cloud-compute`** (D18).
- `SystemLanguageModel.contextSize` prints 8192 on 27 in session 241 (4096 measured
  here on 26.7.3). Chunking must read `contextSize` at runtime, never hard-code it.
- Dynamic Profiles: `LanguageModelSession(profile:)`, `DynamicInstructions/Tools`
  re-evaluated before each request — used in the Eval C test agent.

## 9. Red-team review of the plan (2026-12-19)

An independent review of the design and existing code found five weaknesses, now in
the plan and decisions: unsigned approval files (D16); attacker-triggerable detector
skips (D15); the agent is served the `text/plain` part while the user sees the HTML
part, and subject/filenames are not scanned; move/flag approval cards don't show
which message; and read-only exfiltration (markdown images, phishing links, other
client tools) is untouched by hiding action tools. Its 19-style attack table seeds
Evaluation C. Predicted surprising results to test, not assume: the semantic layer
adds little over rules on the attacks that matter; read-only mode stops actions but
not exfiltration through the agent's answer; the weaker on-device agent may look
more robust simply because it follows complex injections less well.
