#!/usr/bin/env bash
# CodeBuddy Code SessionStart hook — writes session context to a trackable file.
# CodeBuddy's hook protocol mirrors Claude Code's: stdin carries session_id,
# transcript_path, source (startup/resume/clear/compact), permission_mode, ...
#
# SessionStart fires again for /clear and /resume inside a running TUI, so this
# file always names the conversation the pane is showing now. CodeBuddy's own
# registry (~/.codebuddy/sessions/<pid>.json) is synced only once per process
# and goes stale after such a switch; the save script uses it as a fallback.
#
# Install: add to ~/.codebuddy/settings.json under hooks.SessionStart

set -euo pipefail

HOOK_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=../scripts/lib-detect.sh
source "$HOOK_DIR/../scripts/lib-detect.sh"
# shellcheck source=lib-codebuddy-pid.sh
source "$HOOK_DIR/lib-codebuddy-pid.sh"

STATE_DIR="$(assistant_state_dir)"
# Never fail the assistant's startup over this, but do not stay silent either:
# without the state file the pane restores as a fresh session.
# shellcheck source=../scripts/lib-notify.sh
source "$HOOK_DIR/../scripts/lib-notify.sh"
STATE_DIR_PROBLEM=$(assistant_state_dir_problem "$STATE_DIR")
if [ -n "$STATE_DIR_PROBLEM" ]; then
	echo "tmux-assistant-resurrect: session not tracked: $STATE_DIR_PROBLEM" >&2
	notify_user "session not tracked: $STATE_DIR_PROBLEM"
	exit 0
fi
# Shared with the save hook that reads what this writes; see the function.
ensure_assistant_state_dir "$STATE_DIR"

INPUT=$(cat)
SESSION_ID=$(printf '%s' "$INPUT" | jq -er \
	'objects | .session_id | select(type == "string" and length > 0)' \
	2>/dev/null || true)

if [ -z "$SESSION_ID" ]; then
	exit 0
fi

CODEBUDDY_PID=$(find_codebuddy_pid 2>/dev/null || true)
[[ "$CODEBUDDY_PID" =~ ^[0-9]+$ ]] || CODEBUDDY_PID="$PPID"

if ! ENV_JSON=$(jq -n --arg tmux_pane "${TMUX_PANE:-}" --arg shell "${SHELL:-}" \
	'{tmux_pane: $tmux_pane, shell: $shell}' 2>/dev/null); then
	ENV_JSON='{}'
fi

CAPTURE_ENV=$(tmux show-option -gqv @assistant-resurrect-capture-env 2>/dev/null || true)
set -f
for var in $CAPTURE_ENV; do
	if [[ ! "$var" =~ ^[a-zA-Z_][a-zA-Z0-9_]*$ ]]; then
		continue
	fi
	if NEXT_ENV_JSON=$(printf '%s' "$ENV_JSON" | jq --arg k "$var" --arg v "${!var:-}" \
		'. + {($k): $v}' 2>/dev/null); then
		ENV_JSON="$NEXT_ENV_JSON"
	fi
done
set +f

# Keep the fields the save script reads, plus the trigger, rather than the whole
# payload: CodeBuddy also sends a `session` object that can be large.
STATE_FILE="$STATE_DIR/codebuddy-$CODEBUDDY_PID.json"
STATE_TMP=$(mktemp "$STATE_DIR/.codebuddy-$CODEBUDDY_PID.XXXXXX") || {
	echo "tmux-assistant-resurrect: failed to create temporary state file in $STATE_DIR" >&2
	exit 0
}
trap 'rm -f "$STATE_TMP"' EXIT
if ! (umask 077 && printf '%s' "$INPUT" | jq \
		--arg tool "codebuddy" \
		--argjson ppid "$CODEBUDDY_PID" \
		--arg timestamp "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
		--argjson env "$ENV_JSON" \
		'{session_id, transcript_path, source, permission_mode, cwd, model}
		 | with_entries(select(.value != null))
		 + {tool: $tool, ppid: $ppid, timestamp: $timestamp, env: $env}' \
		>"$STATE_TMP" 2>/dev/null) || ! mv "$STATE_TMP" "$STATE_FILE"; then
	echo "tmux-assistant-resurrect: failed to write state file $STATE_FILE (permission denied?)" >&2
fi
