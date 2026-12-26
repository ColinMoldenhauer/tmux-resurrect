#!/usr/bin/env bash
#
# dev/backup.sh -- keep a copy of everything needed to get a real tmux session
# back, before experimenting with save and restore.
#
#   dev/backup.sh [create]     back up into a new ~/tmux-backup-<time> directory
#   dev/backup.sh restore DIR  put a backup back
#
# `create` only reads: it sends nothing to your panes and does not trigger a
# save. Press prefix + C-s yourself first; it warns if the last save does not
# cover every open pane.
#
# `restore` backs up the current state first, then puts back the save files,
# the per-pane state of the add-ons and the shell/tmux config. It never touches
# a running server; press prefix + C-r afterwards. Shell history is backed up
# but not put back, since that would drop the commands typed since then.

set -u

# A stale server can make tmux commands hang forever on MSYS2.
live_tmux() { timeout 15 tmux "$@" 2>/dev/null; }

DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"

die() {
	echo "error: $*" >&2
	exit 1
}

expand() {
	echo "$1" | sed "s,\$HOME,$HOME,g; s,\$HOSTNAME,$(hostname),g; s,\~,$HOME,g"
}

# name in the backup | path on this machine
sources() {
	local dir
	dir="$(live_tmux show-option -gqv @resurrect-dir)"
	[ -z "$dir" ] || echo "resurrect-custom|$(expand "$dir")"
	echo "resurrect-dot-tmux|$HOME/.tmux/resurrect"
	echo "resurrect|$DATA_HOME/tmux/resurrect"
	echo "resurrect-history|$DATA_HOME/tmux/resurrect-history"
	echo "resurrect-env|$DATA_HOME/tmux/resurrect-env"
	echo "bashrc|$HOME/.bashrc"
	echo "bash_profile|$HOME/.bash_profile"
	echo "bash_history|$HOME/.bash_history"
	echo "tmux.conf|$HOME/.tmux.conf"
	echo "config-tmux.conf|$CONFIG_HOME/tmux/tmux.conf"
}

# Follows symlinks: `last` is one, and MSYS2 cannot create a symlink whose
# target has not been copied yet.
copy_verified() {
	local from="$1" to="$2" attempt
	for attempt in 1 2 3; do   # an autosave may change files while we copy
		rm -rf "$to"
		cp -RLp "$from" "$to" && diff -r "$from" "$to" >/dev/null && return 0
		sleep 1
	done
	return 1
}

create() {
	local dest="$1" files="$1/files" name path failed=0 saves=0
	mkdir "$dest" && mkdir "$files" || die "cannot create $dest"
	chmod 700 "$dest"
	: > "$dest/manifest"

	while IFS='|' read -r name path; do
		[ -e "$path" ] || continue
		if copy_verified "$path" "$files/$name"; then
			echo "$name|$path" >> "$dest/manifest"
			echo "  saved   $path"
			[ ! -s "$files/$name/last" ] || saves=1
		else
			echo "  FAILED  $path" >&2
			failed=1
		fi
	done < <(sources)

	dump_live_server "$dest"
	[ "$saves" -eq 1 ] || { echo "  FAILED  no tmux-resurrect save found" >&2; failed=1; }
	[ "$failed" -eq 0 ] || die "the backup in $dest is incomplete"
	echo "backup complete: $dest"
}

# A readable record that doesn't depend on tmux-resurrect: every pane's
# directory, command and visible text plus scrollback.
dump_live_server() {
	local dest="$1" id
	if ! live_tmux list-sessions >/dev/null; then
		echo "  note    no tmux server is running, only files were backed up"
		return
	fi
	mkdir "$dest/panes"
	live_tmux list-panes -a -F '#{pane_id} #{session_name}:#{window_index}.#{pane_index} #{pane_current_command} #{pane_current_path}' > "$dest/panes/index.txt"
	while read -r id _; do
		live_tmux capture-pane -p -S - -t "$id" > "$dest/panes/${id#%}.txt"
	done < "$dest/panes/index.txt"
	echo "  saved   text of $(wc -l < "$dest/panes/index.txt" | tr -d ' ') open panes"
	check_save_is_current "$dest"
}

check_save_is_current() {
	local dest="$1" last="" name missing
	for name in resurrect-custom resurrect-dot-tmux resurrect; do
		[ -s "$dest/files/$name/last" ] && { last="$dest/files/$name/last"; break; }
	done
	[ -n "$last" ] || return
	echo "  last tmux-resurrect save: $(date -r "$last" '+%Y-%m-%d %H:%M:%S')"
	missing="$(comm -23 \
		<(live_tmux list-panes -a -F '#{session_grouped} #{session_name}:#{window_index}.#{pane_index}' | sed -n 's/^0 //p' | sort) \
		<(awk -F'\t' '$1 == "pane" { print $2 ":" $3 "." $6 }' "$last" | sort))"
	if [ -n "$missing" ]; then
		echo "  WARNING these open panes are not in that save. Press prefix + C-s and back up again:"
		echo "$missing" | sed 's/^/            /'
	fi
}

restore() {
	local backup="$1" name path
	[ -f "$backup/manifest" ] || die "$backup is not a backup made by this script"

	echo "backing up the current state first"
	( create "$(new_backup_dir)" ) || echo "continuing: the current state is damaged or incomplete"

	echo "restoring $backup"
	while IFS='|' read -r name path; do
		[ "$name" != "bash_history" ] || continue
		if [ -d "$backup/files/$name" ]; then
			# --remove-destination: writing through the existing `last`
			# symlink would overwrite the save it points to.
			mkdir -p "$path" && cp -Rp --remove-destination "$backup/files/$name/." "$path/"
		else
			mkdir -p "$(dirname "$path")" && cp -p "$backup/files/$name" "$path"
		fi || die "could not restore $path"
		echo "  restored  $path"
	done < "$backup/manifest"
	echo "done. Start tmux if it isn't running, then press prefix + C-r."
}

new_backup_dir() {
	local base dir n=1
	base="$HOME/tmux-backup-$(date +%Y%m%d-%H%M%S)"
	dir="$base"
	while [ -e "$dir" ]; do n=$((n + 1)); dir="$base-$n"; done
	echo "$dir"
}

case "${1:-create}" in
	create)  create "$(new_backup_dir)" ;;
	restore) [ "$#" -eq 2 ] || die "usage: $(basename "$0") restore DIR"; restore "${2%/}" ;;
	*)       sed -n '3,20s/^# \{0,1\}//p' "$0"; exit 1 ;;
esac
