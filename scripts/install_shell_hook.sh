#!/usr/bin/env bash
#
# Auto-wires shell/resurrect-conda.bash into the user's ~/.bashrc -- see
# docs/restoring_conda_envs.md. Run from resurrect.tmux's main(), which TPM
# invokes on every tmux server start, not just the initial `prefix + I` --
# TPM has no separate "just installed" hook, sourcing every plugin's .tmux
# file on every start is the only entrypoint it offers.
#
# The edit itself is one-shot, though, tracked with a sentinel file (see
# conda_env_install_sentinel) rather than by re-checking "is the block already
# there" on every run: once the sentinel exists, this script is a single
# `[ -e file ]` and stops, permanently, on this machine. That distinction
# matters if you later delete the installed block yourself without also
# flipping the off-switch below -- a marker-presence check would silently put
# it right back on the next tmux start, fighting a deliberate manual edit. The
# sentinel makes this a true one-time install action: attempted once, ever,
# and left alone after that no matter what happens to .bashrc afterwards. To
# force another attempt (e.g. .bashrc didn't exist yet at first install),
# delete the sentinel file.
#
# Placement: `conda init bash` leaves a
#   # >>> conda initialize >>>
#   ...
#   # <<< conda initialize <<<
# block in .bashrc, and shell/resurrect-conda.bash's restore half only works
# once `conda activate` is defined, i.e. strictly AFTER that block (see the
# ordering note at the top of that file). So: if conda's block is found, ours
# is inserted immediately after it. If it isn't found (this .bashrc predates
# `conda init`, or conda lives somewhere else, e.g. sourced from a separate
# file) we fall back to appending at the end of the file -- the same place the
# manual-install instructions in docs/restoring_conda_envs.md tell a human to
# put it, and no worse than what a human would do without more information.
#
# A .bak copy of the untouched file is written next to it before the one and
# only edit this script ever makes, since this is the user's real shell
# startup file, not something scoped to this repo or reversible via git.

CURRENT_DIR="$( cd "$( dirname "${BASH_SOURCE[0]}" )" && pwd )"
PLUGIN_DIR="$( cd "$CURRENT_DIR/.." && pwd )"
source "$CURRENT_DIR/variables.sh"
source "$CURRENT_DIR/helpers.sh"

conda_env_auto_install_enabled() {
	local option="$(get_tmux_option "$conda_env_auto_install_option" "$default_conda_env_auto_install")"
	[ "$option" == "on" ]
}

target_bashrc() {
	local path="$(get_tmux_option "$conda_env_bashrc_option" "")"
	path="${path:-$HOME/.bashrc}"
	echo "${path/#\~/$HOME}"
}

already_installed() {
	local bashrc="$1"
	grep -qF "$conda_env_marker_begin" "$bashrc"
}

# Persistent record that an install was *attempted* (regardless of outcome),
# in the same per-machine state dir the rest of the plugin already keeps its
# save files in -- so it survives a plugin update/reinstall through TPM,
# which would wipe a marker kept inside the plugin's own (git-managed)
# directory instead.
conda_env_install_sentinel() {
	echo "$(resurrect_dir)/conda-env-shell-hook-installed"
}

has_conda_init_block() {
	local bashrc="$1"
	grep -qF '# <<< conda initialize <<<' "$bashrc"
}

install_block() {
	local helper="$PLUGIN_DIR/shell/resurrect-conda.bash"
	printf '%s\n' \
		"$conda_env_marker_begin" \
		"# Added automatically by tmux-resurrect (scripts/install_shell_hook.sh)." \
		"# Re-activates each pane's conda env on tmux-resurrect restore. Must run" \
		"# after your conda init block (wherever that is) has defined \`conda\`." \
		"# Safe to delete this whole block; see docs/restoring_conda_envs.md. To" \
		"# stop it from being re-added, run:" \
		"#   tmux set-option -g @resurrect-conda-env-auto-install off" \
		"[ -f \"$helper\" ] && source \"$helper\"" \
		"$conda_env_marker_end"
}

insert_after_conda_block() {
	local bashrc="$1" tmp="$2"
	awk -v block="$(install_block)" '
		{ print }
		!inserted && $0 ~ /^# <<< conda initialize <<</ { print ""; print block; inserted=1 }
	' "$bashrc" > "$tmp"
}

append_at_end() {
	local bashrc="$1" tmp="$2"
	cp "$bashrc" "$tmp"
	{ echo ""; install_block; } >> "$tmp"
}

main() {
	conda_env_auto_install_enabled || exit 0

	local sentinel="$(conda_env_install_sentinel)"
	# Already attempted, once, ever -- never touch .bashrc again, even if the
	# installed block was since removed by hand.
	[ -e "$sentinel" ] && exit 0
	mkdir -p "$(dirname "$sentinel")"
	: > "$sentinel"

	local bashrc="$(target_bashrc)"
	# Don't silently create a .bashrc that doesn't exist -- an unusual shell
	# setup (fish, a dotfile manager with a different layout, ...) is more
	# likely than a genuinely missing bash config. (The sentinel above is
	# already written at this point, so this is a one-shot skip, not a retry
	# on every future tmux start -- delete the sentinel to retry.)
	[ -f "$bashrc" ] || exit 0
	# Defends against a block that's already present some other way (a
	# .bashrc copied in from another machine, a manual install) -- the
	# sentinel alone can't catch that, since it's per-machine state, not
	# derived from .bashrc's actual contents.
	already_installed "$bashrc" && exit 0

	local tmp="${bashrc}.resurrect-conda.tmp"
	if has_conda_init_block "$bashrc"; then
		insert_after_conda_block "$bashrc" "$tmp"
	else
		append_at_end "$bashrc" "$tmp"
	fi

	cp "$bashrc" "$bashrc.resurrect-conda.bak"
	mv "$tmp" "$bashrc"
}

main
