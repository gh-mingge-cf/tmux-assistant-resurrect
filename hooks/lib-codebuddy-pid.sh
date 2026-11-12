#!/usr/bin/env bash
# Shared helper for CodeBuddy Code hooks — finds the main CodeBuddy process PID.
# Sourced by codebuddy-session-track.sh and codebuddy-session-cleanup.sh.
#
# CodeBuddy is a Node program, so its process shows up as
# `node /path/to/codebuddy ...` (or `.../cbc`). On CodeBuddy 2.157 the hook's
# $PPID is that process, but an intermediate `sh -c` is tolerated the same way
# the Claude helper tolerates one. Classification goes through detect_tool(), so
# the hook and the save script agree on what a CodeBuddy process is.

# Requires detect_tool() from scripts/lib-detect.sh.
find_codebuddy_pid() {
	local pid="$PPID"
	local max_depth=5 args
	while [ "$max_depth" -gt 0 ] && [[ "$pid" =~ ^[0-9]+$ ]] && [ "$pid" -gt 1 ]; do
		args=$(ps -o args= -p "$pid" 2>/dev/null || true)
		if [ "$(detect_tool "$args")" = "codebuddy" ]; then
			echo "$pid"
			return
		fi
		pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
		max_depth=$((max_depth - 1))
	done
	echo "$PPID"
}
