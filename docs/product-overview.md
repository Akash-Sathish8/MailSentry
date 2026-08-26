# MailSentry — Product Overview & Mac App Store Plan

Drafted 2026-08-26 during the submission sprint. This document is descriptive and
decision-support: it says what the product is, where it stands, and how to win on the
Mac App Store. **CLAUDE.md remains the source of truth for scope**; where this document
and CLAUDE.md disagree, CLAUDE.md wins and this document has a bug.

Every factual claim here was verified against the repo on 2026-08-26 (entitlement files,
project settings, fixture corpus, test runs). Claims inherited from spec docs carry their
date.

---

## The product in one paragraph

> Email is untrusted input to AI systems. MailSentry detects hidden AI-directed
> instructions in newly downloaded Apple Mail messages, explains the evidence, and can
> quarantine them — entirely on-device.

One Mac App Store submission, three cooperating pieces around one shared detection core
(GatepostCore, a hand-written MIME parser + five detectors):

1. **Detector** — a Mail extension that flags new messages containing hidden text inside
   Apple Mail, with an evidence viewer in the companion app.
2. **Gateway** — a local MCP server so AI agents (Claude Desktop, Claude Code, any MCP
   client) read sanitized mail and need per-action user approval to send, move, or flag.
3. **Safe Mailbox** — a launchd mirror that copies sanitized versions of new inbox mail
   into a local store, served read-only to any agent over loopback IMAP
   (127.0.0.1:1143) with app-generated credentials — the Proton Mail Bridge pattern.

