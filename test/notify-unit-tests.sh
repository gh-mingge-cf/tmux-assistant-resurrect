#!/usr/bin/env bash
# Hermetic tests for user-visible warnings (scripts/lib-notify.sh) and the
# unwritable-state-directory checks in the entry point, save/restore and
# session hooks. A mock tmux records what would have been shown.
# Run locally with:  bash test/notify-unit-tests.sh   (or: just test-notify)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
SANDBOX="$(mktemp -d)"
cleanup() {
	chmod -R u+w "$SANDBOX" 2>/dev/null || true
	rm -rf "$SANDBOX"
}
trap cleanup EXIT INT TERM

# shellcheck source=lib-assert.sh
source "$REPO_DIR/test/lib-assert.sh"

if [ "$(id -u)" = 0 ]; then
	echo "notify unit tests: skipped (root ignores directory permissions)"
	exit 0
fi

MOCK_BIN="$SANDBOX/bin"
TMUX_LOG="$SANDBOX/tmux.log"
OPTS="$SANDBOX/opts"
mkdir -p "$MOCK_BIN" "$OPTS"
cat >"$MOCK_BIN/tmux" <<'MOCK_TMUX'
#!/usr/bin/env bash
# Records display-message/set-hook, keeps global options as files.
opts="$MOCK_TMUX_OPTS"
case "${1:-}" in
display-message)
	[ "${2:-}" = "-p" ] && exit 0
	shift
	[ "${1:-}" = "-d" ] && shift 2
	printf 'display|%s\n' "$1" >>"$MOCK_TMUX_LOG"
	;;
set-hook) printf 'set-hook|%s|%s\n' "${3:-}" "${4:-}" >>"$MOCK_TMUX_LOG" ;;
list-clients) [ -n "${MOCK_CLIENTS:-}" ] && printf '%s\n' "$MOCK_CLIENTS" ;;
show-option | show-options)
	name="${*: -1}"
	[ -f "$opts/$name" ] && cat "$opts/$name"
	;;
set-option)
	shift
	unset_it=0
	while [ "${1:-}" != "${1#-}" ]; do
		case "$1" in *u*) unset_it=1 ;; esac
		shift
	done
	if [ "$unset_it" -eq 1 ]; then rm -f "$opts/$1"; else printf '%s' "${2:-}" >"$opts/$1"; fi
	;;
esac
exit 0
MOCK_TMUX
chmod +x "$MOCK_BIN/tmux"
export PATH="$MOCK_BIN:$PATH" MOCK_TMUX_LOG="$TMUX_LOG" MOCK_TMUX_OPTS="$OPTS"
export TMUX="/mock/socket,1,0"
export MOCK_CLIENTS="/dev/ttys001"

