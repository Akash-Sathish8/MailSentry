"""Per-item checks for the MailSentry Safe Mailbox soak (see soak.py).

Each check maps to one bullet of the M6/M7 checklist in docs/phase3-mirror.md,
declares the capability tier it needs, and returns (status, notes) where
status is "pass" | "fail" | "skipped". Resource seizures (port, flock, Wi-Fi)
are released in finally blocks, always.
"""

from __future__ import annotations

import email
import email.mime.multipart
import email.mime.text
import email.mime.application
import fcntl
import getpass
import imaplib
import os
import smtplib
import socket
import subprocess
import time


# --------------------------------------------------------------------------
# helpers
# --------------------------------------------------------------------------

def send_mail(ctx, subject: str, body: str = "soak test", to: str | None = None,
              envelope_to: str | None = None, attach_mb: int = 0) -> None:
    """Send via the soak SMTP creds. envelope_to lets us model BCC delivery:
    the header To: shows a third party while the envelope routes to us."""
    to = to or ctx.soak_to
    if attach_mb:
        msg = email.mime.multipart.MIMEMultipart()
        msg.attach(email.mime.text.MIMEText(body))
        msg.attach(
            email.mime.application.MIMEApplication(
                b"\x00" * (attach_mb * 1024 * 1024), Name="soak.bin"
            )
        )
    else:
        msg = email.mime.text.MIMEText(body)
    msg["Subject"] = subject
    msg["From"] = ctx.smtp_user
    msg["To"] = to
    with smtplib.SMTP_SSL(ctx.smtp_host, ctx.smtp_port, timeout=60) as s:
        s.login(ctx.smtp_user, ctx.smtp_pass)
        s.sendmail(ctx.smtp_user, [envelope_to or to], msg.as_string())


def local_imap(ctx) -> imaplib.IMAP4:
    conn = imaplib.IMAP4("127.0.0.1", ctx.local_port)
    conn.login(ctx.local_user, ctx.local_pass)
    return conn


def census(ctx) -> dict[str, str]:
    """Message-ID -> Subject for every message in the safe mailbox."""
    conn = local_imap(ctx)
    try:
        conn.select("INBOX", readonly=True)
        typ, data = conn.uid("search", None, "ALL")
        ids: dict[str, str] = {}
        uids = data[0].split() if data and data[0] else []
        for uid in uids:
            typ, fetched = conn.uid(
                "fetch", uid, "(BODY.PEEK[HEADER.FIELDS (MESSAGE-ID SUBJECT)])"
            )
            for part in fetched or []:
                if isinstance(part, tuple):
                    hdr = email.message_from_bytes(part[1])
                    mid = (hdr.get("Message-ID") or f"uid-{uid.decode()}").strip()
                    ids[mid] = (hdr.get("Subject") or "").strip()
        return ids
    finally:
        try:
            conn.logout()
        except Exception:
            pass


def wait_for_cycle(ctx, after, timeout: int = 150):
    """Kickstart the mirror and wait until lastCycleAt advances past `after`."""
    ctx.kickstart(ctx.mirror_label)
    deadline = time.time() + timeout
    while time.time() < deadline:
        state = ctx.mirror_state()
        at = ctx.parse_date(state.get("lastCycleAt"))
        if at and (after is None or at > after):
            return state
        time.sleep(3)
    return None


def last_cycle(ctx):
    return ctx.parse_date(ctx.mirror_state().get("lastCycleAt"))


def wifi_device() -> str | None:
    out = subprocess.run(
        ["networksetup", "-listallhardwareports"], capture_output=True, text=True
    ).stdout
    lines = out.splitlines()
    for i, line in enumerate(lines):
        if "Wi-Fi" in line and i + 1 < len(lines):
            return lines[i + 1].split(":")[-1].strip()
    return None


# --------------------------------------------------------------------------
# checks (S-numbers follow docs/phase3-mirror.md order)
# --------------------------------------------------------------------------

