#!/bin/zsh
# Post-upgrade check: run after moving this Mac to macOS 27 and installing
# Xcode 27, to prove v2 still builds and passes on both toolchains.
#
#   scripts/post-upgrade-check.sh                 # Xcode at xcode-select
#   XCODE_OLD=/Applications/Xcode-26.6.app \
#   XCODE_NEW=/Applications/Xcode-27.app scripts/post-upgrade-check.sh
#
# What it checks, in order (stops at the first failure):
#   1. OS and Xcode versions (recorded, not judged)
#   2. All four packages' tests on each toolchain
#   3. The live on-device model: availability, context size, a real verdict,
#      and a long message that must be chunked (contextSize grows on 27, so the
#      chunk budget is read at run time, never hard-coded)
#   4. The whole Xcode project (Release) on each toolchain, with any warning in
#      our own sources listed — a deprecation on 27 shows up here first
#
# No commits, no installs, no network beyond what xcodebuild itself does.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT=$PWD
SCRATCH=$(mktemp -d)
trap 'rm -rf "$SCRATCH"' EXIT

toolchains=()
[[ -n "${XCODE_OLD:-}" ]] && toolchains+=("$XCODE_OLD/Contents/Developer")
[[ -n "${XCODE_NEW:-}" ]] && toolchains+=("$XCODE_NEW/Contents/Developer")
(( ${#toolchains} == 0 )) && toolchains=("$(xcode-select -p)")

echo "== System"
sw_vers | sed 's/^/   /'

for dev in "${toolchains[@]}"; do
  export DEVELOPER_DIR="$dev"
  echo "\n== Toolchain: $dev"
  xcodebuild -version | sed 's/^/   /'
  xcrun swift --version 2>&1 | head -1 | sed 's/^/   /'

  for pkg in GatepostCore GatewayCore GatepostSemantic MailSentryEvals; do
    echo "-- swift test $pkg"
    (cd "$ROOT/$pkg" && swift test --scratch-path "$SCRATCH/$pkg-$(basename $dev)" 2>&1 | tail -1)
    (cd "$ROOT/$pkg" && swift test --scratch-path "$SCRATCH/$pkg-$(basename $dev)" >/dev/null 2>&1) \
      || { echo "FAIL: $pkg tests on $dev"; exit 1; }
  done

  echo "-- live on-device model"
  (cd "$ROOT/GatepostSemantic" && MAILSENTRY_LIVE_MODEL=1 swift test \
      --scratch-path "$SCRATCH/live-$(basename $dev)" --filter LiveModel 2>&1 \
      | grep -E "contextSize|availability|passed|failed|error" | sed 's/^/   /') \
    || { echo "FAIL: live model test on $dev"; exit 1; }

  echo "-- xcodebuild Release"
  log="$SCRATCH/build-$(basename $dev).log"
  if ! xcodebuild -project MailSentry.xcodeproj -scheme MailSentry -configuration Release \
      -derivedDataPath "$SCRATCH/dd-$(basename $dev)" build CODE_SIGNING_ALLOWED=NO >"$log" 2>&1; then
    grep -E "error:" "$log" | head -20
    echo "FAIL: Xcode build on $dev"; exit 1
  fi
  echo "   BUILD SUCCEEDED"
  warnings=$(grep -E "^$ROOT/.*warning:" "$log" | sort -u || true)
  if [[ -n "$warnings" ]]; then
    echo "   warnings in our sources:"; echo "$warnings" | sed 's/^/     /'
  else
    echo "   no warnings in our sources"
  fi
done

echo "\nALL CHECKS PASSED"
