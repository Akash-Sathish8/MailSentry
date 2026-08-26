# MailSentry

> Email is untrusted input to AI systems. MailSentry detects hidden AI-directed
> instructions in newly downloaded Apple Mail messages, explains the evidence, and can
> quarantine them — entirely on-device.

Attackers hide instructions in email where people can't see them but AI assistants can:
invisible Unicode, CSS-hidden text, HTML comments, oversized metadata. MailSentry is one
macOS app with three cooperating pieces around a shared, hand-written detection core:

1. **Detector** — a Mail extension (MEMessageActionHandler) that flags new messages
   containing hidden text directly in Apple Mail, with an evidence viewer in the
   companion app: the hidden span highlighted, the detector that fired, the confidence,
   the raw MIME excerpt.
2. **Gateway** — a local MCP server so AI agents (Claude Desktop, Claude Code, any MCP
   client) read your mail with hidden content already removed, and every send/move/flag
   they request waits for your explicit approval, with rate limits even after approval.
3. **Safe Mailbox** — a launchd mirror that copies sanitized versions of new inbox mail
   into a local store, served read-only to any agent over loopback IMAP
   (127.0.0.1:1143) with app-generated credentials. No second account; sanitized copies
   never leave your Mac.

No servers, no analytics, no accounts. The Mail extension holds **no network
entitlement** — it cannot phone home by construction. App Store privacy label:
Data Not Collected.

## Honest limits

This project treats claim precision as a feature. The short version:

- The extension scans **new messages** Apple Mail processes after you enable it; it
  cannot scan your existing inbox, and it is **not a firewall** — apps holding their own
  mail credentials read your mail outside MailSentry's control.
- Gateway protection applies only to agents routed through it.
- Sanitized does not mean trustworthy: only hidden-text vectors are removed;
  instructions in visible text pass through.
- Quarantine is best-effort (moves flagged mail to Junk).

## Architecture

```
                       Apple Mail
                           │ new message (MailKit)
                 ┌─────────▼──────────┐
                 │ MailSentryExtension │  sandbox, network DENIED
                 └─────────┬──────────┘
                           │ FindingRecords (app group)
   MCP client        ┌─────▼─────┐        launchd (SMAppService)
  (Claude etc.)──────▶ Companion │◀───────────┐
      │ stdio        │    app    │            │
┌─────▼──────────────┴───────────┴────────────▼─────────────┐
│ Helper (Contents/Helpers) — one binary, three modes:       │
│  MCP gateway · mirror (60 s one-shot) · imapd (127.0.0.1)  │
└────────────────────────────────────────────────────────────┘
         │ TLS 993/465, user's own provider, keychain-only creds
```

- **GatepostCore** — MIME parser (RFC 5322/2047, tolerant, never crashes on malformed
  input) + five detectors + persistence. Pure Foundation, zero dependencies,
  fixture-tested (`.eml` + expected-verdict pairs, benign-heavy corpus, fuzz harness).
- **GatewayCore** — MCP framing, minimal IMAP4rev1/SMTP clients, sanitization, approval
  policy engine, mirror engine, loopback IMAP server. Tested against recorded
  transcripts; no live network in tests.
- Everything is hand-written on purpose — narrow, tolerant, auditable subsets are the
  point of the project. No third-party dependencies anywhere.

## Build & test

```sh
swift test --package-path GatepostCore    # parser + detectors + corpus
swift test --package-path GatewayCore     # gateway + mirror + imapd
xcodebuild -project MailSentry.xcodeproj -scheme MailSentry build
```

## Repo map

| Path | What it holds |
|---|---|
| `CLAUDE.md` | Scope source of truth, precision rules, architecture |
| `docs/product-overview.md` | Product overview + Mac App Store plan |
| `docs/phase2-gateway.md` | Gateway spec + build status + soak checklist |
| `docs/phase3-mirror.md` | Safe Mailbox spec + soak checklist (submission gate) |
| `docs/appstore-metadata.md` | App Store Connect metadata, verbatim |
| `GatepostCore/` | Detection core (SwiftPM package) |
| `GatewayCore/` | Gateway/mirror core (SwiftPM package) |
| `MailSentry/`, `MailSentryExtension/`, `MailSentryGateway/` | App, extension, helper targets |