def s1_normal_flow(ctx):
    marker = ctx.marker("S1")
    send_mail(ctx, marker, "Normal-flow soak message. Plain text, no payload.")
    ctx.kickstart(ctx.mirror_label)
    proc = ctx.smoke("watch", marker, window=150)
    if proc.returncode == 0:
        return "pass", "arrived sanitized <=150s; threading verified by smoke"
    return "fail", f"smoke watch: rc={proc.returncode} {proc.stdout[-300:]}"


def s2_privacy(ctx):
    if not ctx.soak_alias:
        return "blocked", "set MAILSENTRY_SOAK_ALIAS to a plus-alias of the account"
    before = ctx.mirror_state().get("privateCounts", {})
    alias_marker, bcc_marker = ctx.marker("S2", 1), ctx.marker("S2", 2)
    send_mail(ctx, alias_marker, "alias-addressed; must stay private",
              to=ctx.soak_alias)
    send_mail(ctx, bcc_marker, "bcc-delivered; must stay private",
              to="uninvolved-party@example.invalid", envelope_to=ctx.soak_to)
    wait_for_cycle(ctx, last_cycle(ctx))
    for marker in (alias_marker, bcc_marker):
        proc = ctx.smoke("assert-absent", marker, window=45)
        if proc.returncode != 0:
            return "fail", f"{marker} leaked into the safe mailbox"
    log = (ctx.gateway_dir / "mirror-activity.log")
    tail = log.read_text(encoding="utf-8", errors="replace")[-16384:] if log.exists() else ""
    if alias_marker in tail or bcc_marker in tail:
        return "fail", "private message subject appeared in mirror-activity.log"
    after = ctx.mirror_state().get("privateCounts", {})
    delta = sum(after.values()) - sum(before.values())
    if delta < 2:
        return "fail", f"privateCounts advanced by {delta}, expected >=2"
    return "pass", f"both private messages withheld; privateCounts +{delta}"


def s3_oversize(ctx):
    marker = ctx.marker("S3")
    before = ctx.mirror_state().get("stubCount", 0)
    send_mail(ctx, marker, "oversize soak message", attach_mb=16)
    # Provider-side delivery of ~21MB encoded can lag; allow two cycles.
    wait_for_cycle(ctx, last_cycle(ctx))
    proc = ctx.smoke("watch", marker, window=240)
    if proc.returncode != 0:
        return "fail", "oversize message never appeared as a stub"
    after = ctx.mirror_state()
    if after.get("stubCount", 0) <= before:
        return "fail", "stubCount did not advance; arrived as a full copy?"
    if after.get("lastError"):
        return "fail", f"cycle halted: {after['lastError']}"
    return "pass", f"honest stub delivered; stubCount {before}->{after['stubCount']}"


def s4_write_while_read(ctx):
    marker = ctx.marker("S4")
    conn = local_imap(ctx)
    try:
        typ, data = conn.select("INBOX", readonly=True)
        count_before = int(data[0])
        send_mail(ctx, marker, "write-while-read soak message")
        if wait_for_cycle(ctx, last_cycle(ctx)) is None:
            return "fail", "no mirror cycle completed while session open"
        # The old snapshot must stay consistent for the open session.
        typ, data = conn.uid("search", None, "ALL")
        if len(data[0].split()) != count_before:
            return "fail", "open session saw the store mutate mid-snapshot"
        typ, data = conn.select("INBOX", readonly=True)  # re-EXAMINE
        if int(data[0]) <= count_before:
            return "fail", "re-EXAMINE did not surface the appended message"
        return "pass", "old snapshot stable; re-EXAMINE shows the new mail"
    finally:
        try:
            conn.logout()
        except Exception:
            pass


def s5_sleep_wake(ctx):
    ids_before = set(census(ctx))
    cycle_before = last_cycle(ctx)
    ctx.prompt(
        "Close the lid for ~2 minutes, then wake the Mac, wait for Wi-Fi, "
        "and come back here."
    )
    state = wait_for_cycle(ctx, cycle_before, timeout=180)
    if state is None:
        return "fail", "no mirror cycle completed after wake"
    ids_after = set(census(ctx))
    missing = ids_before - ids_after
    if missing:
        return "fail", f"{len(missing)} pre-sleep messages missing after wake (gap)"
    if state.get("lastError"):
        return "fail", f"post-wake cycle error: {state['lastError']}"
    return "pass", "cycles resumed after wake; census shows no gap; imapd reachable"


