#!/usr/bin/env bash
# Shared filesystem helpers for updating a user-owned config file in place.
#
# A dotfile manager commonly symlinks the files this plugin edits
# (~/.claude/settings.json, ~/.cursor/hooks.json, ~/.tmux.conf). Writing them
# with `mktemp` + `mv` onto the path the user gave replaces the link itself and
# silently detaches the file from the repo tracking it, so every writer resolves
# the chain first and publishes beside the resolved target instead.
#
# Sourced by tmux-assistant-resurrect.tmux and by the justfile recipes; both
# already depend on scripts/ being present.

# Walk a symlink chain and print the final target. Bounded, because a cycle
# would otherwise spin forever. Relative links resolve against the directory
# holding the link, and `..` is left in place: normalising it lexically would
# change which file a chain through a symlinked directory refers to.
#
# Exit status: 0 and prints the resolved path; 1 if a readlink failed; 2 if the
# chain is too deep or cyclic. Callers distinguish the two so their message can
# say which.
#
# Known limitation: a target name ending in a newline reads back identically to
# one without it, because BSD readlink appends a newline of its own, so such a
# link resolves to the shorter name.
resolve_symlink_target() {
	local target="$1" link link_depth=0
	while [ -L "$target" ] && [ "$link_depth" -lt 16 ]; do
		link=$(readlink "$target") || return 1
		case "$link" in
			/*) target="$link" ;;
			*) target="$(dirname "$target")/$link" ;;
		esac
		link_depth=$((link_depth + 1))
	done
	if [ -L "$target" ]; then
		return 2
	fi
	printf '%s' "$target"
}

# Print a file's permission bits as octal digits, or return 1.
#
# BSD stat's %p includes the file type plus all permission bits; keep its final
# four octal digits. The literal "mode:" prefix makes GNU stat -f output fail
# the octal guard below, so the GNU -c form is retried. GNU's own -c '%a' may
# return three digits rather than four; chmod accepts either.
file_mode_of() {
	local path="$1" mode
	mode=$(stat -f 'mode:%p' "$path" 2>/dev/null || true)
	case "$mode" in
		mode:*) mode=${mode#mode:} ;;
		*) mode="" ;;
	esac
	case "$mode" in
		'' | *[!0-7]*) mode="" ;;
		*)
			if [ "${#mode}" -ge 4 ]; then
				mode=${mode#"${mode%????}"}
			else
				mode=""
			fi
			;;
	esac
	case "$mode" in
		'' | *[!0-7]*) mode=$(stat -c '%a' "$path" 2>/dev/null || true) ;;
	esac
	case "$mode" in
		'' | *[!0-7]*) return 1 ;;
	esac
	printf '%s' "$mode"
}

# Copy a user-owned config into the plugin's private backup directory, just
# before it is replaced. The atomic publish in each writer protects against a
# torn write, not against a wrong one: without this, a bad merge or an
# uninstall that removes too much leaves nothing to go back to.
#
# Usage: backup_config_file <path-as-configured> <resolved-target>
# Exit status: 0 when a backup exists or none was needed; 1 when it could not be
# made. Writers treat 1 as "leave the config unchanged": an update that cannot
# be undone is not worth making automatically.
#
# Call it after the new content has been produced and validated, so a malformed
# config that will be left alone does not generate a backup, and directly rather
# than in $(): the per-run memo below has to survive into the next call.
#
# Backups live under the state directory, not beside the target. The target is
# commonly inside a dotfiles repo, and these copies can hold credentials, so a
# sibling file is one `git add .` away from being published. For the same reason
# they are always 0600, whatever mode the config had.
#
# One writer can publish twice in a run (Claude's two hook events). The memo
# keeps the backup at the state the user had rather than a half-applied one.
# Comparing with the newest backup keeps a repeated install from accumulating
# identical copies. Retention keeps CONFIG_BACKUP_KEEP files in total: the
# oldest, which is the config as it was before this plugin first touched it,
# and the newest CONFIG_BACKUP_KEEP - 1.
#
# Names are <path>.<seq>.<UTC stamp>.bak. The zero-padded sequence keeps lexical
# order chronological even for several backups within one second, which a
# timestamp alone cannot.
CONFIG_BACKUP_KEEP=10
_CONFIG_BACKUP_DONE=""
_LIB_FS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Note that <path> was just created by the plugin: it holds nothing of the
# user's, so there is nothing to back up during this run.
config_backup_mark_created() {
	_CONFIG_BACKUP_DONE="${_CONFIG_BACKUP_DONE}:$1:"
}

_config_backup_dir() {
	# In a subshell: lib-detect.sh defines a two-argument shell_quote that would
	# otherwise replace the one-argument version in the TPM entry point.
	(
		# shellcheck source=scripts/lib-detect.sh
		. "$_LIB_FS_DIR/lib-detect.sh" || exit 1
		state_dir=$(assistant_state_dir) || exit 1
		ensure_assistant_state_dir "$state_dir" || exit 1
		backup_dir="$state_dir/backups"
		[ ! -L "$backup_dir" ] || exit 1
		if [ ! -d "$backup_dir" ]; then
			(umask 077 && mkdir "$backup_dir") 2>/dev/null || [ -d "$backup_dir" ] || exit 1
		fi
		printf '%s' "$backup_dir"
	)
}

_config_backup_prune() {
	local prefix="$1" f total=0 excess i=1
	local -a files=()
	# Glob order is lexical, and the sequence number makes that chronological.
	for f in "$prefix".[0-9][0-9][0-9][0-9][0-9][0-9].*.bak; do
		[ -f "$f" ] || continue
		files[total]="$f"
		total=$((total + 1))
	done
	excess=$((total - CONFIG_BACKUP_KEEP))
	while [ "$i" -le "$excess" ]; do
		rm -f "${files[i]}" 2>/dev/null || true
		i=$((i + 1))
	done
	return 0
}

backup_config_file() {
	local path="$1" target="$2" backup_dir name prefix stamp tmp f newest="" seq final
	case "$_CONFIG_BACKUP_DONE" in *":$path:"*) return 0 ;; esac
	# Nothing to preserve: configure-tmux touches a missing ~/.tmux.conf.
	[ -s "$target" ] || return 0

	backup_dir=$(_config_backup_dir) || {
		echo "tmux-assistant-resurrect: cannot prepare backup directory for $path" >&2
		! declare -F notify_user >/dev/null || notify_user "$path left unchanged: cannot create the backup directory"
		return 1
	}
	name=$(printf '%s' "${path#/}" | sed 's/[^A-Za-z0-9._-]/_/g')
	prefix="$backup_dir/$name"

	for f in "$prefix".[0-9][0-9][0-9][0-9][0-9][0-9].*.bak; do
		[ -f "$f" ] && newest="$f"
	done
	if [ -z "$newest" ] || ! cmp -s "$target" "$newest"; then
		seq=1
		if [ -n "$newest" ]; then
			seq="${newest#"$prefix".}"
			seq="${seq%%.*}"
			seq=$((10#$seq + 1))
		fi
		stamp=$(date -u +%Y%m%dT%H%M%SZ)
		final=$(printf '%s.%06d.%s.bak' "$prefix" "$seq" "$stamp")
		# mktemp creates the file 0600, before any content reaches it. `ln`
		# publishes without clobbering a name a concurrent run just took.
		tmp=$(mktemp "$prefix.tmp.XXXXXX") || {
			echo "tmux-assistant-resurrect: cannot create backup for $path" >&2
			return 1
		}
		if ! cat "$target" >"$tmp" || ! ln "$tmp" "$final" 2>/dev/null; then
			rm -f "$tmp"
			echo "tmux-assistant-resurrect: cannot back up $path" >&2
			! declare -F notify_user >/dev/null || notify_user "$path left unchanged: cannot write its backup"
			return 1
		fi
		rm -f "$tmp"
		_config_backup_prune "$prefix"
		echo "tmux-assistant-resurrect: backed up $path to $final" >&2
	fi
	_CONFIG_BACKUP_DONE="${_CONFIG_BACKUP_DONE}:$path:"
	return 0
}
