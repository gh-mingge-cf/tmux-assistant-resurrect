#!/usr/bin/env bash
# Hermetic unit tests for CodeBuddy Code detection, session extraction, the
# SessionStart/SessionEnd hooks, argv replay, restore and hook installation.
#
# Needs no codebuddy binary and no tmux server: the libraries are sourced
# directly, and fixtures stand in for ~/.codebuddy via CODEBUDDY_CONFIG_DIR.
# Run locally with:  bash test/codebuddy-unit-tests.sh   (or: just test-codebuddy)

set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"

SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT INT TERM
export CODEBUDDY_CONFIG_DIR="$SANDBOX/.codebuddy"
export TMUX_RESURRECT_DIR="$SANDBOX/resurrect"
export TMUX_ASSISTANT_RESURRECT_DIR="$SANDBOX/state"
mkdir -p "$CODEBUDDY_CONFIG_DIR/sessions" "$TMUX_RESURRECT_DIR" "$TMUX_ASSISTANT_RESURRECT_DIR"

# Fixture registry, in CodeBuddy 2.157's on-disk shape. 2001 and 2002 share a
# cwd, which is exactly the case a cwd-scoped lookup gets wrong.
registry() {
	printf '{"pid":%s,"lastHeartbeat":1,"sessionId":"%s","cwd":"/work/app","startedAt":1,"kind":"%s","mode":"local"}\n' \
		"$1" "$2" "$3" >"$CODEBUDDY_CONFIG_DIR/sessions/$1.json"
}
registry 2001 01a1ab37-ce88-7dbb-a1d8-0167adbf59a8 interactive
registry 2002 01a1ab38-6554-79da-bea1-fa2d64db25d9 interactive
registry 2003 interactive-2003 interactive
registry 2004 01a1ab39-0000-7000-8000-000000002004 daemon

# shellcheck source=../scripts/lib-detect.sh
source "$REPO_DIR/scripts/lib-detect.sh"
# shellcheck source=../scripts/save-assistant-sessions.sh
source "$REPO_DIR/scripts/save-assistant-sessions.sh" >/dev/null 2>&1
# shellcheck source=lib-assert.sh
source "$REPO_DIR/test/lib-assert.sh"

# Permission bits as three octal digits, BSD or GNU stat. Not `stat -f ... ||
# stat -c ...`: GNU's -f is filesystem status and succeeds with garbage.
file_mode() {
	case "$(uname -s)" in
	Darwin | *BSD) stat -f '%Lp' "$1" ;;
	*) stat -c '%a' "$1" ;;
	esac
}

awk_detect() {
	printf '%s\n' "$1" | awk -v classify_only=1 -f "$REPO_DIR/scripts/lib-detect.awk"
}

echo "== detect_tool (shell and awk agree) =="
for spec in \
	'node launcher|codebuddy|node /opt/homebrew/bin/codebuddy' \
	'node launcher with args|codebuddy|node /opt/homebrew/bin/codebuddy --model glm -y --resume 01a1' \
	'package bin path|codebuddy|node /usr/lib/node_modules/@tencent-ai/codebuddy-code/bin/codebuddy' \
	'cbc alias under node|codebuddy|node /opt/homebrew/bin/cbc' \
	'codebuddy-code alias|codebuddy|node /x/bin/codebuddy-code' \
	'bare binary|codebuddy|codebuddy --resume abc' \
	'bare cbc is not CodeBuddy|| cbc -import model.lp' \
	'path argument is not CodeBuddy||vim /tmp/codebuddy' \
	'similar name||codebuddyfoo' \
	'npm child of CodeBuddy||npm exec mcp-remote https://example/mcp' \
	'management subcommand||node /opt/homebrew/bin/codebuddy mcp list' \
	'background-session viewer||node /opt/homebrew/bin/codebuddy logs job' \
	'swarm teammate pane||node /opt/homebrew/bin/codebuddy --serve --teammate-mode --team-name t --agent-name a' \
	'--serve alone is still CodeBuddy|codebuddy|node /opt/homebrew/bin/codebuddy --serve' \
	'prompt mentioning a subcommand|codebuddy|node /opt/homebrew/bin/codebuddy fix mcp config'; do
	desc="${spec%%|*}"
	rest="${spec#*|}"
	want="${rest%%|*}"
	line="${rest#*|}"
	assert_eq "sh: $desc" "$want" "$(detect_tool "$line")"
	assert_eq "awk: $desc" "$want" "$(awk_detect "$line")"
