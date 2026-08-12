# tmux-resurrect -- conda environment save/restore, bash side.
#
# Source this from ~/.bashrc, AFTER your `conda initialize` block:
#
#     source ~/.tmux/plugins/tmux-resurrect/shell/resurrect-conda.bash
#
# It does the two halves tmux itself can't:
#
#   1. RESTORE (runs once, right here at source time). If tmux spawned this
#      shell with $TMUX_RESURRECT_RESTORE_CONDA_ENV set -- which scripts/restore.sh
#      does via `-e` on new-session/new-window/split-window -- activate that env.
#
#   2. SAVE (runs every prompt). Publish the currently active conda env to a
#      tmux *pane option*, which scripts/save.sh reads back out at save time.
#
# Why a pane option and not just letting save.sh look at the pane's process:
# `conda activate` is a shell function that mutates the shell's own environment.
# /proc/<pane_pid>/environ shows the environment the shell was *exec'd* with and
# is not updated afterwards, so there is nothing on the outside to read. The
# env has to be pushed out from inside the shell, while it changes.
#
# Order matters: the restore half must come after conda's init block, because
# `conda activate` is only defined once that block has run.

# Interactive shells inside tmux only.
[[ $- == *i* ]] || return 0
[[ -n ${TMUX:-} ]] || return 0
command -v tmux >/dev/null 2>&1 || return 0

# Keep in sync with $conda_env_pane_option / $conda_env_variable in
# scripts/variables.sh.
__resurrect_conda_pane_option="@resurrect-conda-env"

# --- 1. restore --------------------------------------------------------------
#
# This runs while ~/.bashrc is still being sourced, i.e. before this shell has
# drawn its first prompt. That is the whole point of passing the env in at spawn
# time rather than applying it to a live pane afterwards: the very first prompt
# already shows the restored env, with no redraw to force, nothing typed into
# the pane, and no window where a restored pane briefly sits in the wrong env.
if [[ -n ${TMUX_RESURRECT_RESTORE_CONDA_ENV:-} ]]; then
	# Skip when conda's own init already left us in that env (typically 'base'):
	# a no-op `conda activate` still costs a subprocess per pane, and a restore
	# runs one of these per pane.
	if [[ ${TMUX_RESURRECT_RESTORE_CONDA_ENV} != "${CONDA_DEFAULT_ENV:-}" ]] && command -v conda >/dev/null 2>&1; then
		conda activate "$TMUX_RESURRECT_RESTORE_CONDA_ENV"
	fi
	# One-shot. Left set, it would be inherited by every child process and every
	# nested shell started in this pane, each of which would re-activate it --
	# including a plain `bash` the user runs an hour later, long after the
	# restore this came from.
	unset TMUX_RESURRECT_RESTORE_CONDA_ENV
fi

# --- 2. save -----------------------------------------------------------------
#
# Runs on every prompt, so it has to stay cheap: the common case is that nothing
# changed since the last prompt, and then this is a string comparison and
# nothing else -- no tmux call, no subprocess. Only an actual `conda activate` /
# `conda deactivate` since the last prompt costs one `tmux set-option`.
#
# This is not "saving" in the resurrect sense -- it never touches the save file.
# It keeps a live value fresh in the tmux server so that whenever a real save
# does happen (C-a C-s, or tmux-continuum's timer), what save.sh reads is
# current. The env has to be tracked continuously because it changes
# interactively between saves; reading it once at save time is not possible
# (see the /proc note above).
__resurrect_conda_publish() {
	[[ ${CONDA_DEFAULT_ENV:-} == "${__resurrect_conda_last-}" ]] && return 0
	__resurrect_conda_last="${CONDA_DEFAULT_ENV:-}"
	tmux set-option -p -t "${TMUX_PANE:-}" \
		"$__resurrect_conda_pane_option" "$__resurrect_conda_last" 2>/dev/null
}

# Prefer bash-preexec's precmd_functions when present -- frameworks like bash-it
# own $PROMPT_COMMAND outright and would clobber an append to it.
if [[ -n ${precmd_functions+x} ]]; then
	case " ${precmd_functions[*]} " in
		*" __resurrect_conda_publish "*) ;;
		*) precmd_functions+=(__resurrect_conda_publish) ;;
	esac
else
	case ";${PROMPT_COMMAND:-};" in
		*";__resurrect_conda_publish;"*) ;;
		*) PROMPT_COMMAND="__resurrect_conda_publish${PROMPT_COMMAND:+; $PROMPT_COMMAND}" ;;
	esac
fi
