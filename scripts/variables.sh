# key bindings
default_save_key="C-s"
save_option="@resurrect-save"
save_path_option="@resurrect-save-script-path"

default_restore_key="C-r"
restore_option="@resurrect-restore"
restore_path_option="@resurrect-restore-script-path"

# default processes that are restored
default_proc_list_option="@resurrect-default-processes"
default_proc_list='vi vim view nvim emacs man less more tail top htop irssi weechat mutt'

# User defined processes that are restored
#  'false' - nothing is restored
#  ':all:' - all processes are restored
#
# user defined list of programs that are restored:
#  'my_program foo another_program'
restore_processes_option="@resurrect-processes"
restore_processes=""

# Defines part of the user variable. Example usage:
#   set -g @resurrect-strategy-vim "session"
restore_process_strategy_option="@resurrect-strategy-"

inline_strategy_token="->"
inline_strategy_arguments_token="*"

save_command_strategy_option="@resurrect-save-command-strategy"
default_save_command_strategy="ps"

# Pane contents capture options.
# @resurrect-pane-contents-area option can be:
#   'visible' - capture only the visible pane area
#   'full'    - capture the full pane contents
pane_contents_option="@resurrect-capture-pane-contents"
pane_contents_area_option="@resurrect-pane-contents-area"
default_pane_contents_area="full"

# set to 'on' to ensure panes are never ever overwritten
overwrite_option="@resurrect-never-overwrite"

# Hooks are set via ${hook_prefix}${name}, i.e. "@resurrect-hook-post-save-all"
hook_prefix="@resurrect-hook-"

delete_backup_after_option="@resurrect-delete-backup-after"
default_delete_backup_after="30" # days

# Conda environment capture/restore -- see docs/restoring_conda_envs.md.
#
# Pane option that shell/resurrect-conda.bash keeps updated with the pane's
# currently active conda env. Read at save time from inside the pane format
# string, so it costs no extra tmux call per pane.
conda_env_pane_option="@resurrect-conda-env"

# Environment variable the saved env name is handed back to a restored pane in,
# via `-e` on new-session/new-window/split-window. Consumed by the activation
# snippet in shell/resurrect-conda.bash.
conda_env_variable="TMUX_RESURRECT_RESTORE_CONDA_ENV"

# set to 'off' to keep saving conda envs but stop re-activating them on restore
conda_env_restore_option="@resurrect-restore-conda-env"
default_conda_env_restore="on"

# Automatic .bashrc wiring for shell/resurrect-conda.bash, done by
# scripts/install_shell_hook.sh -- see docs/restoring_conda_envs.md. Set to
# 'off' to manage the `source .../resurrect-conda.bash` line yourself instead.
conda_env_auto_install_option="@resurrect-conda-env-auto-install"
default_conda_env_auto_install="on"

# Override which file gets the source line. Defaults to ~/.bashrc, resolved at
# runtime in install_shell_hook.sh since the default needs $HOME expanded.
conda_env_bashrc_option="@resurrect-conda-env-bashrc"

# Delimiters of the block install_shell_hook.sh inserts/looks for -- same
# ">>> name >>>" / "<<< name <<<" convention `conda init` itself uses in the
# same file, both so a human sees a familiar shape and so we can grep for
# conda's own block to insert immediately after it.
conda_env_marker_begin="# >>> tmux-resurrect conda-env >>>"
conda_env_marker_end="# <<< tmux-resurrect conda-env <<<"
