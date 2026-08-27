#!/usr/bin/env python3
"""MailSentry soak conductor.

Drives the 12-item Safe Mailbox soak checklist in docs/phase3-mirror.md as one
continuous session, automating what credentials allow and prompting the
operator for the human moments. Stdlib only.

Usage:
  soak.py run [--dry-run]     full interleaved session (autos + human prompts)
  soak.py auto [--dry-run]    automated items only, no prompts
  soak.py item S7 [--dry-run] one item
  soak.py report              summarize the latest run's results.jsonl

Capability tiers, detected at preflight (each item declares its minimum):
  T0  app-group container readable
  T1  imapd reachable with MAILSENTRY_LOCAL_USER / MAILSENTRY_LOCAL_PASS
  T2  mirror configured and cycling (mirror-state.json shows a past cycle)
  T3  SMTP send creds: MAILSENTRY_SOAK_SMTP_HOST/USER/PASS (port opt, 465),
      MAILSENTRY_SOAK_TO (default = SMTP user), MAILSENTRY_SOAK_ALIAS

Below-tier items report `blocked`, never fail. Results land in
~/MailSentrySoak/<date>/ as results.jsonl + per-item before/after snapshots.
Raw evidence never goes into the repo.
"""

from __future__ import annotations

import datetime
import json
import os
import shutil
import subprocess
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import checks  # noqa: E402

APP_GROUP = (
    Path.home()
    / "Library/Group Containers/6LUH3937N2.com.akashsathish.mailsentry"
)
GATEWAY_DIR = APP_GROUP / "Gateway"
OBSERVED_FILES = [
    GATEWAY_DIR / "mirror-state.json",
    GATEWAY_DIR / "imapd-state.json",
    GATEWAY_DIR / "SafeMailbox" / "index.json",
]
MIRROR_LABEL = "com.akashsathish.mailsentry.mirror"
IMAPD_LABEL = "com.akashsathish.mailsentry.imapd"
SMOKE = Path(__file__).resolve().parent.parent / "smoke-safe-mailbox.py"


class Ctx:
    """Shared session context handed to every check."""

    def __init__(self, results_dir: Path, dry_run: bool):
        self.results_dir = results_dir
        self.dry_run = dry_run
        self.app_group = APP_GROUP
        self.gateway_dir = GATEWAY_DIR
        self.mirror_label = MIRROR_LABEL
        self.imapd_label = IMAPD_LABEL
        self.smoke_path = SMOKE
        self.run_id = results_dir.name
        self.local_user = os.environ.get("MAILSENTRY_LOCAL_USER", "")
        self.local_pass = os.environ.get("MAILSENTRY_LOCAL_PASS", "")
        self.local_port = int(os.environ.get("MAILSENTRY_LOCAL_PORT", "1143"))
        self.smtp_host = os.environ.get("MAILSENTRY_SOAK_SMTP_HOST", "")
        self.smtp_port = int(os.environ.get("MAILSENTRY_SOAK_SMTP_PORT", "465"))
        self.smtp_user = os.environ.get("MAILSENTRY_SOAK_SMTP_USER", "")
        self.smtp_pass = os.environ.get("MAILSENTRY_SOAK_SMTP_PASS", "")
        self.soak_to = os.environ.get("MAILSENTRY_SOAK_TO", self.smtp_user)
        self.soak_alias = os.environ.get("MAILSENTRY_SOAK_ALIAS", "")
        self.tier = 0

    # -- capability detection -------------------------------------------------

    def preflight(self) -> int:
        tier = -1
        if all(p.exists() for p in OBSERVED_FILES[:2]):
            tier = 0
        if tier == 0 and self.local_user and self.local_pass:
            if self.smoke("list", timeout=30).returncode == 0:
                tier = 1
        if tier >= 1:
            state = self.read_json(OBSERVED_FILES[0])
            if state and state.get("lastCycleAt") is not None:
                tier = 2
        if tier >= 2 and self.smtp_host and self.smtp_user and self.smtp_pass:
            tier = 3
        self.tier = tier
        return tier

    # -- helpers used by checks ----------------------------------------------

    def smoke(self, mode: str, marker: str | None = None, window: int = 120,
              timeout: int | None = None) -> subprocess.CompletedProcess:
        cmd = [sys.executable, str(self.smoke_path), mode]
        if marker is not None:
            cmd.append(marker)
        if mode != "list":
            cmd += ["--window", str(window)]
        env = dict(os.environ)
        env.setdefault("MAILSENTRY_LOCAL_USER", self.local_user)
        env.setdefault("MAILSENTRY_LOCAL_PASS", self.local_pass)
        return subprocess.run(
            cmd, capture_output=True, text=True, env=env,
            timeout=timeout or window + 60,
        )

    def kickstart(self, label: str) -> None:
        subprocess.run(
            ["launchctl", "kickstart", "-k", f"gui/{os.getuid()}/{label}"],
            capture_output=True,
        )

    def launchd_pid(self, label: str) -> int | None:
        out = subprocess.run(
            ["launchctl", "print", f"gui/{os.getuid()}/{label}"],
            capture_output=True, text=True,
        ).stdout
        for line in out.splitlines():
            if line.strip().startswith("pid ="):
                try:
                    return int(line.split("=")[1].strip())
                except ValueError:
                    return None
        return None

    @staticmethod
    def read_json(path: Path):
        try:
            return json.loads(path.read_text(encoding="utf-8"))
        except Exception:
            return None

    @staticmethod
    def parse_date(value):
        """Codable Date tolerance: reference-date seconds, epoch, or ISO8601."""
        if value is None:
            return None
        if isinstance(value, (int, float)):
            # Apple reference date is 2001-01-01; epoch values are ~9.8e8 larger.
            base = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
            if value > 1_000_000_000_000:  # milliseconds since epoch
                return datetime.datetime.fromtimestamp(
                    value / 1000, datetime.timezone.utc
                )
            if value > 1_400_000_000:  # seconds since epoch
                return datetime.datetime.fromtimestamp(
                    value, datetime.timezone.utc
                )
            return base + datetime.timedelta(seconds=value)
        return datetime.datetime.fromisoformat(str(value).replace("Z", "+00:00"))

    def mirror_state(self):
        return self.read_json(OBSERVED_FILES[0]) or {}

    def prompt(self, text: str) -> str:
        print(f"\n>>> OPERATOR: {text}")
        return input("    (press Enter when done, or type a note) ").strip()

    def marker(self, item_id: str, n: int | None = None) -> str:
        suffix = f"-{n}" if n is not None else ""
        return f"SOAK-{self.run_id}-{item_id}{suffix}"

    # -- evidence -------------------------------------------------------------

    def snapshot(self, item_id: str, phase: str) -> None:
        dest = self.results_dir / item_id / phase
        dest.mkdir(parents=True, exist_ok=True)
        for f in OBSERVED_FILES:
            if f.exists():
                shutil.copy2(f, dest / f.name)
        log = GATEWAY_DIR / "mirror-activity.log"
        if log.exists():
            tail = log.read_bytes()[-16384:]
            (dest / "mirror-activity.tail").write_bytes(tail)

    def record(self, result: dict) -> None:
        with open(self.results_dir / "results.jsonl", "a", encoding="utf-8") as f:
            f.write(json.dumps(result) + "\n")


