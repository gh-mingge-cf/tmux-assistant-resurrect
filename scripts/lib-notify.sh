#!/usr/bin/env bash
# Shared user-visible warnings. Sourced, never executed.
#
# Everything this plugin runs is invisible when it fails: TPM discards the
# entry point's output, tmux-resurrect evals the save/restore hooks with their
# stderr going nowhere, and the session hooks run inside the assistant. A state
# directory the user cannot write (one left owned by root by an earlier `sudo`)
# therefore made every save and every hook install fail without a trace, and
# the first symptom was a restore that brought nothing back.
#
# notify_user() puts the problem in the tmux status line. It is best effort:
# outside tmux, or when tmux refuses, it does nothing beyond what the caller
# already wrote to stderr.

# Repeats of the same message are shown at most once per this many seconds.
# continuum saves as often as every minute, and a warning on every save would
# be noise rather than information.
NOTIFY_REPEAT_SECONDS=600
NOTIFY_STAMP_OPTION=@assistant-resurrect-notified

_notify_now() {
	date +%s 2>/dev/null || echo 0
}

# Status-line text, made safe for display-message: '#' would start a format,
# and control characters must not reach the terminal.
_notify_sanitize() {
	local msg="$1"
	msg="${msg//$'\n'/ }"
	msg="${msg//$'\r'/ }"
	msg="${msg//$'\033'/}"
	msg="${msg//$'\t'/ }"
	printf '%s' "${msg//#/##}"
}

# notify_user <message>
notify_user() {
	local msg="$1" text stamp now key last_key last_at quoted
	# Only inside tmux (run-shell, TPM and pane processes all have $TMUX): from
	# anywhere else a bare `tmux` would reach whichever server owns the default
	# socket, which need not be the one this is about.
	[ -n "${TMUX:-}" ] || return 0
	command -v tmux >/dev/null 2>&1 || return 0
	[ "$(tmux show-option -gqv @assistant-resurrect-notify 2>/dev/null)" != "off" ] || return 0

	key=$(printf '%s' "$msg" | cksum | awk '{print $1}')
	now=$(_notify_now)
	stamp=$(tmux show-option -gqv "$NOTIFY_STAMP_OPTION" 2>/dev/null || true)
	last_at="${stamp%% *}"
	last_key="${stamp#* }"
	case "$last_at" in '' | *[!0-9]*) last_at=0 ;; esac
	if [ "$last_key" = "$key" ] && [ $((now - last_at)) -lt "$NOTIFY_REPEAT_SECONDS" ]; then
		return 0
	fi
	tmux set-option -gq "$NOTIFY_STAMP_OPTION" "$now $key" 2>/dev/null || true

	text=$(_notify_sanitize "tmux-assistant-resurrect: $msg")
	# With no client attached, as during continuum's restore at server start,
	# display-message still succeeds but shows nothing: queue the message for
	# the first client that attaches instead. Single-quoted tmux string, so
	# only a literal ' needs replacing.
	if [ -z "$(tmux list-clients -F x 2>/dev/null)" ]; then
		local sq="'"
		quoted="'${text//$sq/ }'"
		tmux set-hook -g 'client-attached[42]' \
			"display-message -d 15000 $quoted ; set-hook -gu client-attached[42]" 2>/dev/null || true
		return 0
	fi
	# -d (tmux 3.2+) keeps it up long enough to be read; older tmux lacks it.
	tmux display-message -d 15000 "$text" 2>/dev/null || tmux display-message "$text" 2>/dev/null || true
	return 0
}

# Forget the repeat suppression once things work again, so that a new failure
# is shown at once instead of up to NOTIFY_REPEAT_SECONDS later.
notify_clear() {
	[ -n "${TMUX:-}" ] || return 0
	command -v tmux >/dev/null 2>&1 || return 0
	tmux set-option -gqu "$NOTIFY_STAMP_OPTION" 2>/dev/null || true
}

# assistant_state_dir_problem <dir>
#
# Prints why <dir> cannot be used as the state directory, with a fix; prints
# nothing when it exists and is writable, or when it can be created.
assistant_state_dir_problem() {
	local dir="$1" ancestor owner me fix
	me=$(id -un 2>/dev/null || echo "$USER")
	if [ -e "$dir" ] || [ -L "$dir" ]; then
		if [ ! -d "$dir" ]; then
			printf '%s is not a directory; remove it or set TMUX_ASSISTANT_RESURRECT_DIR\n' "$dir"
		elif [ ! -w "$dir" ] || [ ! -x "$dir" ]; then
			owner=$(ls -ld "$dir" 2>/dev/null | awk '{print $3}')
			printf '%s is not writable by %s (owner: %s); fix with: sudo chown -R %s %s\n' \
				"$dir" "$me" "${owner:-?}" "$me" "$dir"
		fi
		return 0
	fi
	ancestor="$dir"
	while [ -n "$ancestor" ] && [ ! -e "$ancestor" ]; do
		case "$ancestor" in */*) ancestor="${ancestor%/*}" ;; *) ancestor="" ;; esac
	done
	[ -n "$ancestor" ] || ancestor=/
	if [ ! -d "$ancestor" ]; then
		printf 'cannot create %s: %s is not a directory\n' "$dir" "$ancestor"
	elif [ ! -w "$ancestor" ] || [ ! -x "$ancestor" ]; then
		owner=$(ls -ld "$ancestor" 2>/dev/null | awk '{print $3}')
		case "$ancestor" in
		"$HOME"/*) fix="fix with: sudo chown -R $me $ancestor" ;;
		*) fix="set TMUX_ASSISTANT_RESURRECT_DIR to a writable directory" ;;
		esac
		printf 'cannot create %s: %s is not writable by %s (owner: %s); %s\n' \
			"$dir" "$ancestor" "$me" "${owner:-?}" "$fix"
	fi
	return 0
}
