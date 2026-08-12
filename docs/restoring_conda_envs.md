# Restoring conda environments

**Status: prototype.** Bash only, conda only.

This plugin can remember which conda environment each pane had active, and
re-activate it when the pane is restored.

## Setup

Nothing to do — this installs itself, once, the first time the plugin loads.
TPM has no separate "just installed" hook, so `scripts/install_shell_hook.sh`
technically runs on every tmux server start (via `resurrect.tmux`'s `main()`),
but the actual edit happens exactly once, ever, on a given machine — see
"One-shot, not idempotent-by-rechecking" below. It adds a marked block to
`~/.bashrc`:

    # >>> tmux-resurrect conda-env >>>
    ...
    [ -f ".../shell/resurrect-conda.bash" ] && source ".../shell/resurrect-conda.bash"
    # <<< tmux-resurrect conda-env <<<

It's placement-aware: if it finds `conda init`'s own
`# >>> conda initialize >>> ... <<<` block, it inserts immediately after it,
since the restore half only works once `conda activate` is defined; otherwise
it appends at the end of the file. A `.bashrc.resurrect-conda.bak` copy of the
file is written right before that one edit.

To opt out — manage the `source` line yourself, or don't want this plugin
editing `~/.bashrc` at all:

    set -g @resurrect-conda-env-auto-install 'off'

and add the line manually instead, after your `conda initialize` block:

    source ~/.tmux/plugins/tmux-resurrect/shell/resurrect-conda.bash

Either way, nothing needs enabling in `.tmux.conf` beyond that. Without the
`source` line present — by either path — the feature is simply inert: nothing
publishes an env, the save file records an empty column, and restore behaves
exactly as it did before.

### One-shot, not idempotent-by-rechecking

The install is gated by a sentinel file (`conda-env-shell-hook-installed`,
next to your save files — see `docs/save_dir.md` for where that is), not by
re-checking "is the marker already in `.bashrc`" on every tmux start. That
distinction matters if you later remove the installed block by hand *without*
also setting the option above: a recheck-based approach would see no marker
on the next tmux start and quietly put it back, overriding your edit. The
sentinel makes this a genuine one-time install action instead — attempted
once, ever, and left alone after that no matter what you do to `.bashrc`
afterwards.

To force another install attempt (for example, `.bashrc` didn't exist yet the
first time this plugin loaded), delete that sentinel file and reload tmux.

## How it works

Saving and restoring an env is not symmetrical with the rest of resurrect, so
it needs a shell-side helper at both ends.

**Save.** `conda activate` is a shell function that mutates its own shell's
environment. There is nothing readable from the outside to sample at save time
— `/proc/<pane_pid>/environ` reports the environment the shell was *exec'd*
with and is never updated afterwards. So the value has to be pushed out from
inside the shell, as it changes: `shell/resurrect-conda.bash` writes
`$CONDA_DEFAULT_ENV` to a tmux **pane option** (`@resurrect-conda-env`) on
every prompt where it actually changed.

`scripts/save.sh` then reads that option straight out of the pane format
string (`#{@resurrect-conda-env}`) and appends it as the last column of each
`pane` line, keyed — like every other pane field — by
`session:window.pane` position. Because it rides along in the format string
resurrect already evaluates, it costs no extra `tmux` call per pane.

**Restore.** `scripts/restore.sh` reads that column back and passes it to the
pane it is about to create as an environment variable, using tmux's `-e` flag:

    tmux split-window -e TMUX_RESURRECT_RESTORE_CONDA_ENV=geo-py311 -t "$target" -c "$dir"

`shell/resurrect-conda.bash` picks `$TMUX_RESURRECT_RESTORE_CONDA_ENV` up while
`.bashrc` is still being sourced, activates it, and unsets it.

The point of injecting at spawn time rather than acting on a live pane is that
activation happens *before the pane's first prompt is drawn*. The first prompt
already shows the right env — nothing is typed into the pane, there is no
redraw to force, and there is no window in which a restored pane sits visibly
in the wrong environment.

## Options

    # save conda envs, but don't re-activate them on restore
    set -g @resurrect-restore-conda-env 'off'

    # don't auto-install the shell/resurrect-conda.bash source line into ~/.bashrc
    set -g @resurrect-conda-env-auto-install 'off'

    # target a .bashrc somewhere other than ~/.bashrc
    set -g @resurrect-conda-env-bashrc '/path/to/bashrc'

## Limitations

- **Bash only.** The helper is a bash file, and the auto-installer only knows
  how to edit `.bashrc`. zsh needs an equivalent using `precmd_functions` and
  its own installer target (`.zshrc`).
- **The auto-installer never creates a missing `~/.bashrc`.** If none exists
  yet, it's treated as a non-bash setup and skipped rather than assumed to be
  an oversight.
- **Panes that already exist are not touched.** The env is injected when a pane
  is spawned, so a restore into a session whose panes are already running
  leaves those panes' envs alone — same rule resurrect already applies to
  restoring pane processes.
- **`TMUX_RESURRECT_RESTORE_CONDA_ENV` is a shared name.** It is unset
  immediately after use, so it does not reach child processes, but a pane
  spawned by something else with that variable set would also activate it.
- **Save files are forward-compatible, not backward.** A file written by this
  version has 12 columns per `pane` line instead of 11. Older files restore
  fine here (the column reads back empty); files written here may confuse
  another tool that assumes the `pane` line ends at column 11.
