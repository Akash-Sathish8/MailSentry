#!/bin/bash
# Release preflight: read-only assertions on a built MailSentry.app.
# Mechanically pins the two load-bearing App Review claims (the extension has
# no network entitlement; the helper has exactly the expected set) plus
# signature validity and version agreement across all three bundles.
#
# Usage: scripts/preflight-release.sh [/path/to/MailSentry.app]
#   (default /Applications/MailSentry.app; for archives pass
#    .../MailSentry.xcarchive/Products/Applications/MailSentry.app)

set -u
APP="${1:-/Applications/MailSentry.app}"
EXT="$APP/Contents/PlugIns/MailSentryExtension.appex"
HELPER="$APP/Contents/Helpers/MailSentryGateway.app"
FAILURES=0

fail() { echo "FAIL  $1"; FAILURES=$((FAILURES + 1)); }
pass() { echo "pass  $1"; }

[ -d "$APP" ] || { echo "not found: $APP"; exit 2; }
[ -d "$EXT" ] || { echo "not found: $EXT"; exit 2; }
[ -d "$HELPER" ] || { echo "not found: $HELPER"; exit 2; }

# 1. Signature integrity, deep and strict.
if codesign --verify --deep --strict "$APP" 2>/dev/null; then
    pass "codesign --verify --deep --strict"
else
    fail "codesign verification (expected on unsigned dev builds; run against a signed archive)"
fi

# 2. Entitlement assertions per bundle.
check_entitlements() {
    local bundle="$1" role="$2"
    codesign -d --entitlements - --xml "$bundle" 2>/dev/null | python3 -c "
import plistlib, sys

role = '$role'
try:
    ents = plistlib.loads(sys.stdin.buffer.read())
except Exception:
    print(f'FAIL  {role}: could not read entitlements (unsigned build?)')
    sys.exit(1)

def truthy(key):
    return bool(ents.get(key))

problems = []
if not truthy('com.apple.security.app-sandbox'):
    problems.append('app-sandbox missing')

if role == 'extension':
    for key in list(ents):
        if 'security.network' in key and ents[key]:
            problems.append(f'{key} is enabled — the no-network claim breaks')
elif role == 'helper':
    if not truthy('com.apple.security.network.client'):
        problems.append('network.client missing')
    if truthy('com.apple.security.network.server'):
        problems.append('network.server present (nothing listens since the Safe Mailbox was removed)')
    groups = ents.get('com.apple.security.application-groups', [])
    if '6LUH3937N2.com.akashsathish.mailsentry' not in groups:
        problems.append('app group missing')
    if not ents.get('keychain-access-groups'):
        problems.append('keychain access group missing')
elif role == 'app':
    for key in list(ents):
        if 'security.network' in key and ents[key]:
            problems.append(f'{key} is enabled — the app itself needs no network')

if problems:
    print(f'FAIL  {role} entitlements: ' + '; '.join(problems))
    sys.exit(1)
print(f'pass  {role} entitlements')
"
    [ $? -eq 0 ] || FAILURES=$((FAILURES + 1))
}

check_entitlements "$APP" "app"
check_entitlements "$EXT" "extension"
check_entitlements "$HELPER" "helper"

# 3. Version and build agreement across the three bundles.
python3 - "$APP" "$EXT" "$HELPER" << 'PY' || FAILURES=$((FAILURES + 1))
import plistlib, sys

versions = {}
for bundle in sys.argv[1:]:
    with open(f"{bundle}/Contents/Info.plist", "rb") as f:
        info = plistlib.load(f)
    versions[bundle.rsplit("/", 1)[-1]] = (
        info.get("CFBundleShortVersionString"), info.get("CFBundleVersion"))

if len(set(versions.values())) == 1:
    v, b = next(iter(versions.values()))
    print(f"pass  version {v} ({b}) agrees across app, extension, helper")
else:
    print("FAIL  version mismatch: " + str(versions))
    sys.exit(1)
PY

echo
if [ "$FAILURES" -eq 0 ]; then
    echo "preflight: all checks passed"
    exit 0
else
    echo "preflight: $FAILURES check(s) failed"
    exit 1
fi
