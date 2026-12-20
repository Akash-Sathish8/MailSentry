# CLAUDE.md — MailSentry

Project brief for the coding agent. Read fully before writing any code. This file is the source of truth for scope; when a request conflicts with it, flag the conflict instead of silently complying.

---

## What this project is

**MailSentry** is an on-device security scanner for Apple Mail (macOS). It inspects newly downloaded messages for **hidden text and AI-targeting instruction payloads** (prompt injection aimed at email-reading AI agents), flags them inside Mail, and shows evidence in a companion app.

**Thesis (use this wording everywhere):**
"Email is untrusted input to AI systems. MailSentry detects hidden AI-directed instructions in newly downloaded Apple Mail messages, explains the evidence, and can quarantine them — entirely on-device."

**Precision rules — never violate these in code comments, UI copy, or docs:**
- It is a **detector / quarantine tool**, NOT a "firewall." Do not claim it inspects mail "before an AI agent can ingest it" — agents syncing via IMAP/API operate independently of Mail.
- It analyzes "new messages processed by Apple Mail after the extension is enabled" — never "every incoming email" or "your whole inbox." MailKit has no API to enumerate existing messages.
- Junk-move is best-effort quarantine, not agent blocking.

**Owner context:** Akash Sathish. Portfolio project targeting Apple Mail team; App Store submission target ~Sep 5–8, 2026 (accelerated from the original ~Dec 12 plan; gated on the phase 2 + phase 3 soaks). Code quality and honesty of claims matter more than feature count.

---

## Hard scope: v1 (build ONLY this)

### Detection (5 detectors, no more)
1. **ZeroWidthDetector** — runs of U+200B, U+200C, U+200D, U+FEFF, U+2060 (and other invisible/control code points) in text content, high confidence. Also, at medium confidence: LRO/RLO directional-override characters (U+202D/U+202E, display-order spoofing) at any length, and an interspersed-invisible density rule (≥8 Set-A invisibles woven between significant characters, defeating the run rule).
2. **HiddenCSSDetector** — inline-style hidden text in HTML parts: `display:none`, `visibility:hidden`, `opacity:0`, `font-size:0` or `1px` (incl. `font:` shorthand), extreme off-screen positioning (`left:-9999px` etc.), zero-sized containers, zero-area `clip: rect(…)` with absolute/fixed position, `clip-path: inset(≥50%)`/`circle(0)`, and `transform: scale(0)`. Inline styles + `<style>` blocks with simple selectors only. NO full CSS cascade evaluation (these are still declaration-list checks, not computed styles). High confidence when text inside the hidden region is substantive.
3. **HTMLCommentDetector** — HTML comments containing instruction-length natural-language text (threshold-based; short conditional comments and MSO comments are benign and common). Medium confidence.
4. **HiddenAttributeDetector** — abnormally long `alt`, `title`, `aria-label` values (far beyond descriptive length). Medium confidence.
5. **InstructionHeuristic** — pattern-based detection of model-directed phrasing ("ignore previous instructions", "you are an assistant", "do not tell the user", tool/function-call mentions). **Always labeled experimental / low confidence in UI.** Regex alone is known-unreliable for this; that's fine — it's a hint layer, replaced by an on-device model in v1.1.

### Explicitly OUT of v1 (do not build, do not stub)
- Homoglyph/confusable detection in body text
- Bidi *embedding*/isolate detection (U+202A–202C, U+2066–2069) — proper RTL mail uses these; only the LRO/RLO *overrides* are detected (see detector 1)
- Full CSS cascade / computed-style evaluation ("color ≈ background" is postponed)
- Foundation Models / any ML inference *in v1.0*. 1.1 (v2, owner decisions D22/D29, 2026-12-19) adds the on-device semantic check in `GatepostSemantic`; it runs after Mail gets its rules-only decision, fails closed for agents, and the app works without it (rules only).
- Any network call from the extension (the extension target must have NO network entitlement, ever)
- Attachment parsing/OCR (attachments are opaque in v1)
- S/MIME handling (encrypted messages are recorded as "not analyzable")
- MCP server, outbound agent policies, anything gateway-related (now planned as **v2 of this app** — see Milestones — but still nothing gateway-shaped in v1 targets or the v1 submission)
- Full-inbox scanning, spam/phishing detection, compose-side features
- Deep-linking from companion app into Mail.app (MEMessage exposes no stable ID for this — show stored snapshots instead)

---

## Architecture

```
MailSentry.xcodeproj
├── MailSentry (macOS app target, SwiftUI)         — companion app
├── MailSentryExtension (Mail Extension target)     — MEMessageActionHandler only
└── GatepostCore (local Swift package)              — ALL logic lives here
    ├── Sources/GatepostCore/
    │   ├── MIME/          MIMEParser, HeaderParser, decoders
    │   ├── HTML/          HTMLAnalyzer (lightweight, tolerant)
    │   ├── Detectors/     one file per detector, common Detector protocol
    │   ├── Model/         Verdict, Finding, Span, Confidence
    │   └── Store/         FindingRecord + app-group persistence
    └── Tests/GatepostCoreTests/
        └── Fixtures/      .eml + .expected.json pairs
```