def run_item(ctx: Ctx, check) -> dict:
    started = datetime.datetime.now(datetime.timezone.utc).isoformat()
    print(f"\n=== {check.id}: {check.title} [{check.kind}, needs T{check.tier}] ===")
    if ctx.dry_run:
        print(f"    dry-run: {check.describe}")
        status, notes = "skipped", "dry-run"
    elif ctx.tier < check.tier:
        status, notes = "blocked", f"needs T{check.tier}, session is T{ctx.tier}"
        print(f"    blocked: {notes}")
    else:
        ctx.snapshot(check.id, "before")
        try:
            status, notes = check.fn(ctx)
        except KeyboardInterrupt:
            raise
        except Exception as e:  # noqa: BLE001 - a crashed check is a failed check
            status, notes = "fail", f"check crashed: {e!r}"
        ctx.snapshot(check.id, "after")
        print(f"    -> {status.upper()}: {notes}")
    result = {
        "item": check.id, "title": check.title, "kind": check.kind,
        "status": status, "notes": notes, "started": started,
        "ended": datetime.datetime.now(datetime.timezone.utc).isoformat(),
        "operator": os.environ.get("USER", "unknown"),
    }
    if not ctx.dry_run:
        ctx.record(result)
    return result


def summarize(results: list[dict]) -> None:
    print("\n" + "=" * 62)
    for r in results:
        print(f"  {r['item']:>4}  {r['status']:<8} {r['title']}")
    counts: dict[str, int] = {}
    for r in results:
        counts[r["status"]] = counts.get(r["status"], 0) + 1
    print("  " + ", ".join(f"{k}: {v}" for k, v in sorted(counts.items())))
    if counts.get("pass", 0) == len(results) and results:
        print("  ALL PASS — tick the checklist in docs/phase3-mirror.md with today's date.")


def main() -> int:
    args = [a for a in sys.argv[1:] if a != "--dry-run"]
    dry_run = "--dry-run" in sys.argv
    mode = args[0] if args else "run"

    base = Path.home() / "MailSentrySoak"
    if mode == "report":
        runs = sorted(base.glob("*/results.jsonl"))
        if not runs:
            print("no runs recorded")
            return 2
        results = [json.loads(l) for l in runs[-1].read_text().splitlines()]
        print(f"latest run: {runs[-1].parent.name}")
        summarize(results)
        return 0

    stamp = datetime.datetime.now().strftime("%Y-%m-%d-%H%M")
    results_dir = base / stamp
    if not dry_run:
        results_dir.mkdir(parents=True, exist_ok=True)
    ctx = Ctx(results_dir, dry_run)
    tier = ctx.preflight() if not dry_run else -1
    if dry_run:
        print("dry-run: no side effects; tier detection skipped")
    elif tier < 0:
        print(f"preflight: app-group state not found under {GATEWAY_DIR}")
        print("Is MailSentry installed with the Safe Mailbox enabled?")
        return 2
    else:
        print(f"preflight: capability tier T{tier}")

    if mode == "item":
        if len(args) < 2 or args[1] not in checks.BY_ID:
            print(f"usage: soak.py item <{'/'.join(checks.BY_ID)}>")
            return 2
        selected = [checks.BY_ID[args[1]]]
    elif mode in ("run", "auto"):
        selected = [checks.BY_ID[i] for i in checks.SESSION_ORDER]
        if mode == "auto":
            selected = [c for c in selected if c.kind == "auto"]
    else:
        print(__doc__)
        return 2

    results = [run_item(ctx, c) for c in selected]
    summarize(results)
    if not dry_run:
        print(f"\nevidence: {results_dir}")
    return 0 if all(r["status"] in ("pass", "skipped") for r in results) else 1


if __name__ == "__main__":
    sys.exit(main())
