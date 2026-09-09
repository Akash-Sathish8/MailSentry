# Reply to App Review — Guideline 2.1 (Information Needed)

Submission ID 4fa80547-2be9-405b-bd2b-d6f1d4f35553 · macOS App 1.0 (1).
Paste the block below into **Reply to App Review**, and also paste it into
**App Review Information → Notes** so future submissions carry it. Attach
`demo/MailSentry-demo.mp4` (or link it) as the screen recording.

Before sending: (a) generate a FRESH app-specific password for the demo
account and put it ONLY in the Connect review-notes field — never here (public
repo); (b) confirm the tested-device list matches the machine(s) you actually
ran the soak on.

---

Thank you for the review. MailSentry is a free macOS utility with no accounts,
no purchases, and no user-generated content. Answers to each item below.

**1. Screen recording (attached).**
A continuous screen recording made on a physical Mac (MacBook Air, Apple M4,
macOS 26.5.2) is attached: `MailSentry-demo.mp4`. It begins by launching the
app and walks the core flow — enabling the Mail extension in Apple Mail,
creating a benign test message with hidden text, the message arriving flagged
in the inbox, the evidence view that reveals the hidden content with the
detector and confidence, then the optional agent gateway (an approval being
granted) and the optional local Safe Mailbox.
The app has no account registration, login, or account-deletion flow; no paid
content, purchases, or subscriptions; and no user-generated content, so those
flows are not shown. The only permission prompts are user-initiated and shown
in the recording: enabling the extension inside Apple Mail, and (for the
optional Safe Mailbox) approving two background items in System Settings →
Login Items. The app requests no location, contacts, camera, microphone, or
App Tracking Transparency access.

**2. Devices and operating systems tested.**
- MacBook Air (Mac16,13), Apple M4 — macOS 26.5.2 (build 25F84).
  [Add any additional Macs / macOS versions you tested on here.]

**3. What the app does, who it's for, the problem and value.**
Email is untrusted input to AI systems. MailSentry detects hidden, AI-directed
instructions ("prompt injection") in newly downloaded Apple Mail messages,
explains the evidence, and can quarantine them. Attackers hide instructions
where people can't see them but AI assistants can: invisible Unicode
characters, CSS-hidden text, instruction-length HTML comments, and oversized
attributes. MailSentry's Mail extension scans each new message Apple Mail
processes after the user enables it, flags what it finds in the inbox, and
shows the exact hidden content as evidence with the detector and confidence
that produced it.
Target audience: macOS users — especially anyone connecting an AI assistant to
their email — who want to see and contain hidden instructions before an
assistant acts on them. Value: it makes invisible email payloads visible and
lets AI agents read mail with hidden content already removed, without handing
them the mailbox password.

**4. Setup and access instructions (with demo credentials).**
No login is required to use the core scanner. To exercise it on the review
machine:
1. Add the demo IMAP account (credentials in the fields below) to Apple Mail.
2. Mail → Settings → Extensions → enable MailSentry.
3. Open MailSentry and, in onboarding, press "Create Test Message"; send the
   pre-filled draft to the same account.
4. When Apple Mail downloads it, the message is flagged in the inbox and the
   finding — with the hidden text made visible — appears in MailSentry's
   Findings list.
Optional gateway / Safe Mailbox: Settings → Gateway, enter the demo IMAP
account + app password; then Settings → Safe Mailbox → enable, and approve the
two background items in System Settings → Login Items. The local read-only
endpoint's host/port/username/password appear in that same pane; any IMAP
client on the machine can connect to 127.0.0.1:1143 to read the sanitized
copies.
Demo account: agentakash305@gmail.com (IMAP imap.gmail.com:993, SMTP
smtp.gmail.com:465). App-specific password: [PASTE FRESH PASSWORD IN CONNECT
ONLY].

**5. External services, tools, and platforms used.**
None operated by the developer, and no third-party SDKs. MailSentry has no
back-end servers, no analytics, no authentication service, no payment
processor, and no cloud or AI/ML service. Detection runs entirely on the Mac
using the app's own code (the Mail extension holds no network entitlement at
all). The only external network endpoint any component contacts is **the
user's own email provider**, over standard IMAP/SMTP with TLS (e.g. Gmail at
imap.gmail.com:993 / smtp.gmail.com:465), using an app-specific password the
user supplies; this is used only by the optional gateway/Safe Mailbox
features. For AI-agent interoperability the app can expose a **local** helper
over the open Model Context Protocol (MCP); this is a local stdio/loopback
mechanism that a user's own AI client launches — it sends nothing to the
developer.

**6. Regional differences.**
None. The app behaves identically in all regions. There is no region-specific
content, no geo-gating, and no region-dependent data provider; it operates
solely on the user's own mail on their own Mac.

**7. Regulated industry / protected third-party material.**
Not applicable. MailSentry is a personal security utility; it does not operate
in a regulated industry and includes no licensed or protected third-party
content or data. The Model Context Protocol it interoperates with is an open,
publicly documented standard. Mail credentials are the user's own, stored only
in the macOS keychain on the user's Mac and used only to reach the user's own
mail provider; nothing is transmitted to the developer, so the "Data Not
Collected" privacy label is accurate.

We're happy to walk through any of this on a call if helpful. Thank you.