No servers, no analytics, no accounts. Privacy label: **Data Not Collected** (truthful —
see [Trust model](#how-it-fits-together-trust-model)).

## Who it's for

- **Mac users wiring AI agents to their email** — the primary buyer. They currently hand
  agents raw mailbox credentials; MailSentry gives them sanitized reads + approval-gated
  writes instead.
- **Security-conscious Apple Mail users** who want to see what's hidden in their mail,
  agent or not.
- **The Apple Mail team** (portfolio audience). The repo is public; code honesty and
  claim precision are product features here, not just ethics.

---

## The three pillars

### 1. Detector (Mail extension)

**What it does.** A MEMessageActionHandler scans each new message Apple Mail processes
after the extension is enabled. Five detectors, each with a fixed confidence tier:

| Detector | Fires on | Confidence |
|---|---|---|
| ZeroWidth | Runs of invisible Unicode (U+200B/C/D, U+FEFF, U+2060…) | High |
| HiddenCSS | `display:none`, zero-size, off-screen text with substantive content | High |
| HTMLComment | Instruction-length natural language in comments | Medium |
| HiddenAttribute | Abnormally long alt/title/aria-label values | Medium |
| InstructionHeuristic | Model-directed phrasing ("ignore previous instructions") | Experimental, labeled as such in UI |

High-confidence findings → red background + flag in Mail; medium/experimental → orange.
Optional automatic quarantine (move to Junk), **default off**. Evidence (highlighted
hidden span, detector, confidence, raw MIME excerpt) shows in the companion app.

**Honest limits (stated in-app and in the listing):** scans new messages only — MailKit
cannot enumerate the existing inbox; not a firewall — apps holding their own credentials
read mail outside MailSentry's control; quarantine is best-effort.

### 2. Gateway (MCP server for agents)

**What it does.** A sandboxed helper in `Contents/Helpers`, launched over stdio by the
MCP client. Read tools return **visible text only** — hidden regions are replaced with a
visible `[MailSentry removed hidden content: <detector>]` placeholder and every message
carries a verdict. Mutating tools (`send_message`, `move_message`, `mark_read`,
`flag_message`) return `pending_approval`; the companion app shows the full action for
approve/deny, with expiry (15 min default) and a send rate limit (10/hour default) even
after approval. Outbound bodies are scanned too — an injected agent can't use the user's
identity to relay hidden payloads.

**Honest limits:** protects only agents routed through it; iCloud/Outlook are read-only
in 1.0 (they require 587 STARTTLS submission, not yet spoken); one account; app-specific
passwords, no OAuth yet.

### 3. Safe Mailbox (local sanitized mirror)

**What it does.** A launchd agent runs one mirror cycle every 60 s: fetch new inbox mail
read-only (BODY.PEEK) → sanitize → rebuild as clean text/plain → append to a local store
in the app group. A second launchd agent serves that store **read-only** over
loopback-only IMAP (binds 127.0.0.1:1143, loopback interface required, app-generated
160-bit credentials). Any agent in any app reads sanitized copies without ever holding
real mailbox credentials. No second account; sanitized copies never leave the Mac.

**Privacy boundary built in:** default-private attribution. Only mail positively
attributed to the configured main address is mirrored or returned by gateway reads;
alias-addressed (`user+tag@`), BCC'd, and unattributable mail stays private. Fails
closed: the agent may see less than the inbox, never more.

**Honest limits:** Mac must be on, awake, logged in; up to 60 s lag; new INBOX mail
only; attachments/HTML/links stripped; 500 messages / 90 days retention; sanitized ≠
trustworthy — visible-text instructions pass through.

---

## How it fits together (trust model)

```
                       Apple Mail
                           │ new message (MailKit)
                 ┌─────────▼──────────┐
                 │ MailSentryExtension │  sandbox, network DENIED (network.client=false)
                 └─────────┬──────────┘
                           │ FindingRecords (app group)
   MCP client        ┌─────▼─────┐        launchd (SMAppService)
  (Claude etc.)──────▶ Companion │◀───────────┐
      │ stdio        │    app    │            │
┌─────▼──────────────┴───────────┴────────────▼─────────────┐
│ Helper (Contents/Helpers) — one binary, three modes:       │
│  MCP gateway · mirror (60 s one-shot) · imapd (127.0.0.1)  │
│  sandbox + network.client + network.server (loopback only) │
└────────────────────────────────────────────────────────────┘
         │ TLS 993/465, user's own provider, keychain-only creds
```

**Per-target entitlements (verified from the .entitlements files, 2026-08-26):**

| Target | Sandbox | Network | Other |
|---|---|---|---|
| MailSentry (app) | ✅ | none | app group, shared keychain group, user-selected files read-only |
| MailSentryExtension | ✅ | **explicitly denied** (`network.client=false`) | app group |
| MailSentryGateway (helper) | ✅ | client + server (server = loopback imapd, commented inline) | app group, shared keychain group |

**Why "Data Not Collected" is truthful:** no analytics SDK anywhere; the extension cannot
reach the network by construction; the helper's only network use is the user's own
IMAP/SMTP servers with user-supplied credentials that live only in the keychain; the
developer operates no servers and receives nothing. Evidence excerpts (~500 chars max,
never full bodies) are stored locally with user-controlled retention and one-click erase.

---

## Where the product stands (2026-08-26)

| Area | Status | Evidence |
|---|---|---|
| GatepostCore (parser + 5 detectors) | Done | **140 tests / 26 suites green today** |
| GatewayCore (MCP, IMAP, SMTP, sanitize, policy, mirror, imapd) | Code complete | **146 tests / 31 suites green today** |
| Fixture corpus | 93 .eml (72 benign, 56 newsletter-family, 12 preheader) | counted today; CLAUDE.md aspires to 100+ benign — gap noted below |
| Sandbox/exec/keychain/TLS feasibility | Proven on hardware | G1 probe PASS (2026-08-24), M0 + M7d probes PASS (2026-08-25) |
| Companion app (onboarding ×4, status, findings, evidence, approvals, activity, gateway + safe-mailbox settings) | Built | 18 SwiftUI files; M7 commits through 92e6ae3 |
| App icon, version 1.0 (1), category Utilities, export-compliance NO | Set in project | verified in pbxproj |
| Metadata + review notes + privacy policy | Drafted, M7-consistent | `docs/appstore-metadata.md` (rewritten 2026-08-26) |
| Repo public, privacy page on GitHub Pages, paid dev account | Done | sprint notes 2026-08-26 |

**Remaining before submission (the only work that matters this week):**

1. Push main; confirm privacy + support URLs return 200.
2. **G8 + M6/M7 combined live soak** — real account, real agent, the 12-item checklist
   in `docs/phase3-mirror.md` recorded in-doc. This is the submission gate.
3. VoiceOver + keyboard pass on gateway/safe-mailbox views (G8 remainder).
4. Screenshots (7-shot list in `docs/appstore-metadata.md`, seeded with real-looking data).
5. Connect: create record, paste metadata verbatim, fresh demo app password
   (Connect-only, never the repo), upload build, submit. Target **~Sep 5–8**.

---

## Mac App Store optimization plan

### Listing

Current draft (in `docs/appstore-metadata.md`) is precision-rule-clean and M7-current.
Three findings from this review:

**Finding 1 — the `phishing` keyword should go.** The app deliberately does not do
phishing/spam detection (CLAUDE.md scope), and the description's honest-limits section
says so implicitly. An irrelevant keyword is both a guideline 2.3.7 risk and a violation
of the project's own honesty ethos. Proposed replacement (87→92 chars):

`email,security,prompt injection,AI,agent,hidden text,scanner,mail extension,MCP,privacy,imap`

(`scanner` and `imap` are things the app literally is/speaks. Do **not** substitute
`claude` or other trademarks — 2.3.7 again.)

**Finding 2 — the subtitle sells one pillar of three.** "Hidden-text scanner for Mail"
(28 chars) is honest and Mail-searchable, but the subtitle is indexed for search and
never mentions AI — the actual differentiator and the term the target buyer searches.
Option to consider: `Finds hidden text aimed at AI` (29 chars). Trade-off: loses the
word "Mail" (partially covered by the app name). Owner call; current subtitle is
acceptable if unsure.

**Finding 3 — description structure is MAS-ready.** Thesis first, concrete detector
list, agent section, honest limits last. Keep. The "HONEST LIMITS" block is unusual on
the store and is a feature: it pre-answers reviewer skepticism and builds trust with the
exact audience this app targets.

### Category & pricing

- **Utilities** (set in project) — correct. Developer Tools would misfile the primary
  Mail-user audience; Productivity is more crowded and less accurate.
- **Free, no IAP** (confirmed 2026-08-26) — right for a portfolio product; removes
  business-model review questions entirely.

### Screenshots

The 7-shot list in `docs/appstore-metadata.md` is well-ordered (evidence view first —
the product's proof — then findings, Mail flag, approvals, gateway, safe mailbox,
onboarding thesis). Two execution notes:

- Seed data before capture: a few real-pattern flagged messages, one pending send
  approval with a readable body, non-zero mirrored/kept-private counts.
- 2880×1800 (Retina) over 1280×800; redact the real address in the gateway shot.

### Review-risk register

The unusual parts of this app, and where each is already mitigated. The review notes in
`docs/appstore-metadata.md` address all of these — paste them verbatim.

| # | Risk | Mitigation (already in place) |
|---|---|---|
| 1 | Helper binary exec'd by third-party apps (Claude Desktop) from `Contents/Helpers` | G1 probe proved sandbox/keychain/network hold under third-party exec; review notes explain the pattern plainly |
| 2 | `network.server` entitlement on the helper | Loopback-only by construction (binds 127.0.0.1 + requires loopback interface + LOGIN); inline entitlement comment; dedicated review-notes paragraph |
| 3 | Two background LaunchAgents | SMAppService (the sanctioned API), user-approvable in Login Items, embedded plists; review notes include the approval steps |
| 4 | App asks for mail credentials | Keychain-only storage, direct-to-provider TLS, demo account + fresh app password in Connect notes; privacy policy live before submission |
| 5 | "Security app" claims scrutiny (2.3.1) | Precision rules + banned-phrase list enforced across all copy; fix Finding 1 to close the last inconsistency |
| 6 | Privacy label challenge (5.1.1/5.1.2) | "Data Not Collected" defensible line-by-line (see Trust model); no analytics SDK to discover |
| 7 | Reviewer can't reproduce (no mail arrives) | Onboarding "Create Test Message" button gives a one-click reproduction path; spelled out in review notes; optional demo video recommended |

**Predicted rejection theme, if any: risk #1** — it is the least App-Store-common pattern.
If rejected, the response path is the G1 evidence + the fact that the helper is inert
until the user configures it. Do not preemptively weaken the feature.

### Deployment target (open decision, non-blocking)

`MACOSX_DEPLOYMENT_TARGET = 26.0` — current-OS-only. API floors are far lower (MailKit
12+, SMAppService 13+), so this narrows the installable base to macOS 26 users.
**Recommendation: keep for 1.0.** Lowering now means an API audit + multi-OS testing
inside the submission window for an audience this portfolio project doesn't need.
Revisit only if adoption becomes a goal.

### Post-approval

- Respond to the first reviews personally; this audience rewards it.
- No ratings prompt in 1.0 (nothing is instrumented; keep it that way).
- v1.1 (Foundation Models detector layer) is the natural first update — see Roadmap.

---

## Ease-of-use plan

The product has three unavoidable friction moments. Each already has a designed answer;
the job this week is verifying them in the soak, not adding features.

| Friction | Where it hits | Designed answer |
|---|---|---|
| Enabling the Mail extension (Mail → Settings → Extensions) | Onboarding | Step-by-step screen with screenshots; Status view distinguishes Not enabled / Enabled-waiting / Active and **never shows an error just because no mail arrived** |
| Proving it works | First 2 minutes | "Send yourself a test message" button creates a pre-filled draft with a benign hidden payload — flag appears in Mail, evidence appears in the app. This is the aha moment; it opens the review notes too |
| Login Items approval (two background agents) + app-password entry | Gateway/Safe Mailbox setup | Settings shows honest state when agents are off; provider autodetect + app-password help links + Test Connection; per-client MCP config snippet with copy button; credentials shown with copy buttons + Regenerate |

Post-1.0 candidates (explicitly not now): guided "connection doctor" for failed IMAP
setups; onboarding completion detection (auto-advance when the extension goes Active).

---

## Accuracy: claims governance

The precision rules live in CLAUDE.md and the two phase specs. The short list that every
piece of public copy must survive:

- Detector, **not firewall**; "new messages processed by Apple Mail after enabling" —
  never "every incoming email" or "your whole inbox."
- Gateway protection applies **only to agents routed through it**.
- "Sanitized copies never leave your Mac" — **Safe Mailbox copy only**. Gateway copy
  stays qualified (it connects to the provider; approved sends leave the machine).
- "Entirely on-device" never appears in a sentence that covers the Safe Mailbox serving
  path or gateway.
- Sanitized ≠ trustworthy; visible-text instructions pass through. Say so.
- Banned everywhere: "firewall", "every incoming email", "blocks AI agents",
  "military-grade", "bulletproof".

**Claim → what makes it true** (spot-check these before submission, all verified today
unless dated):

| Public claim | Ground truth |
|---|---|
| "The extension has no network access at all" | `network.client=false` in MailSentryExtension.entitlements |
| "Every action waits for your explicit approval" | Default policy: all mutating tools queue as `pending_approval`; expiry 15 min; send rate limit 10/hour post-approval |
| "Served only over a connection that never leaves your Mac" | imapd binds 127.0.0.1 + requires loopback interface (M7d probe PASS) |
| "Agents… cannot change or send anything through the safe mailbox" | imapd is read-only by construction |
| "Never full message bodies" stored | FindingRecord stores ~500-char sanitized excerpts; retention setting + erase-all |
| "No second account to create" | External-destination code removed in M7b (git fd6ad6d) |
| Rebuilt safe-mailbox copies are clean | M2 corpus invariant: every rebuilt message must itself scan clean |

**Known accuracy debt (fix when touched, none blocks submission):**

1. **CLAUDE.md staleness** — owner-context line still says "submission target ~Dec 12,
   2026" and the milestone list still shows Oct 17 / Nov 21 / Dec 12; the operative
   target is ~Sep 5–8 (phase3, 2026-08-25). Update after submission to keep the
   source-of-truth doc true.
2. **Benign corpus 72 vs the 100+ target** — the weighting is right (56
   newsletter-family, the #1 false-positive source) but the count is short. Grow it as
   false positives surface in the soak; don't pad it artificially.
3. **No README in a public portfolio repo** — the intended audience lands on the repo
   root and sees a file listing. A short README (thesis, three pillars, links to this
   doc + CLAUDE.md + specs, build instructions) is high-leverage and zero-risk.

---

## Roadmap after 1.0

In rough order; none is committed beyond v1.1:

1. **v1.1 — Foundation Models detector layer** (design exists): on-device model replaces
   the regex InstructionHeuristic as the semantic hint layer.
2. **STARTTLS submission (587)** → unlocks send for iCloud/Outlook (read-only in 1.0).
3. **OAuth** (Gmail first) → removes the app-password friction.
4. **Homoglyph/confusable detection**; full CSS cascade ("color ≈ background").
5. Multiple accounts; IMAP IDLE (replace 60 s polling); attachment handling.

## Open decisions for Akash

1. **Keywords:** drop `phishing` per Finding 1? (Recommended: yes, use the proposed string.)
2. **Subtitle:** keep "Hidden-text scanner for Mail" or switch to an AI-forward variant?
   (Either defensible; see Finding 2.)
3. **README:** add the short one before pushing main? (Recommended: yes — 30 minutes,
   portfolio-critical.)
4. **Deployment target 26.0:** keep for 1.0 (recommended) or lower later.

## Document map

| Doc | What it holds |
|---|---|
| `CLAUDE.md` | Scope source of truth, precision rules, v1 architecture |
| `docs/phase2-gateway.md` | Gateway spec + G1–G8 status and deviations |
| `docs/phase3-mirror.md` | Safe Mailbox spec, M-series status, **the combined soak checklist (submission gate)** |
| `docs/appstore-metadata.md` | Everything App Store Connect needs, verbatim |
| `docs/privacy.html` | Live privacy policy (GitHub Pages) |
| This file | Product overview, MAS plan, claims governance |