done

echo "== get_codebuddy_session =="
assert_eq "registry: pid 2001" "01a1ab37-ce88-7dbb-a1d8-0167adbf59a8" "$(get_codebuddy_session 2001 'node /bin/codebuddy')"
assert_eq "registry: pid 2002 in the same cwd" "01a1ab38-6554-79da-bea1-fa2d64db25d9" "$(get_codebuddy_session 2002 'node /bin/codebuddy')"
assert_eq "placeholder id before the registry sync is ignored" "" "$(get_codebuddy_session 2003 'node /bin/codebuddy')"
assert_eq "non-interactive kinds are ignored" "" "$(get_codebuddy_session 2004 'node /bin/codebuddy')"
U1=01a1ab4d-baaa-7cff-969d-bfc20128b970
assert_eq "argv fallback: --resume <id>" "$U1" "$(get_codebuddy_session 2999 "node /bin/codebuddy --resume $U1")"
assert_eq "argv fallback: -r=<id>" "$U1" "$(get_codebuddy_session 2999 "node /bin/codebuddy -r=$U1")"
assert_eq "argv fallback: --session-id <id>" "my-name" "$(get_codebuddy_session 2999 'node /bin/codebuddy --session-id my-name')"
assert_eq "bare -r opens a picker, not an id" "" "$(get_codebuddy_session 2999 'node /bin/codebuddy -r --model x')"
assert_eq "-r followed by a prompt is not an id" "" "$(get_codebuddy_session 2999 'node /bin/codebuddy -r fix the bug')"
for mode in '-p hi' '--print' '-yp hi' '--serve --port 9' '--acp' '--bg --name job' '--no-session-persistence'; do
	assert_eq "not resumable as a TUI: $mode" "" \
		"$(get_codebuddy_session 2001 "node /bin/codebuddy --model glm $mode")"
done
assert_eq "a flag-like word inside the prompt does not count" "01a1ab37-ce88-7dbb-a1d8-0167adbf59a8" \
	"$(get_codebuddy_session 2001 'node /bin/codebuddy explain what -p does')"
assert_eq "a value that looks like a mode does not count" "01a1ab37-ce88-7dbb-a1d8-0167adbf59a8" \
	"$(get_codebuddy_session 2001 'node /bin/codebuddy --append-system-prompt --print')"
printf '{"session_id":"sid-after-clear","tool":"codebuddy","ppid":2001}\n' >"$STATE_DIR/codebuddy-2001.json"
assert_eq "hook state wins over a registry that lags behind /clear" "sid-after-clear" \
	"$(get_codebuddy_session 2001 'node /bin/codebuddy')"
rm -f "$STATE_DIR/codebuddy-2001.json"

echo "== get_codebuddy_session: own log follows /clear and in-TUI /resume =="
# A fixture log in CodeBuddy 2.157's shape. Lines are written for "now" so the
# process-start bound (taken from `ps`, i.e. this shell) admits them.
CB_LOG_DIR="$CODEBUDDY_CONFIG_DIR/logs/$(date +%Y-%m-%d)"
mkdir -p "$CB_LOG_DIR"
cb_log_line() { # <pid> <id> [seconds offset from now]
	local when=$(($(date +%s) + ${3:-0}))
	printf '[%s.123] [Info] [pid=%s] [waitFor] Registered mainSession: id=%s, meta=null\n' \
		"$(date -r "$when" '+%m/%d/%Y, %-I:%M:%S %p' 2>/dev/null || date -d "@$when" '+%m/%d/%Y, %-I:%M:%S %p')" \
		"$1" "$2" >>"$CB_LOG_DIR/work__0000.log"
}
LIVE=$$
L1=01a1cde9-c3ec-7442-ad53-f6464a1b60cb
L2=01a1af80-be75-7e6b-9884-350e147ba2a2
printf '{"session_id":"%s","source":"startup"}\n' "$L1" >"$STATE_DIR/codebuddy-$LIVE.json"
cb_log_line "$LIVE" "$L1" 1
cb_log_line "$LIVE" "$L2" 2
cb_log_line 999999 01a1ffff-0000-7000-8000-000000000000 3
assert_eq "newest mainSession line wins over the stale hook state" "$L2" \
	"$(get_codebuddy_session "$LIVE" 'node /bin/codebuddy')"