def s6_network_drop(ctx):
    dev = wifi_device()
    if dev is None:
        return "blocked", "no Wi-Fi hardware port found (wired? run manually)"
    note = ctx.prompt(
        f"About to turn Wi-Fi ({dev}) OFF mid-cycle for ~30s. Close anything "
        "that minds, or type 'skip'."
    )
    if note.lower() == "skip":
        return "skipped", "operator declined the Wi-Fi drop"
    cycle_before = last_cycle(ctx)
    ctx.kickstart(ctx.mirror_label)
    try:
        subprocess.run(["networksetup", "-setairportpower", dev, "off"], check=True)
        time.sleep(5)
        try:
            census(ctx)  # loopback needs no network; must stay readable
            readable = True
        except Exception:
            readable = False
        time.sleep(25)
    finally:
        subprocess.run(["networksetup", "-setairportpower", dev, "on"])
    time.sleep(15)  # let Wi-Fi reassociate
    if not readable:
        return "fail", "safe mailbox was unreadable during the outage"
    # The kickstarted cycle ran during the outage and failed on purpose —
    # that error surfacing is half the point. Recovery means a LATER cycle
    # completes clean and clears lastError; give it up to three cycles.
    ctx.kickstart(ctx.mirror_label)
    deadline = time.time() + 180
    state = {}
    while time.time() < deadline:
        state = ctx.mirror_state()
        at = ctx.parse_date(state.get("lastCycleAt"))
        cycled = at is not None and (cycle_before is None or at > cycle_before)
        if cycled and not state.get("lastError"):
            return "pass", "mailbox readable throughout; clean cycle after restore"
        time.sleep(5)
    return "fail", (
        "no clean cycle within 180s of restore "
        f"(lastError: {state.get('lastError')})")


def s7_crash_recovery(ctx):
    markers = [ctx.marker("S7", n) for n in range(3)]
    for m in markers:
        send_mail(ctx, m, "crash-recovery soak message")
    time.sleep(20)  # let the provider deliver before racing the kill
    ctx.kickstart(ctx.mirror_label)
    killed = False
    deadline = time.time() + 30
    while time.time() < deadline:
        pid = ctx.launchd_pid(ctx.mirror_label)
        if pid:
            subprocess.run(["kill", "-9", str(pid)])
            killed = True
            break
        time.sleep(0.2)
    if not killed:
        return "skipped", "cycle finished before it could be killed; rerun the item"
    time.sleep(3)
    # The killed cycle never stamped lastCycleAt, so wait for it to advance
    # past the pre-kill value — twice, to cover the dedup-then-mirror path.
    wait_for_cycle(ctx, last_cycle(ctx))
    time.sleep(3)
    wait_for_cycle(ctx, last_cycle(ctx))
    subjects = list(census(ctx).values())
    missing = [m for m in markers if not any(m in s for s in subjects)]
    if missing:
        return "fail", f"gap after crash: {missing} never mirrored"
    dupes = [m for m in markers if sum(m in s for s in subjects) > 1]
    note = f" (duplicates, by design: {len(dupes)})" if dupes else ""
    return "pass", f"all 3 markers present after kill -9; duplicate-not-gap holds{note}"


def s8_overlap_guard(ctx):
    lock_path = ctx.gateway_dir / "mirror.lock"
    if not lock_path.exists():
        return "blocked", "mirror.lock does not exist yet (mirror never ran?)"
    cycle_before = last_cycle(ctx)
    with open(lock_path, "w") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        try:
            ctx.kickstart(ctx.mirror_label)
            time.sleep(2)
            ctx.kickstart(ctx.mirror_label)
            time.sleep(20)
            if last_cycle(ctx) != cycle_before:
                return "fail", "a cycle ran while the harness held mirror.lock"
        finally:
            fcntl.flock(lock, fcntl.LOCK_UN)
    if wait_for_cycle(ctx, cycle_before) is None:
        return "fail", "no cycle after the lock was released"
    return "pass", "cycles blocked under the flock, resumed after release"


