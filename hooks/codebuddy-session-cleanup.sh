#!/usr/bin/env bash
# CodeBuddy Code SessionEnd hook — removes the session tracking state file.
# On /clear CodeBuddy fires SessionEnd for the old conversation and then
# SessionStart for the new one, so the track hook rewrites the file right after.
#
# Install: add to ~/.codebuddy/settings.json under hooks.SessionEnd

set -euo pipefail

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib-detect.sh
source "$HOOK_DIR/../scripts/lib-detect.sh"
# shellcheck source=lib-codebuddy-pid.sh
source "$HOOK_DIR/lib-codebuddy-pid.sh"

# Drain stdin so CodeBuddy never blocks writing the payload.
cat >/dev/null 2>&1 || true

STATE_DIR="$(assistant_state_dir)"
CODEBUDDY_PID=$(find_codebuddy_pid 2>/dev/null || true)
[[ "$CODEBUDDY_PID" =~ ^[0-9]+$ ]] || CODEBUDDY_PID="$PPID"
rm -f "$STATE_DIR/codebuddy-$CODEBUDDY_PID.json" 2>/dev/null || true