assert_eq "another pid's lines are ignored" "$L2" \
	"$(python3 "$REPO_DIR/scripts/py/codebuddy_log_session.py" "$CODEBUDDY_CONFIG_DIR" "$LIVE" "")"
assert_eq "lines older than the process are ignored" "" \
	"$(python3 "$REPO_DIR/scripts/py/codebuddy_log_session.py" "$CODEBUDDY_CONFIG_DIR" "$LIVE" "$(($(date +%s) + 3600))")"
assert_eq "non-numeric pid is rejected" "" \
	"$(python3 "$REPO_DIR/scripts/py/codebuddy_log_session.py" "$CODEBUDDY_CONFIG_DIR" "x$LIVE" "")"
cb_log_line "$LIVE" "interactive-$LIVE" 4
assert_eq "placeholder ids in the log are skipped" "$L2" \
	"$(get_codebuddy_session "$LIVE" 'node /bin/codebuddy')"
rm -f "$CB_LOG_DIR/work__0000.log"
assert_eq "without a log line the hook state is used" "$L1" \
	"$(get_codebuddy_session "$LIVE" 'node /bin/codebuddy')"
rm -f "$STATE_DIR/codebuddy-$LIVE.json"

echo "== codebuddy_home: CODEBUDDY_CONFIG_DIR from the process wins =="
CB_PROC="$SANDBOX/proc"
mkdir -p "$CB_PROC/2005" "$SANDBOX/alt/sessions"
printf 'CODEBUDDY_CONFIG_DIR=%s\0' "$SANDBOX/alt" >"$CB_PROC/2005/environ"
printf '{"pid":2005,"sessionId":"sid-alt-root","kind":"interactive"}\n' >"$SANDBOX/alt/sessions/2005.json"
assert_eq "process value outranks the hook's" "$SANDBOX/alt" "$(ASSISTANT_PROC_ROOT="$CB_PROC" codebuddy_home 2005)"
assert_eq "registry is read under the process root" "sid-alt-root" \
	"$(ASSISTANT_PROC_ROOT="$CB_PROC" get_codebuddy_session 2005 'node /bin/codebuddy')"

echo "== extract_cli_args =="
cli() { extract_cli_args codebuddy "$1" ""; }
assert_eq "node script token and session selector are dropped" "--model glm -y" \
	"$(cli 'node /opt/homebrew/bin/codebuddy --model glm -y --resume 01a1ab38')"
assert_eq "cbc script token is dropped" "--permission-mode plan" \
	"$(cli 'node /opt/homebrew/bin/cbc --permission-mode plan')"
assert_eq "initial prompt and its tail are dropped" "--model glm" \
	"$(cli 'node /bin/codebuddy --model glm fix the --dangerously-skip-permissions bug')"
assert_eq "one-shot and server modes are dropped" "--model glm" \
	"$(cli 'node /bin/codebuddy -p --output-format json --model glm --serve --port 9 --bg --name job')"
assert_eq "worktree and sandbox creation are dropped" "-y" \
	"$(cli 'node /bin/codebuddy -w feat -y --sandbox container --tmux')"
assert_eq "--header values are never persisted" "--model glm" \
	"$(cli 'node /bin/codebuddy -H X-Token:abc --header Y:z --model glm')"