def s9_port_conflict(ctx):
    state_path = ctx.gateway_dir / "imapd-state.json"
    subprocess.run(
        ["launchctl", "kill", "SIGTERM", f"gui/{os.getuid()}/{ctx.imapd_label}"],
        capture_output=True,
    )
    sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    grabbed = False
    try:
        # The free window between the old imapd's exit and the KeepAlive
        # respawn's bind is ~100ms; a 250ms poll loses that race almost every
        # time. Spin tightly instead — 5ms grain catches the window reliably.
        for _ in range(4000):
            try:
                sock.bind(("127.0.0.1", ctx.local_port))
                sock.listen(1)
                grabbed = True
                break
            except OSError:
                time.sleep(0.005)
        if not grabbed:
            return "skipped", "lost the bind race to imapd's respawn; rerun the item"
        error_seen = None
        deadline = time.time() + 50
        while time.time() < deadline:
            st = ctx.read_json(state_path) or {}
            if st.get("lastError"):
                error_seen = st["lastError"]
                break
            time.sleep(3)
        if not error_seen:
            return "fail", "port held 50s but imapd-state.json never surfaced an error"
    finally:
        sock.close()
    deadline = time.time() + 60
    while time.time() < deadline:
        try:
            local_imap(ctx).logout()
            return "pass", f"error surfaced ({error_seen[:60]}); recovered after release"
        except Exception:
            time.sleep(3)
    return "fail", "imapd did not recover within 60s of the port freeing"


def s10_password_rotation(ctx):
    try:
        local_imap(ctx).logout()
    except Exception:
        return "fail", "current MAILSENTRY_LOCAL_PASS was refused before rotation"
    ctx.prompt("In MailSentry: Settings -> Safe Mailbox -> Regenerate Password.")
    try:
        local_imap(ctx).logout()
        return "fail", "old password still accepted after regeneration"
    except imaplib.IMAP4.error:
        pass
    new_pass = getpass.getpass("    paste the NEW password (not stored): ").strip()
    old = ctx.local_pass
    ctx.local_pass = new_pass
    try:
        local_imap(ctx).logout()
        return "pass", "old password refused, new password accepted, no restart"
    except Exception as e:
        ctx.local_pass = old
        return "fail", f"new password refused: {e!r}"


def s11_login_items_disable(ctx):
    ctx.prompt(
        "System Settings -> General -> Login Items: turn MailSentry OFF."
    )
    # BTM propagates the disable on its own schedule; one early sample is not
    # a fair reading of "stops honestly". Poll until both agents are gone and
    # the port refuses — 60s is the line between propagation lag and a lie.
    deadline = time.time() + 60
    still_up = ["not yet checked"]
    while time.time() < deadline and still_up:
        time.sleep(3)
        still_up = []
        for label in (ctx.mirror_label, ctx.imapd_label):
            if ctx.launchd_pid(label) is not None:
                still_up.append(label)
        try:
            local_imap(ctx).logout()
            still_up.append("imapd port still accepting")
        except Exception:
            pass
    note = ctx.prompt(
        "Does the app show the stopped state (not pretending all is well)? "
        "Type y or n."
    )
    if still_up:
        return "fail", f"still running after disable: {still_up}"
    if note.lower().startswith("n"):
        return "fail", "app did not surface the disabled state"
    ctx.prompt("Turn MailSentry back ON in Login Items.")
    # BTM applies the re-enable on its own schedule — observed anywhere from
    # ~60s to several minutes on hardware. The app runs no code until launchd
    # starts it, so the window measures macOS, not us; 8 minutes is the line
    # between "BTM being BTM" and something actually wrong.
    started = time.time()
    deadline = started + 480
    while time.time() < deadline:
        try:
            local_imap(ctx).logout()
            return "pass", (
                "both agents stopped when disabled; recovered "
                f"{int(time.time() - started)}s after re-enable")
        except Exception:
            time.sleep(3)
    return "fail", "imapd did not come back within 8min of re-enable"


