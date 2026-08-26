#!/usr/bin/env python3
"""Claims lint: enforce the precision rules across user-facing copy.

Checks (stdlib only, run from anywhere inside the repo):
  1. Banned phrases in affirmative use across docs/*.md, README.md, and string
     literals in app-target Swift files. Lines that negate or quote-as-banned
     ("not a firewall", "never ...", the banned-lists themselves) are allowed;
     the lint targets the marketing voice, not the rules that forbid it.
  2. "entirely on-device" in the same line as the Safe Mailbox (the metadata
     doc forbids that combination at sentence scope).
  3. App Store field limits parsed from docs/appstore-metadata.md:
     subtitle <= 30 chars, keywords <= 100 chars.
  4. --urls: support + privacy URLs from the metadata doc must return HTTP 200.

Exit codes: 0 clean, 1 violations, 2 setup problem.
"""

from __future__ import annotations

import re
import sys
import urllib.request
from pathlib import Path

BANNED = [
    "firewall",
    "every incoming email",
    "blocks AI agents",
    "military-grade",
    "bulletproof",
]

# A line mentioning a banned phrase is fine when it negates it or defines the ban.
ALLOW_LINE = re.compile(r"\b(not|never|banned|forbids?|forbidden)\b", re.IGNORECASE)

DOC_GLOBS = ["docs/*.md", "README.md", "CLAUDE.md"]
SWIFT_GLOBS = ["MailSentry/*.swift", "MailSentryExtension/*.swift"]


def repo_root() -> Path:
    p = Path(__file__).resolve().parent.parent
    if not (p / "MailSentry.xcodeproj").exists():
        print(f"setup: {p} does not look like the MailSentry repo", file=sys.stderr)
        sys.exit(2)
    return p


def swift_string_literals(line: str) -> str:
    """Concatenated double-quoted literal contents of a Swift source line."""
    return " ".join(re.findall(r'"((?:[^"\\]|\\.)*)"', line))


def scan_banned(root: Path) -> list[str]:
    violations = []
    for glob in DOC_GLOBS:
        for path in sorted(root.glob(glob)):
            lines = path.read_text(encoding="utf-8").splitlines()
            for n, line in enumerate(lines, 1):
                lowered = line.lower()
                # Banned-lists wrap across lines in the docs; a continuation
                # line inherits its predecessor's allowance.
                allowed = ALLOW_LINE.search(line) or (
                    n >= 2 and ALLOW_LINE.search(lines[n - 2])
                )
                for phrase in BANNED:
                    if phrase.lower() in lowered and not allowed:
                        violations.append(
                            f"{path.relative_to(root)}:{n}: banned phrase "
                            f"'{phrase}' in affirmative use: {line.strip()[:120]}"
                        )
                if (
                    "entirely on-device" in lowered
                    and "safe mailbox" in lowered
                    and not allowed
                ):
                    violations.append(
                        f"{path.relative_to(root)}:{n}: 'entirely on-device' in a "
                        f"line covering the Safe Mailbox: {line.strip()[:120]}"
                    )
    for glob in SWIFT_GLOBS:
        for path in sorted(root.glob(glob)):
            for n, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
                literals = swift_string_literals(line)
                for phrase in BANNED:
                    # UI copy may negate a banned phrase ("not a firewall" is
                    # required honesty copy) but never use one affirmatively.
                    if phrase.lower() in literals.lower() and not ALLOW_LINE.search(
                        literals
                    ):
                        violations.append(
                            f"{path.relative_to(root)}:{n}: banned phrase "
                            f"'{phrase}' in UI string: {line.strip()[:120]}"
                        )
    return violations


def backticked_after(text: str, heading_pattern: str) -> str | None:
    """First `backticked` value on or after the line matching heading_pattern."""
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if re.search(heading_pattern, line):
            for candidate in lines[i : i + 4]:
                m = re.search(r"`([^`]+)`", candidate)
                if m:
                    return m.group(1)
    return None


def check_field_limits(root: Path) -> list[str]:
    meta = root / "docs" / "appstore-metadata.md"
    if not meta.exists():
        return [f"{meta}: missing"]
    text = meta.read_text(encoding="utf-8")
    violations = []
    subtitle = backticked_after(text, r"\*\*Subtitle\*\*")
    if subtitle is None:
        violations.append("appstore-metadata.md: subtitle not found")
    elif len(subtitle) > 30:
        violations.append(f"subtitle is {len(subtitle)} chars (max 30): {subtitle!r}")
    keywords = backticked_after(text, r"^## Keywords")
    if keywords is None:
        violations.append("appstore-metadata.md: keywords not found")
    elif len(keywords) > 100:
        violations.append(f"keywords are {len(keywords)} chars (max 100)")
    return violations


def check_urls(root: Path) -> list[str]:
    meta = (root / "docs" / "appstore-metadata.md").read_text(encoding="utf-8")
    urls = re.findall(r"\*\*(?:Support|Privacy Policy) URL:\*\*\s+(\S+)", meta)
    if len(urls) < 2:
        return [f"expected 2 listing URLs in appstore-metadata.md, found {len(urls)}"]
    problems = []
    for url in urls:
        try:
            with urllib.request.urlopen(url, timeout=15) as resp:
                if resp.status != 200:
                    problems.append(f"{url} returned HTTP {resp.status}")
        except Exception as e:  # noqa: BLE001 - report anything as a failure
            problems.append(f"{url} failed: {e}")
    return problems


def main() -> int:
    root = repo_root()
    violations = scan_banned(root) + check_field_limits(root)
    if "--urls" in sys.argv:
        violations += check_urls(root)
    if violations:
        print(f"claims lint: {len(violations)} violation(s)")
        for v in violations:
            print(f"  {v}")
        return 1
    print("claims lint: clean")
    return 0


if __name__ == "__main__":
    sys.exit(main())