assert_eq "an unreproducible restriction drops every flag" "" \
	"$(cli 'node /bin/codebuddy -y --disallowedTools Bash(git push)')"
assert_eq "variadic --add-dir keeps its value" "--add-dir /a -y" \
	"$(cli 'node /bin/codebuddy --add-dir /a -y')"

echo "== restore command =="
MOCK_BIN="$SANDBOX/bin"
TMUX_LOG="$SANDBOX/tmux.log"
mkdir -p "$MOCK_BIN"
cat >"$MOCK_BIN/tmux" <<'MOCK_TMUX'
#!/usr/bin/env bash
case "${1:-}" in
list-panes)
	case "$*" in
	*'#{pane_id}'*) printf '%%7|0|0|work\n' ;;
	esac
	;;
display-message)
	case "${*: -1}" in
	'#{pane_current_command}') printf 'bash\n' ;;
	'#{pane_pid}') printf '999999\n' ;;
	'#{session_id}') printf '$0\n' ;;
	esac
	;;
list-clients) printf '/dev/ttys001\n' ;;
send-keys) printf 'send-keys|%s|%s\n' "${3:-}" "${4:-}" >>"$MOCK_TMUX_LOG" ;;
show-option | clear-history) ;;
*) exit 1 ;;
esac
exit 0
MOCK_TMUX
printf '#!/usr/bin/env bash\nexit 0\n' >"$MOCK_BIN/sleep"
printf '#!/usr/bin/env bash\nexit 0\n' >"$MOCK_BIN/ps"
chmod +x "$MOCK_BIN/tmux" "$MOCK_BIN/sleep" "$MOCK_BIN/ps"
jq -n --arg cwd "$SANDBOX" '{sessions:[{pane:"work:0.0",session_name:"work",window_index:"0",pane_index:"0",
	tool:"codebuddy",session_id:"01a1ab38-6554",cwd:$cwd,cli_args:"--model glm -y",model:"glm"}]}' \
	>"$TMUX_RESURRECT_DIR/assistant-sessions.json"
: >"$TMUX_LOG"
PATH="$MOCK_BIN:$PATH" MOCK_TMUX_LOG="$TMUX_LOG" "${TEST_BASH:-bash}" "$REPO_DIR/scripts/restore-assistant-sessions.sh" >/dev/null 2>&1
assert_contains "resume replays flags then --resume <id>" "$(cat "$TMUX_LOG")" \
	"command codebuddy '--model' 'glm' '-y' --resume '01a1ab38-6554'"
assert_eq "model is not appended a second time" "1" "$(grep -o -- '--model' "$TMUX_LOG" | grep -c .)"

echo "== hooks: track and cleanup =="
FAKE_CB="$SANDBOX/codebuddy"
cat >"$FAKE_CB" <<'FAKE'
#!/usr/bin/env bash
# Runs hooks as CodeBuddy does: direct children, payload on stdin. One process
# for the whole sequence, because the state file is keyed by its PID.
while [ "$#" -ge 2 ]; do
	printf '%s' "$2" | bash "$HOOK_DIR/$1"
	shift 2