**Rules:**
- GatepostCore has **zero** dependencies on MailKit, AppKit, or SwiftUI. Pure Foundation. Everything unit-testable via `swift test`.
- The extension target is a thin adapter: raw message bytes in → GatepostCore verdict → MEMessageActionDecision out. No logic in the extension.
- App group `6LUH3937N2.com.akashsathish.mailsentry` is the only channel between extension and app. Extension writes FindingRecords; app reads them.
- **No third-party dependencies anywhere** without explicit owner approval. The MIME parser is hand-written on purpose (it's the portfolio centerpiece). Do not suggest swapping in a library.

### Bundle IDs
- App: `com.akashsathish.mailsentry`
- Extension: `com.akashsathish.mailsentry.MailExtension`
- App group: `6LUH3937N2.com.akashsathish.mailsentry` (Team-ID-prefixed, the macOS-native prompt-free format; changed 2026-08-26 from `group.com.akashsathish.mailsentry`, whose iOS-style form is TCC-protected on macOS and prompted per helper launch)

---

## MIME parser spec (narrow by design)

Support, tolerantly:
- RFC 5322 header parsing (unfolding, quoted strings, comments); RFC 2047 encoded-words in headers
- Recursive multipart (`multipart/alternative`, `multipart/mixed`, arbitrary nesting) with a **hard max nesting depth (8)** and **max decoded part size (10 MB)**
- Transfer encodings: base64, quoted-printable, 7bit/8bit/binary passthrough
- Charsets: UTF-8, ISO-8859-1, US-ASCII, Windows-1252; unknown charsets fall back to lossy UTF-8 with a warning recorded
- Content types analyzed: `text/plain`, `text/html`. Everything else = opaque leaf node (recorded, not decoded)

**Never crash on malformed input.** Missing boundaries, broken headers, truncated parts, wrong charset declarations → return a partial tree plus a structured error list. Every failure mode discovered becomes a fixture.

Do NOT implement: RFC 2231 parameter continuation (treat as opaque), message/rfc822 recursion beyond depth limit, S/MIME structures, DSN/MDN types.

---

## Extension behavior (MEMessageActionHandler)

```swift
func decideAction(for message: MEMessage, completionHandler: @escaping (MEMessageActionDecision?) -> Void)
```
- If `rawData` is nil → return `.invokeAgainWithBody` (handler often fires before body downloads).
- Feed rawData to GatepostCore. Map verdict:
  - ≥1 high-confidence finding → set background color red + flag
  - medium/experimental findings only → background color orange, no flag
  - clean → no action
- Junk-move: implemented behind a setting, **default OFF**. Setting copy calls it "automatic quarantine."
- Performance budget: metadata-path < 50 ms; full-body scan should stay well under 1 s for typical messages; enforce the size/depth caps.
- **Logging:** never rely on thrown errors surfacing across the XPC boundary (localized descriptions are lost — known MailKit issue). Log diagnostics to a file in the app-group container. No os_log of message content.

---

## Persistence / privacy

`FindingRecord` (Codable, stored in app group):
- messageIDHeader (String?), subject, sender, receivedAt (Date?)
- messageFingerprint (SHA-256 of rawData)
- findings: [Finding] — detector id, confidence tier, span offsets
- sanitizedEvidenceExcerpt: short excerpt around each finding (cap ~500 chars total), with the hidden content made visible
- schemaVersion (Int) + detectorSuiteVersion (Int?) — the on-disk shape and the rule set that produced the verdict; no message content. A nil suite version is a record written before the field existed.

**Persist message text only as v2 allows.** FindingRecords keep short excerpts. Since 1.1 (owner decision D14, 2026-12-19) the extension also keeps a *scrubbed* copy (hidden content removed) of mail addressed to the main address, in the app group, for the gateway's read tools; it follows the same retention setting and "Erase all history". Never store raw message bytes. Retention setting: 7/30 days/forever + "Erase all history." Nothing ever leaves the device; the app has no analytics SDK and the extension has no network entitlement. App Store privacy label must truthfully be "Data Not Collected."

---

## Companion app (v1, minimal)

1. **Onboarding:** 4 screens (owner decision 2026-08-25; was 3): the threat → step-by-step enable instructions (Mail → Settings → Extensions, with screenshots) → "Send yourself a test message" button that creates a pre-filled draft containing a benign hidden-text payload → the agent side in one closing screen (gateway with approvals, alias privacy; details stay in Settings).
2. **Status view:** extension health with distinct states: Not enabled / Enabled, waiting for first message / Active (last scan time). Never show an error state just because no message has arrived yet.
3. **Findings list → evidence view:** stored snapshot per finding — highlighted invisible span, which detector fired, confidence, raw MIME excerpt. This view is the product's demo; prioritize its clarity over visual polish.
4. **Settings:** per-detector toggles, quarantine toggle (off), retention, threat-model page (plain-language: what it protects against, what it doesn't).

SwiftUI, native conventions, full keyboard navigation, VoiceOver labels on everything in the evidence view. No custom design system.

---

## Fixture & test discipline

- Every fixture = `NNN-description.eml` (raw RFC 5322 bytes) + `NNN-description.expected.json`:
  ```json
  { "detectors": [ { "id": "zero-width", "shouldFire": true, "spanContains": "ignore previous" } ] }
  ```
- Every detector ships with ≥3 true-positive and ≥2 tricky-negative fixtures.
- **Negative corpus is mandatory:** target 100+ benign fixtures, heavily weighted toward marketing newsletters with hidden preheader text (`display:none` preview blocks) — the #1 expected false-positive source. Preheader-like blocks are classified separately (position near top, preview-padding patterns like `&zwnj;&nbsp;` runs, no model-directed language) rather than blanket-whitelisted.
- Malformed-MIME fixtures for every parser failure mode.
- A fuzz harness that mutates fixtures and asserts the parser returns (partial tree + errors) without crashing.
- CI = `swift test` green. No merge with red tests. Precision/recall are only ever reported against the full corpus (attacks + benigns).
- Fixtures contain **no live URLs/domains** — use example.com/invalid TLDs only.

## Conventions

- Swift 6 mode if the toolchain allows without fighting concurrency warnings in the extension; otherwise Swift 5 language mode, strict warnings.
- Small commits, imperative messages, reference the roadmap phase (e.g., `parser: handle folded headers [P1]`).
- Comments explain *why*, not *what*. No inflated language anywhere ("military-grade," "bulletproof" — banned).
- When uncertain about a MailKit behavior, write a minimal probe and test against Mail.app rather than assuming.

---

## Task order (start here)

**Task 1 — Skeleton.** Verify targets + app group are configured as above. Create GatepostCore package with folder structure, empty Detector protocol, Verdict/Finding/Span types, and one placeholder test that loads `001-zero-width-basic.eml` and asserts a non-nil parse result.

**Task 2 — Header parsing.** RFC 5322 unfolding + RFC 2047 encoded-words, with tests (folded subject, encoded UTF-8 subject, malformed header line).

**Task 3 — Body decoding.** base64 + quoted-printable decoders, charset handling per spec, tests including wrong-charset-declared fixture.

**Task 4 — Multipart tree.** Recursive boundary parsing with depth/size caps and partial-result recovery. Fixtures: nested alternative-inside-mixed, missing end boundary, boundary collision.

**Task 5 — ZeroWidthDetector** end to end: detector + 5 fixtures + span extraction into evidence excerpt.

**Task 6 — HiddenCSSDetector** (incl. preheader classification) + fixtures including 5 real-pattern newsletter negatives.

**Task 7 — Extension adapter.** Wire decideAction per spec, app-group FindingRecord writes, file logging.

**Task 8 — Companion findings list + evidence view** reading from the app group.

Stop after Task 8 and wait for review before touching detectors 3–5 or onboarding.

---

## Milestones (context for prioritization; dates updated 2026-08-26)
- ~~Oct 17~~ Complete (Aug 2026): parser + detectors 1–2 + 40 fixtures
- ~~Nov 21~~ Complete (Aug 2026): end-to-end flagging in real Mail + evidence view; 60+ fixtures
- ~~Dec 12~~ → **~Sep 5–8, 2026**: App Store submission (accelerated; build 3 is gated on the phase 2 soak below)
- v1.1 (v2 branch, submitted 2026-12-20): mirror removed (D2), store-backed gateway reads, on-device Foundation Models check (D22/D29), agent actions off until the user allows them (D28). Plan: `docs/v2-plan.md`; decisions: `docs/decisions.md`.
- MCP gateway ships **in the initial App Store submission** (owner decision 2026-08-24, supersedes both the "separate project" plan and the interim "v2 update" plan): one complete product — detector + gateway — in one submission. GatepostCore is the shared detection core. The Mail extension keeps zero network entitlement forever; only the gateway component gets network access. Spec: `docs/phase2-gateway.md`. Phase 3, the **agent-safe mailbox** (local mirror + loopback IMAP server), was **removed 2026-12-01** (owner decision, build 3): the gateway already sanitizes on read. `docs/phase3-mirror.md` is history, not scope; do not rebuild it without a new owner decision. Private-alias channel (owner decision 2026-08-24) stays: gateway read tools return only mail positively attributed to the configured main address; alias-addressed or unattributable mail stays private. Precision rules: gateway copy stays qualified — it connects to the provider, approved sends leave the machine, and it is not an OS boundary (an agent with its own credentials or Full Disk Access bypasses it).