reset_mock() {
	: >"$TMUX_LOG"
	rm -f "$OPTS"/*
}
shown() { grep -c '^display|' "$TMUX_LOG" 2>/dev/null || true; }

# A state dir whose parent the user cannot write: what a root-owned
# ~/.local/state looks like.
LOCKED="$SANDBOX/locked"
mkdir -p "$LOCKED"
chmod 555 "$LOCKED"
BAD_STATE="$LOCKED/tmux-assistant-resurrect"
GOOD_STATE="$SANDBOX/state"

echo "== assistant_state_dir_problem =="
# shellcheck source=../scripts/lib-detect.sh
source "$REPO_DIR/scripts/lib-detect.sh"
# shellcheck source=../scripts/lib-notify.sh
source "$REPO_DIR/scripts/lib-notify.sh"
assert_eq "creatable dir: no problem" "" "$(assistant_state_dir_problem "$GOOD_STATE")"
mkdir -p "$GOOD_STATE"
assert_eq "existing writable dir: no problem" "" "$(assistant_state_dir_problem "$GOOD_STATE")"
problem=$(assistant_state_dir_problem "$BAD_STATE")
assert_contains "unwritable parent is named" "$problem" "$LOCKED is not writable by"
assert_contains "the fix is given" "$problem" "set TMUX_ASSISTANT_RESURRECT_DIR"
problem=$(HOME="$SANDBOX" assistant_state_dir_problem "$BAD_STATE")
assert_contains "under HOME the fix is a chown" "$problem" "sudo chown -R"
mkdir -p "$SANDBOX/ro-state"
chmod 555 "$SANDBOX/ro-state"
assert_contains "existing unwritable dir" "$(assistant_state_dir_problem "$SANDBOX/ro-state")" "is not writable by"
: >"$SANDBOX/a-file"
assert_contains "a file in the way" "$(assistant_state_dir_problem "$SANDBOX/a-file")" "is not a directory"

echo "== notify_user =="
reset_mock
notify_user 'broken #{pane_id}'
assert_eq "shown once" "1" "$(shown)"
assert_contains "'#' is escaped for the format parser" "$(cat "$TMUX_LOG")" 'broken ##{pane_id}'
notify_user 'broken #{pane_id}'
assert_eq "an identical repeat is suppressed" "1" "$(shown)"
notify_user 'another problem'
assert_eq "a different message is shown" "2" "$(shown)"
notify_clear
notify_user 'another problem'
assert_eq "notify_clear lifts the suppression" "3" "$(shown)"
reset_mock
printf 'off' >"$OPTS/@assistant-resurrect-notify"
notify_user 'muted'
assert_eq "@assistant-resurrect-notify off silences it" "0" "$(shown)"
reset_mock
(unset TMUX; notify_user 'outside tmux')
assert_eq "nothing outside tmux" "" "$(cat "$TMUX_LOG")"
reset_mock
MOCK_CLIENTS="" notify_user "nobody's attached"
assert_eq "no client: not displayed now" "0" "$(shown)"
assert_contains "no client: queued for the first attach" "$(cat "$TMUX_LOG")" "set-hook|client-attached[42]|display-message -d 15000 'tmux-assistant-resurrect: nobody s attached' ; set-hook -gu client-attached[42]"

echo "== save hook =="
reset_mock
rc=0
err=$(TMUX_ASSISTANT_RESURRECT_DIR="$BAD_STATE" TMUX_RESURRECT_DIR="$SANDBOX/resurrect" \
	"${TEST_BASH:-bash}" "$REPO_DIR/scripts/save-assistant-sessions.sh" 2>&1) || rc=$?
assert_eq "save fails" "1" "$rc"
assert_contains "stderr explains why" "$err" "assistant sessions not saved: cannot create $BAD_STATE"
assert_contains "status line explains why" "$(cat "$TMUX_LOG")" "display|tmux-assistant-resurrect: assistant sessions not saved: cannot create $BAD_STATE"
assert_eq "no sidecar written" "no" "$([ -e "$SANDBOX/resurrect/assistant-sessions.json" ] && echo yes || echo no)"
TMUX_ASSISTANT_RESURRECT_DIR="$BAD_STATE" TMUX_RESURRECT_DIR="$SANDBOX/resurrect" \
	"${TEST_BASH:-bash}" "$REPO_DIR/scripts/save-assistant-sessions.sh" >/dev/null 2>&1
assert_eq "continuum's next save does not repeat it" "1" "$(shown)"

reset_mock
mkdir -p "$SANDBOX/ro-state2"
chmod 555 "$SANDBOX/ro-state2"
rc=0
TMUX_ASSISTANT_RESURRECT_DIR="$SANDBOX/ro-state2" TMUX_RESURRECT_DIR="$SANDBOX/resurrect-ro" \
	"${TEST_BASH:-bash}" "$REPO_DIR/scripts/save-assistant-sessions.sh" >/dev/null 2>&1 || rc=$?
assert_eq "an existing read-only state dir still saves" "0" "$rc"
assert_contains "but warns that new sessions are not tracked" "$(cat "$TMUX_LOG")" "new sessions cannot be tracked"
assert_eq "the sidecar is written" "yes" "$([ -f "$SANDBOX/resurrect-ro/assistant-sessions.json" ] && echo yes || echo no)"

echo "== restore hook =="
reset_mock
mkdir -p "$SANDBOX/resurrect2" "$SANDBOX/resurrect3"
TMUX_ASSISTANT_RESURRECT_DIR="$BAD_STATE" TMUX_RESURRECT_DIR="$SANDBOX/resurrect2" \
	"${TEST_BASH:-bash}" "$REPO_DIR/scripts/restore-assistant-sessions.sh" >/dev/null 2>&1
assert_contains "restore with nothing saved names the cause" "$(cat "$TMUX_LOG")" "no assistant sessions to restore; saving fails"
assert_contains "and logs it" "$(cat "$SANDBOX/resurrect2/assistant-restore.log")" "assistant sessions were not saved"
reset_mock
TMUX_ASSISTANT_RESURRECT_DIR="$GOOD_STATE" TMUX_RESURRECT_DIR="$SANDBOX/resurrect3" \
	"${TEST_BASH:-bash}" "$REPO_DIR/scripts/restore-assistant-sessions.sh" >/dev/null 2>&1
assert_eq "nothing saved with a healthy state dir is not a warning" "0" "$(shown)"

echo "== session hooks =="
# Cursor's hook returns before this check unless a Cursor Agent CLI is among
# its ancestors (lib-cursor-pid.sh), which cannot be faked here.
for tool in claude codebuddy; do
	reset_mock
	rc=0
	printf '{"session_id":"s1","conversation_id":"s1"}' |
		TMUX_ASSISTANT_RESURRECT_DIR="$BAD_STATE" "${TEST_BASH:-bash}" "$REPO_DIR/hooks/$tool-session-track.sh" >/dev/null 2>&1 || rc=$?
	assert_eq "$tool: the assistant's startup is not failed" "0" "$rc"
	assert_contains "$tool: the user is told" "$(cat "$TMUX_LOG")" "session not tracked: cannot create $BAD_STATE"
done

echo "== entry point =="
reset_mock
INSTALL_HOME="$SANDBOX/home"
mkdir -p "$INSTALL_HOME/.claude"
printf '{"theme":"dark"}\n' >"$INSTALL_HOME/.claude/settings.json"
printf 'off' >"$OPTS/@assistant-resurrect-opencode"
HOME="$INSTALL_HOME" TMUX_ASSISTANT_RESURRECT_DIR="$BAD_STATE" \
	"${TEST_BASH:-bash}" "$REPO_DIR/tmux-assistant-resurrect.tmux" >/dev/null 2>&1
log=$(cat "$TMUX_LOG")
assert_contains "install names the cause" "$log" "sessions cannot be saved or hooks installed: cannot create $BAD_STATE"
assert_eq "Claude settings left unchanged" '{"theme":"dark"}' "$(cat "$INSTALL_HOME/.claude/settings.json")"
reset_mock
printf 'off' >"$OPTS/@assistant-resurrect-opencode"
HOME="$INSTALL_HOME" TMUX_ASSISTANT_RESURRECT_DIR="$GOOD_STATE" \
	"${TEST_BASH:-bash}" "$REPO_DIR/tmux-assistant-resurrect.tmux" >/dev/null 2>&1
assert_eq "healthy install shows nothing" "0" "$(shown)"
assert_contains "and installs the hook" "$(cat "$INSTALL_HOME/.claude/settings.json")" "claude-session-track.sh"

echo ""
echo "notify unit tests: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
