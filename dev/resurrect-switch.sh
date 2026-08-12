#!/usr/bin/env bash
#
# Flip ~/.tmux/plugins/tmux-resurrect between the original clone and this
# dev repo. tmux-resurrect's key bindings reference that path as a literal
# string, resolved fresh each time a binding runs -- so once the symlink is
# in place, switching targets takes effect immediately, no tmux reload
# required.
set -euo pipefail

DEV="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LINK=~/.tmux/plugins/tmux-resurrect
ORIGINAL=~/.tmux/plugins/tmux-resurrect.original

usage() {
	cat >&2 <<-EOF
	usage: $(basename "$0") [dev|og|status|init|reset|remove-hook]

	  dev                point the symlink at this dev repo
	  og                 point the symlink at the pristine original clone
	  status             print what the symlink currently points at (default)
	  init               one-time setup: convert a plain plugin dir into the
	                     symlink toggle (moves it aside as the "og" clone,
	                     then symlinks)
	  reset              inverse of init: remove the symlink and restore the
	                     plain plugin dir, so TPM manages it normally again
	  remove-hook        strip install_shell_hook.sh's installed block back
	                     out of .bashrc (backed up first) and delete the
	                     install sentinel, so the next tmux start (or
	                     prefix+I) attempts a fresh install -- for testing
	                     changes to the install logic itself, e.g. after
	                     switching back to dev following a while on og
	EOF
	exit 1
}

# scripts/install_shell_hook.sh's own vars/helpers -- conda_env_marker_begin,
# conda_env_marker_end, conda_env_bashrc_option, resurrect_dir(), etc.
load_hook_vars() {
	source "$DEV/scripts/variables.sh"
	source "$DEV/scripts/helpers.sh"
}

hook_bashrc_path() {
	local path="$(get_tmux_option "$conda_env_bashrc_option" "")"
	path="${path:-$HOME/.bashrc}"
	echo "${path/#\~/$HOME}"
}

hook_sentinel_path() {
	echo "$(resurrect_dir)/conda-env-shell-hook-installed"
}

remove_bashrc_hook() {
	local bashrc="$(hook_bashrc_path)"
	if [ ! -f "$bashrc" ] || ! grep -qF "$conda_env_marker_begin" "$bashrc"; then
		echo "no installed hook block found in $bashrc -- nothing to remove"
		return 0
	fi
	local tmp="${bashrc}.remove-hook.tmp"
	cp "$bashrc" "$bashrc.remove-hook.bak"
	awk -v b="$conda_env_marker_begin" -v e="$conda_env_marker_end" '
		$0==b {skip=1; next}
		$0==e {skip=0; next}
		skip {next}
		{print}
	' "$bashrc" > "$tmp"
	mv "$tmp" "$bashrc"
	echo "removed installed hook block from $bashrc (backup: $bashrc.remove-hook.bak)"
}

case "${1:-status}" in
	dev) target="$DEV" ;;
	og) target="$ORIGINAL" ;;
	status)
		echo "tmux-resurrect = $(readlink -f "$LINK")"
		exit 0
		;;
	init)
		if [ -L "$LINK" ]; then
			echo "error: $LINK is already a symlink -- nothing to init" >&2
			exit 1
		fi
		if [ ! -d "$LINK" ]; then
			echo "error: $LINK does not exist" >&2
			exit 1
		fi
		if [ -e "$ORIGINAL" ]; then
			echo "error: $ORIGINAL already exists -- refusing to overwrite" >&2
			exit 1
		fi
		mv "$LINK" "$ORIGINAL"
		ln -s "$ORIGINAL" "$LINK"
		echo "tmux-resurrect -> $ORIGINAL (og) -- run '$(basename "$0") dev' to switch to the dev repo"
		exit 0
		;;
	reset)
		if [ ! -L "$LINK" ]; then
			echo "error: $LINK is not a symlink -- nothing to reset" >&2
			exit 1
		fi
		rm "$LINK"
		mv "$ORIGINAL" "$LINK"
		echo "tmux-resurrect toggle undone -- $LINK is a plain directory again"
		exit 0
		;;
	remove-hook)
		load_hook_vars
		remove_bashrc_hook
		sentinel="$(hook_sentinel_path)"
		rm -f "$sentinel"
		echo "removed sentinel: $sentinel"
		echo "next tmux start (or prefix+I) will attempt a fresh install"
		exit 0
		;;
	*) usage ;;
esac

if [ ! -L "$LINK" ]; then
	echo "error: $LINK is not a symlink (expected the toggle setup already in place)" >&2
	exit 1
fi

ln -sfn "$target" "$LINK"
echo "tmux-resurrect -> $target"
