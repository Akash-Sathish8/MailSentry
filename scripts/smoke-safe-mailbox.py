#!/usr/bin/env python3
"""Agent-side smoke driver for the local safe mailbox (M7 live smoke).

Acts exactly like an agent would: plain-TCP imaplib session against the
localhost imapd, read-only EXAMINE of INBOX. Three modes:

  list                       dump UID / Date / From / Subject / Message-ID for
                             every message in the safe mailbox
  watch <marker>             poll until a message whose Subject contains
                             <marker> appears; print elapsed seconds, verify
                             threading headers survived sanitization, dump the
                             sanitized body
  assert-absent <marker>     poll for --window seconds and FAIL if a message
                             whose Subject contains <marker> ever appears
                             (privacy check: plus-alias / BCC mail must never
                             be mirrored)

Credentials come from the environment (Settings → Safe Mailbox shows them;
hit Regenerate Password first so the probe credential is replaced):

  MAILSENTRY_LOCAL_USER  MAILSENTRY_LOCAL_PASS
  MAILSENTRY_LOCAL_PORT  (optional, default 1143)

Exit code 0 = check passed, 1 = check failed, 2 = setup problem (connect,
login, env). Stdlib only; no third-party dependencies (repo rule).
"""

import argparse
import email
import email.policy
import imaplib
import os
import sys
import time


def connect():
    user = os.environ.get("MAILSENTRY_LOCAL_USER")
    password = os.environ.get("MAILSENTRY_LOCAL_PASS")
    port = int(os.environ.get("MAILSENTRY_LOCAL_PORT", "1143"))
    if not user or not password:
        print("setup: MAILSENTRY_LOCAL_USER / MAILSENTRY_LOCAL_PASS not set "
              "(copy from Settings → Safe Mailbox)", file=sys.stderr)
        sys.exit(2)
    try:
        client = imaplib.IMAP4("127.0.0.1", port)
    except OSError as exc:
        print(f"setup: cannot connect to 127.0.0.1:{port} — is the safe "
              f"mailbox enabled? ({exc})", file=sys.stderr)
        sys.exit(2)
    try:
        client.login(user, password)
    except imaplib.IMAP4.error as exc:
        print(f"setup: login refused ({exc}) — regenerate the password in "
              "Settings → Safe Mailbox and re-export the env vars",
              file=sys.stderr)
        sys.exit(2)
    status, counts = client.select("INBOX", readonly=True)
    if status != "OK":
        print(f"setup: EXAMINE INBOX failed: {counts}", file=sys.stderr)
        sys.exit(2)
    return client


def fetch_all(client):
    """Return [(uid, Message)] for every message in the safe mailbox."""
    status, data = client.uid("SEARCH", None, "ALL")
    if status != "OK" or not data or not data[0]:
        return []
    out = []
    for uid in data[0].split():
        status, parts = client.uid("FETCH", uid, "(RFC822)")
        if status != "OK" or not parts or parts[0] is None:
            continue
        raw = parts[0][1]
        out.append((uid.decode(),
                    email.message_from_bytes(raw, policy=email.policy.default)))
    return out


def refreshed(client):
    """Re-EXAMINE so a fresh mirror append becomes visible to this session."""
    client.select("INBOX", readonly=True)
    return client


def summarize(msg):
    return (f"From: {msg.get('From', '?')} | Subject: {msg.get('Subject', '?')}"
            f" | Message-ID: {msg.get('Message-ID', 'MISSING')}"
            f" | Date: {msg.get('Date', '?')}")


def cmd_list(client, _args):
    messages = fetch_all(client)
    print(f"{len(messages)} message(s) in the safe mailbox")
    for uid, msg in messages:
        print(f"  UID {uid}: {summarize(msg)}")
    return 0


def cmd_watch(client, args):
    started = time.monotonic()
    deadline = started + args.window
    while time.monotonic() < deadline:
        for uid, msg in fetch_all(refreshed(client)):
            if args.marker in (msg.get("Subject") or ""):
                elapsed = time.monotonic() - started
                print(f"PASS: marker {args.marker!r} appeared after "
                      f"{elapsed:.0f}s (UID {uid})")
                print(f"  {summarize(msg)}")
                for header in ("References", "In-Reply-To"):
                    value = msg.get(header)
                    if value:
                        print(f"  {header}: {value}")
                if not msg.get("Message-ID"):
                    print("FAIL: Message-ID missing — threading would break")
                    return 1
                body = msg.get_body(preferencelist=("plain", "html"))
                content = body.get_content() if body else "(no body part)"
                print("  --- sanitized body (first 500 chars) ---")
                print("  " + content[:500].replace("\n", "\n  "))
                return 0
        time.sleep(args.poll)
    print(f"FAIL: marker {args.marker!r} did not appear within "
          f"{args.window}s — check mirror-state.json lastError and the "
          "Activity tab")
    return 1


def cmd_assert_absent(client, args):
    deadline = time.monotonic() + args.window
    while time.monotonic() < deadline:
        for uid, msg in fetch_all(refreshed(client)):
            if args.marker in (msg.get("Subject") or ""):
                print(f"FAIL: private message {args.marker!r} leaked into the "
                      f"safe mailbox (UID {uid}) — {summarize(msg)}")
                return 1
        time.sleep(args.poll)
    print(f"PASS: marker {args.marker!r} never appeared over {args.window}s")
    return 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["list", "watch", "assert-absent"])
    parser.add_argument("marker", nargs="?",
                        help="Subject substring to watch for / assert absent")
    parser.add_argument("--window", type=int, default=120,
                        help="seconds to keep polling (default 120)")
    parser.add_argument("--poll", type=int, default=5,
                        help="seconds between polls (default 5)")
    args = parser.parse_args()
    if args.mode != "list" and not args.marker:
        parser.error(f"{args.mode} requires a marker")

    client = connect()
    try:
        if args.mode == "list":
            code = cmd_list(client, args)
        elif args.mode == "watch":
            code = cmd_watch(client, args)
        else:
            code = cmd_assert_absent(client, args)
    finally:
        try:
            client.logout()
        except Exception:
            pass
    sys.exit(code)


if __name__ == "__main__":
    main()