done
FAKE
chmod +x "$FAKE_CB"
run_hooks() {
	HOOK_DIR="$REPO_DIR/hooks" PATH="$MOCK_BIN:$PATH" "$FAKE_CB" "$@"
}
payload='{"session_id":"01a1ab37-aaaa","transcript_path":"/t.jsonl","source":"startup","permission_mode":"default","session":{"huge":"object"},"hook_event_name":"SessionStart"}'
run_hooks codebuddy-session-track.sh "$payload"
state_file=$(ls "$STATE_DIR"/codebuddy-*.json 2>/dev/null | head -n1)
assert_eq "track hook writes one PID-keyed file" "1" "$(ls "$STATE_DIR"/codebuddy-*.json 2>/dev/null | wc -l | tr -d ' ')"
assert_eq "state file holds the session id" "01a1ab37-aaaa" "$(jq -r .session_id "$state_file" 2>/dev/null)"
assert_eq "state file is tagged codebuddy" "codebuddy" "$(jq -r .tool "$state_file" 2>/dev/null)"
assert_eq "the bulky session object is not copied" "null" "$(jq -c .session "$state_file" 2>/dev/null)"
case "$(uname -s)" in
MINGW* | MSYS* | CYGWIN*) skip "state file is private (no POSIX modes on Windows)" ;;
*) assert_eq "state file is private" "600" "$(file_mode "$state_file")" ;;
esac
run_hooks codebuddy-session-track.sh 'not json'
assert_eq "malformed payload writes nothing" "1" "$(ls "$STATE_DIR"/codebuddy-*.json 2>/dev/null | wc -l | tr -d ' ')"
rm -f "$STATE_DIR"/codebuddy-*.json
# /clear: SessionEnd for the old conversation, then SessionStart for the new one.
run_hooks codebuddy-session-track.sh '{"session_id":"sid-old"}' \
	codebuddy-session-cleanup.sh '{}' \
	codebuddy-session-track.sh '{"session_id":"sid-new","source":"clear"}'
assert_eq "/clear leaves the new conversation tracked" "sid-new" "$(jq -r .session_id "$STATE_DIR"/codebuddy-*.json 2>/dev/null)"
rm -f "$STATE_DIR"/codebuddy-*.json
run_hooks codebuddy-session-track.sh '{"session_id":"sid-x"}' codebuddy-session-cleanup.sh '{}'
assert_eq "cleanup hook removes it on exit" "0" "$(ls "$STATE_DIR"/codebuddy-*.json 2>/dev/null | wc -l | tr -d ' ')"

echo "== install / opt-out / backups =="
cat >"$MOCK_BIN/tmux" <<'MOCK_TMUX'
#!/usr/bin/env bash
if [ "${1:-}" = "show-option" ]; then
	case "$*" in
	*'@assistant-resurrect-codebuddy') printf '%s' "${FAKE_CODEBUDDY_OPTION:-}" ;;
	*'@assistant-resurrect-opencode') printf 'off' ;;
	esac