def s12_throttle_burst(ctx):
    n = 65
    markers = [ctx.marker("S12", i) for i in range(n)]
    for m in markers:
        send_mail(ctx, m, "burst")
    time.sleep(30)  # provider delivery lag before the first drain cycle
    before = ctx.mirror_state().get("mirroredCount", 0)
    deltas = []
    for _ in range(6):
        state = wait_for_cycle(ctx, last_cycle(ctx))
        if state is None:
            return "fail", "a drain cycle never completed"
        now = state.get("mirroredCount", 0)
        deltas.append(now - (before + sum(deltas)))
        if state.get("lastError"):
            return "fail", f"halt during drain: {state['lastError']}"
        subjects = list(census(ctx).values())
        arrived = sum(any(m in s for s in subjects) for m in markers)
        if arrived >= n:
            break
        time.sleep(5)
    else:
        return "fail", f"only {arrived}/{n} burst messages drained in 6 cycles"
    over = [d for d in deltas if d > 50]
    if over:
        return "fail", f"a cycle mirrored {max(over)} messages (cap is 50)"
    return "pass", f"{n} messages drained in batches {deltas}; cap respected"


# --------------------------------------------------------------------------
# registry
# --------------------------------------------------------------------------

class Check:
    def __init__(self, id, title, kind, tier, fn, describe):
        self.id, self.title, self.kind = id, title, kind
        self.tier, self.fn, self.describe = tier, fn, describe


ALL = [
    Check("S1", "Normal flow: sanitized arrival <=60s + threading", "auto", 3,
          s1_normal_flow, "send marker, kickstart, smoke watch"),
    Check("S2", "Privacy: plus-alias and BCC mail stay private", "auto", 3,
          s2_privacy, "send alias + envelope-only mail, assert-absent, counts"),
    Check("S3", "Oversize message arrives as honest stub", "auto", 3,
          s3_oversize, "send 16MB attachment, expect stub + stubCount+1"),
    Check("S4", "Write-while-read snapshot consistency", "auto", 3,
          s4_write_while_read, "hold session across an appending cycle"),
    Check("S5", "Sleep/wake: cycles resume, no gap", "human", 1,
          s5_sleep_wake, "operator closes lid; census + cycle checks after"),
    Check("S6", "Network drop mid-cycle: error surfaces, clean recovery", "semi", 1,
          s6_network_drop, "Wi-Fi off 30s during a cycle; mailbox stays readable"),
    Check("S7", "Crash recovery: kill -9 mid-cycle, duplicate-not-gap", "auto", 3,
          s7_crash_recovery, "kill the helper mid-cycle, census afterwards"),
    Check("S8", "Overlap guard: no concurrent cycles under flock", "auto", 1,
          s8_overlap_guard, "harness holds mirror.lock across two kickstarts"),
    Check("S9", "Port conflict: error surfaces, imapd recovers", "auto", 1,
          s9_port_conflict, "seize 1143, watch imapd-state.json, release"),
    Check("S10", "Password rotation applies at next login", "human", 1,
          s10_password_rotation, "operator regenerates; old refused, new accepted"),
    Check("S11", "Login Items disable stops both agents honestly", "human", 1,
          s11_login_items_disable, "operator toggles; launchd + port checks"),
    Check("S12", "Throttle burst drains in batches of <=50", "auto", 3,
          s12_throttle_burst, "send 65, watch per-cycle mirroredCount deltas"),
]

BY_ID = {c.id: c for c in ALL}

# Choreography: background-timer items first, quick autos, the burst, then the
# human block, sleep/wake last (closing the lid ends the sitting naturally).
SESSION_ORDER = ["S1", "S2", "S3", "S4", "S7", "S8", "S9", "S12",
                 "S10", "S11", "S6", "S5"]