fi
exit 0
MOCK_TMUX
INSTALL_HOME="$SANDBOX/home"
CB_DIR="$INSTALL_HOME/.codebuddy"
mkdir -p "$CB_DIR"
cat >"$CB_DIR/settings.json" <<'JSON'
{"model":"glm","hooks":{"SessionStart":[{"matcher":"startup","hooks":[{"type":"command","command":"echo mine"}]}]}}
JSON
chmod 640 "$CB_DIR/settings.json"
original=$(cat "$CB_DIR/settings.json")
install() {
	env -u CODEBUDDY_CONFIG_DIR HOME="$INSTALL_HOME" PATH="$MOCK_BIN:$PATH" \
		TMUX_ASSISTANT_RESURRECT_DIR="$INSTALL_HOME/state" \
		"${TEST_BASH:-bash}" "$REPO_DIR/tmux-assistant-resurrect.tmux" 2>/dev/null
}
install
s="$CB_DIR/settings.json"
assert_eq "user setting survives" "glm" "$(jq -r .model "$s")"
assert_eq "user hook survives" "echo mine" "$(jq -r '.hooks.SessionStart[0].hooks[0].command' "$s")"
assert_contains "SessionStart track hook installed" "$(jq -r '.hooks.SessionStart[1].hooks[0].command' "$s")" "codebuddy-session-track.sh"
assert_contains "SessionEnd cleanup hook installed" "$(jq -r '.hooks.SessionEnd[0].hooks[0].command' "$s")" "codebuddy-session-cleanup.sh"
assert_eq "file mode preserved" "640" "$(file_mode "$s")"
backups=("$INSTALL_HOME"/state/backups/*codebuddy_settings.json.*.bak)
assert_eq "one backup taken" "1" "${#backups[@]}"
assert_eq "backup holds the pre-install content" "$original" "$(cat "${backups[0]}" 2>/dev/null)"
assert_eq "backup is private" "600" "$(file_mode "${backups[0]}")"
before=$(cat "$s")
install
assert_eq "re-install is a no-op" "$before" "$(cat "$s")"
assert_eq "re-install takes no new backup" "1" "$(ls "$INSTALL_HOME"/state/backups/*codebuddy_settings* | wc -l | tr -d ' ')"
FAKE_CODEBUDDY_OPTION=off install
assert_eq "opt-out removes our hooks only" "$(jq -S . <<<"$original")" "$(jq -S 'del(.hooks.SessionEnd)' "$s")"
assert_eq "opt-out took a second backup (of the installed state)" "2" "$(ls "$INSTALL_HOME"/state/backups/*codebuddy_settings* | wc -l | tr -d ' ')"
rm -rf "$INSTALL_HOME/.codebuddy" "$INSTALL_HOME/state"
# A PATH holding only jq and the mocks, so a codebuddy installed on the
# developer's machine cannot make the installer think CodeBuddy is present.
JQ_ONLY="$SANDBOX/jq-only"
mkdir -p "$JQ_ONLY"
ln -s "$(command -v jq)" "$JQ_ONLY/jq"
env -u CODEBUDDY_CONFIG_DIR HOME="$INSTALL_HOME" PATH="$MOCK_BIN:$JQ_ONLY:/usr/bin:/bin" \
	TMUX_ASSISTANT_RESURRECT_DIR="$INSTALL_HOME/state" \
	"${TEST_BASH:-bash}" "$REPO_DIR/tmux-assistant-resurrect.tmux" 2>/dev/null
assert_eq "no CodeBuddy dir and no binary: nothing is created" "no" "$([ -e "$INSTALL_HOME/.codebuddy" ] && echo yes || echo no)"

echo "== backups for the other writers =="
BK2_HOME="$SANDBOX/home2"
mkdir -p "$BK2_HOME/.claude" "$BK2_HOME/.cursor"
printf '{"theme":"dark"}\n' >"$BK2_HOME/.claude/settings.json"
printf '{"version":1,"hooks":{}}\n' >"$BK2_HOME/.cursor/hooks.json"
env -u CODEBUDDY_CONFIG_DIR HOME="$BK2_HOME" PATH="$MOCK_BIN:$JQ_ONLY:/usr/bin:/bin" \
	TMUX_ASSISTANT_RESURRECT_DIR="$BK2_HOME/state" \
	"${TEST_BASH:-bash}" "$REPO_DIR/tmux-assistant-resurrect.tmux" 2>/dev/null
claude_bk=("$BK2_HOME"/state/backups/*claude_settings.json.*.bak)
cursor_bk=("$BK2_HOME"/state/backups/*cursor_hooks.json.*.bak)
assert_eq "Claude: one backup across its two publishes" "1" "${#claude_bk[@]}"
assert_eq "Claude: backup is the user's original" '{"theme":"dark"}' "$(cat "${claude_bk[0]}" 2>/dev/null)"
assert_eq "Cursor: backup is the user's original" '{"version":1,"hooks":{}}' "$(cat "${cursor_bk[0]}" 2>/dev/null)"
mkdir -p "$BK2_HOME/locked/state"
ln -s /nonexistent "$BK2_HOME/locked/state/backups"
printf '{"theme":"light"}\n' >"$BK2_HOME/.claude/settings.json"
env -u CODEBUDDY_CONFIG_DIR HOME="$BK2_HOME" PATH="$MOCK_BIN:$JQ_ONLY:/usr/bin:/bin" \
	TMUX_ASSISTANT_RESURRECT_DIR="$BK2_HOME/locked/state" \
	"${TEST_BASH:-bash}" "$REPO_DIR/tmux-assistant-resurrect.tmux" 2>/dev/null
assert_eq "no backup possible: the config is left unchanged" '{"theme":"light"}' "$(cat "$BK2_HOME/.claude/settings.json")"
if command -v just >/dev/null 2>&1; then
	TC_HOME="$SANDBOX/tc-home"
	mkdir -p "$TC_HOME"
	printf "set -g mouse on\nrun '~/.tmux/plugins/tpm/tpm'\n" >"$TC_HOME/.tmux.conf"
	HOME="$TC_HOME" TMUX_ASSISTANT_RESURRECT_DIR="$TC_HOME/state" just -f "$REPO_DIR/justfile" configure-tmux >/dev/null 2>&1
	HOME="$TC_HOME" TMUX_ASSISTANT_RESURRECT_DIR="$TC_HOME/state" just -f "$REPO_DIR/justfile" unconfigure-tmux >/dev/null 2>&1
	tc_bk=("$TC_HOME"/state/backups/*tmux.conf.*.bak)
	assert_eq "tmux.conf: configure and unconfigure each back up" "2" "${#tc_bk[@]}"
	assert_eq "tmux.conf: first backup is the original" "set -g mouse on" "$(head -n1 "${tc_bk[0]}" 2>/dev/null)"
	assert_contains "tmux.conf: second backup is the configured file" "$(cat "${tc_bk[1]}" 2>/dev/null)" "begin tmux-assistant-resurrect"
else
	skip "tmux.conf backups (just unavailable)"
fi

echo "== backup_config_file =="
# shellcheck source=../scripts/lib-fs.sh
source "$REPO_DIR/scripts/lib-fs.sh"
BK_HOME="$SANDBOX/bk"
mkdir -p "$BK_HOME"
export TMUX_ASSISTANT_RESURRECT_DIR="$BK_HOME/state"
cfg="$BK_HOME/conf.json"
printf 'v0\n' >"$cfg"
# Twelve runs within the same second: order must still be chronological.
for i in 1 2 3 4 5 6 7 8 9 10 11 12; do
	_CONFIG_BACKUP_DONE=""
	backup_config_file "$cfg" "$cfg" 2>/dev/null
	printf 'v%s\n' "$i" >"$cfg"
done
kept=("$BK_HOME"/state/backups/*.bak)
assert_eq "retention keeps $CONFIG_BACKUP_KEEP backups" "$CONFIG_BACKUP_KEEP" "${#kept[@]}"
assert_eq "the oldest backup is the pristine config" "v0" "$(cat "${kept[0]}")"
assert_eq "the newest backup is the last pre-write state" "v11" "$(cat "${kept[$((CONFIG_BACKUP_KEEP - 1))]}")"
leftovers=("$BK_HOME"/state/backups/*.tmp.*)
assert_eq "no temporary files are left behind" "no" "$([ -e "${leftovers[0]}" ] && echo yes || echo no)"
_CONFIG_BACKUP_DONE=""
backup_config_file "$cfg" "$cfg" 2>/dev/null
backup_config_file "$cfg" "$cfg" 2>/dev/null
printf 'v-later\n' >"$cfg"
backup_config_file "$cfg" "$cfg" 2>/dev/null
assert_eq "one backup per file per run keeps the pre-run state" "0" "$(grep -l '^v-later$' "$BK_HOME"/state/backups/*.bak 2>/dev/null | wc -l | tr -d ' ')"
_CONFIG_BACKUP_DONE=""
: >"$BK_HOME/empty"
backup_config_file "$BK_HOME/empty" "$BK_HOME/empty" 2>/dev/null
assert_eq "an empty file needs no backup" "0" "$(ls "$BK_HOME"/state/backups/*empty* 2>/dev/null | wc -l | tr -d ' ')"
rm -rf "$BK_HOME/state/backups"
ln -s "$SANDBOX" "$BK_HOME/state/backups"
_CONFIG_BACKUP_DONE=""
rc=0
backup_config_file "$cfg" "$cfg" 2>/dev/null || rc=$?
assert_eq "a symlinked backup dir is refused" "1" "$rc"

echo ""
echo "codebuddy unit tests: $PASS passed, $FAIL failed, $SKIP skipped"
[ "$FAIL" -eq 0 ]
