#!/usr/bin/env bash
#
# dev/sandbox-test.sh -- full save -> kill server -> restore round trip in a
# throwaway tmux server, safe to run while your real tmux session is open.
#
# Everything a real run would touch is redirected into one temp directory:
#
#   tmux server     own socket (-S), own TMUX_TMPDIR, own config
#   save files      own $HOME and $XDG_DATA_HOME, so @resurrect-dir's default
#                   lands in the sandbox
#   shell rc files  the plugins edit $HOME/.bashrc, which is the sandbox's
#   shell history   own, initially empty $HISTFILE
#
# This is checked rather than assumed: before any plugin is loaded, the script
# asks the test server's own shells which home, socket and history they really
# use and stops if one of them is real. At the end it checks that your running
# server, save files, rc files and history show no trace of the test.
#
# Every run starts with an empty history, so there is none to clear.
#
# Restoring needs an attached client (restore.sh uses switch-client), and there
# is no portable way to fake a terminal. Instead, a second throwaway server
# (the "driver") runs `tmux attach` in one of its panes. That also lets us press
# the real save/restore keys.
#
# Exit status: 0 if nothing failed, 1 if a check failed, 2 on a usage or setup
# error.

set -u

PLUGIN_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
REAL_HOME="$HOME"

usage() {
	cat <<-USAGE
	usage: $(basename "$0") [options]

	  --history DIR     also load the tmux-resurrect-history plugin from DIR and
	                    check that every pane gets its own history back
	  --user-rc         source your real ~/.bashrc in the test panes instead of
	                    using a minimal one with a stand-in for conda. Its history
	                    is still redirected, but anything else it does is real.
	  --conda-env NAME  with --user-rc: an existing conda env to test with
	  --attach          open the restored session in this terminal afterwards,
	                    to look around by hand. Detach (C-b d) to clean up.
	  --keep            keep the temp directory for inspection
	  --timeout SECS    how long to wait for each step (default 60)
	USAGE
}

HISTORY_DIR="" USER_RC=0 CONDA_ENV="" ATTACH=0 KEEP=0 TIMEOUT=60

die() {
	echo "error: $*" >&2
	exit 2
}

need_value() {
	[ "$2" -ge 2 ] || die "$1 needs a value"
}

while [ "$#" -gt 0 ]; do
	case "$1" in
		--history)
			need_value "$1" "$#"
			HISTORY_DIR="$(cd "$2" 2>/dev/null && pwd)" || die "no such directory: $2"
			[ -f "$HISTORY_DIR/resurrect-history.tmux" ] || die "no resurrect-history.tmux in $HISTORY_DIR"
			shift ;;
		--conda-env) need_value "$1" "$#"; CONDA_ENV="$2"; shift ;;
		--timeout)   need_value "$1" "$#"; TIMEOUT="$2"; shift ;;
		--user-rc)   USER_RC=1 ;;
		--attach)    ATTACH=1 ;;
		--keep)      KEEP=1 ;;
		-h|--help)   usage; exit 0 ;;
		*)           usage >&2; exit 2 ;;
	esac
	shift
done

case "$TIMEOUT" in ''|*[!0-9]*) die "--timeout must be a number" ;; esac
[ -z "$CONDA_ENV" ] || [ "$USER_RC" -eq 1 ] || die "--conda-env only makes sense with --user-rc"
[ "$ATTACH" -eq 0 ] || [ -t 0 ] || die "--attach needs a terminal"
command -v tmux >/dev/null 2>&1 || die "tmux not found"

# --- sandbox -----------------------------------------------------------------

# Directly under /tmp: unix socket paths are limited to about 100 characters.
SANDBOX="$(mktemp -d /tmp/resurrect-test.XXXXXX)" || die "cannot create a temp directory"
TAG="${SANDBOX##*.}"
SOCKET="$SANDBOX/test.sock"
DRIVER_SOCKET="$SANDBOX/driver.sock"
SAVE_DIR="$SANDBOX/home/.local/share/tmux/resurrect"

# Every tmux call goes through here. TMUX is dropped so a run started inside
# your real session can't reach it, and TMUX_TMPDIR means that even a bare
# `tmux` from a script that lost $TMUX ends up in the sandbox. CHERE_INVOKING
# stops MSYS2's /etc/profile from changing to $HOME in every new pane.
sandboxed() {
	env -u TMUX -u TMUX_PANE -u HISTFILE -u PROMPT_COMMAND -u BASH_ENV \
		-u CONDA_DEFAULT_ENV -u CONDA_PREFIX -u CONDA_SHLVL \
		HOME="$SANDBOX/home" \
		XDG_DATA_HOME="$SANDBOX/home/.local/share" \
		XDG_CONFIG_HOME="$SANDBOX/home/.config" \
		TMUX_TMPDIR="$SANDBOX" \
		SHELL="$BASH" \
		CHERE_INVOKING=1 \
		"$@"
}
t()      { sandboxed tmux -S "$SOCKET" -f "$SANDBOX/tmux.conf" "$@"; }
driver() { sandboxed tmux -S "$DRIVER_SOCKET" -f /dev/null "$@"; }

# Only the servers started here carry the sandbox in their environment.
is_test_server() {
	[ "$("$1" show-environment -g TMUX_TMPDIR 2>/dev/null)" = "TMUX_TMPDIR=$SANDBOX" ]
}

# The only place that stops a server ($1 is t or driver). Closing the test must
# never take down the live server, so ask who is on the other end first.
stop_server() {
	"$1" list-sessions >/dev/null 2>&1 || return 0
	if is_test_server "$1"; then
		"$1" kill-server 2>/dev/null
		return 0
	elif "$1" list-sessions >/dev/null 2>&1; then   # it may have exited just now
		echo "WARNING: the server on the test socket is not the test server, leaving it alone" >&2
		return 1
	fi
}

# kill-server can leave the process behind on MSYS2. That matters: a leftover
# server makes tmux-continuum in your real one think that another server has
# precedence, and it then neither autosaves nor restores. Only reported, not
# killed by process id: an id may have been reused by something else.
SERVER_PIDS=()
stop_servers() {
	local pid leftover=0
	# The driver first: it exits by itself once its client loses the test server.
	stop_server driver || leftover=1
	stop_server t || leftover=1
	for pid in ${SERVER_PIDS[@]+"${SERVER_PIDS[@]}"}; do
		wait_for process_gone "$pid" && continue
		echo "WARNING: test server process $pid seems to be still running" >&2
		leftover=1
	done
	SERVER_PIDS=()
	return "$leftover"
}

cleanup() {
	trap - EXIT
	TIMEOUT=10
	stop_servers
	if [ "$KEEP" -eq 1 ]; then
		echo "kept $SANDBOX"
	else
		# Shells that are still shutting down can write their history late.
		rm -rf "$SANDBOX" 2>/dev/null || { sleep 1; rm -rf "$SANDBOX"; }
	fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# --- your real setup, only ever read -----------------------------------------

# Plain `tmux`, as your own shell would run it. The timeout is for MSYS2, where
# a stale server can make a client hang forever.
real_tmux() { timeout 15 tmux "$@" 2>/dev/null; }

rc_fingerprint() {
	cksum "$REAL_HOME/.bashrc" "$REAL_HOME/.bash_profile" 2>/dev/null
}

real_panes() {
	real_tmux list-panes -a -F '#{pid} #{pane_id} #{pane_pid}' | sort
}

# Every test command and directory contains the sandbox's random name.
traces_in_real_files() {
	local data="${XDG_DATA_HOME:-$REAL_HOME/.local/share}/tmux" custom
	custom="$(real_tmux show-option -gqv @resurrect-dir | sed "s,\$HOME,$REAL_HOME,g; s,\$HOSTNAME,$(hostname),g; s,~,$REAL_HOME,g")"
	grep -rlF "$TAG" "$REAL_HOME/.bashrc" "$REAL_HOME/.bash_profile" "$REAL_HOME/.bash_history" \
		"$REAL_HOME/.tmux/resurrect" "$data" ${custom:+"$custom"} 2>/dev/null
}

# --- sandbox files -----------------------------------------------------------

write_sandbox_files() {
	mkdir -p "$SANDBOX"/{home,out,dirs/{editor,server,logs,notes}}
	seq 1 200 > "$SANDBOX/dirs/logs/big.log"

	# tmux starts login shells, which read .bash_profile.
	echo '. "$HOME/.bashrc"' > "$SANDBOX/home/.bash_profile"

	if [ "$USER_RC" -eq 1 ]; then
		cat > "$SANDBOX/home/.bashrc" <<-RC
			__sandbox_home="\$HOME"
			HOME="$REAL_HOME"
			[ -f "\$HOME/.bashrc" ] && . "\$HOME/.bashrc"
			HOME="\$__sandbox_home"
			# A framework that locks HISTFILE (bash-it) would send the test's
			# commands to your real history, so record none at all then.
			if ( HISTFILE=x ) 2>/dev/null; then
				HISTFILE="\$HOME/.bash_history"
				history -c
			else
				set +o history
				touch "$SANDBOX/histfile-locked"
			fi
		RC
	else
		cat > "$SANDBOX/home/.bashrc" <<-'RC'
			PS1='[${CONDA_DEFAULT_ENV:-no env}] \W \$ '
			# Stand-in for conda: only the part the plugin relies on.
			# >>> conda initialize >>>
			conda() {
				case "$1" in
					activate)   export CONDA_DEFAULT_ENV="${2:-base}" ;;
					deactivate) unset CONDA_DEFAULT_ENV ;;
				esac
			}
			# <<< conda initialize <<<
		RC
	fi

	cat > "$SANDBOX/tmux.conf" <<-CONF
		set -g default-terminal "screen"
		set -g base-index 0
		setw -g pane-base-index 0
		set -g history-limit 5000
		set -g status-style "bg=red,fg=white"
		set -g status-right "SANDBOX"
	CONF
}

# --- waiting -----------------------------------------------------------------

# Polls instead of sleeping a fixed time: MSYS2 can be many times slower.
wait_for() {
	local deadline=$((SECONDS + TIMEOUT))
	until "$@"; do
		[ "$SECONDS" -lt "$deadline" ] || return 1
		sleep 0.2
	done
}

client_attached() { [ -n "$(t list-clients 2>/dev/null)" ]; }
process_gone()    { ! kill -0 "$1" 2>/dev/null; }
server_gone()     { ! t list-sessions >/dev/null 2>&1; }
pane_runs()       { [ "$(t display-message -p -t "$1" '#{pane_current_command}' 2>/dev/null)" = "$2" ]; }

# Runs a command line in a pane and waits until the shell has finished it.
# Goes through a file so the line stays short, and starts with a space so that
# `ignorespace` can keep it out of the history under test.
RUN_COUNT=0
run_hidden() {
	local pane="$1" script
	RUN_COUNT=$((RUN_COUNT + 1))
	script="$SANDBOX/out/cmd$RUN_COUNT"
	printf '%s\n' "$2" "touch '$script.done'" > "$script"
	t send-keys -t "$pane" " . $script" Enter
	wait_for test -e "$script.done" || die "pane $pane did not respond within ${TIMEOUT}s"
}

# Types a command as a user would, so it is recorded in the pane's history.
type_in() {
	t send-keys -t "$1" "$2" Enter
}

# --- steps -------------------------------------------------------------------

# Stops before any plugin runs if the test server is not separate after all, for
# example because a system-wide profile resets $HOME.
check_isolation() {
	local probe="$SANDBOX/out/probe" expected
	rm -f "$probe".*
	expected="$SANDBOX/home $SOCKET"
	# What the plugins' scripts see ...
	t run-shell "echo \"\$HOME \$(tmux display-message -p '#{socket_path}')\" > '$probe.server'"
	# ... and what the shells in the panes see.
	run_hidden 0:0.0 "echo \"\$HOME \$(tmux display-message -p '#{socket_path}')\" > '$probe.pane'
		case \"\$(set -o | grep '^history')\" in *on*) echo \"\${HISTFILE:-}\" ;; esac > '$probe.history'"
	[ "$(cat "$probe.server")" = "$expected" ] || die "not isolated, nothing was run. Plugin scripts would use: $(cat "$probe.server")"
	[ "$(cat "$probe.pane")" = "$expected" ] || die "not isolated, nothing was run. Panes would use: $(cat "$probe.pane")"
	case "$(cat "$probe.history")" in
		""|"$SANDBOX"/*) ;;
		*) die "not isolated, nothing was run. Panes would write history to: $(cat "$probe.history")" ;;
	esac
}

# Runs a plugin's entrypoint and reports anything that went wrong. TPM throws
# that output away, so a script without its executable bit fails silently there.
load_plugin() {
	local file="$1" log="$SANDBOX/out/load"
	# Always succeeds as far as tmux is concerned: it shows a failed run-shell
	# in the active pane, which would then swallow the keys sent to it.
	t run-shell "'$file' > '$log' 2>&1 || echo \"exit status \$?\" >> '$log'"
	if [ -s "$log" ]; then
		fail "$(basename "$file") loads without errors" "$(cat "$log")"
	fi
}

append_hook() {
	local existing
	existing="$(t show-option -gqv "$1")"
	t set-option -g "$1" "${existing:+$existing ; }$2"
}

start_server() {
	! t list-sessions >/dev/null 2>&1 || die "a server is already running on the test socket"
	t new-session -d -s 0 -x 160 -y 45 -c "$SANDBOX/dirs" || die "cannot start the test server"
	is_test_server t || die "not isolated: reached a server that this script did not start"
	SERVER_PIDS+=("$(t display-message -p '#{pid}')")
	check_isolation
	load_plugin "$PLUGIN_DIR/resurrect.tmux"
	[ -z "$HISTORY_DIR" ] || load_plugin "$HISTORY_DIR/resurrect-history.tmux"
	# Added last, so they run after any hook the plugins registered.
	append_hook @resurrect-hook-post-save-all "touch '$SANDBOX/saved'"
	append_hook @resurrect-hook-post-restore-all "touch '$SANDBOX/restored'"
	attach_driver 0
}

attach_driver() {
	stop_server driver || die "cannot stop the driver"
	driver new-session -d -x 160 -y 46 "env -u TMUX tmux -S '$SOCKET' attach -t $1" || die "cannot start the driver"
	SERVER_PIDS+=("$(driver display-message -p '#{pid}')")
	wait_for client_attached || die "no client attached to the test server"
}

press() {
	driver send-keys C-b "$1"
}

# pane | directory | conda env | marker command recorded in its history
PANES=(
	"work:0.0|editor|alpha|echo marker-$TAG-editor"
	"work:0.1|server|beta|echo marker-$TAG-server"
	"notes:0.0|notes||echo marker-$TAG-notes"
)

populate() {
	# Not in session 0: its shell started before the plugins edited .bashrc.
	t new-session -d -s work -x 160 -y 45 -c "$SANDBOX/dirs/editor"
	t split-window -h -t work:0 -c "$SANDBOX/dirs/server"
	t new-window -d -t work:1 -n logs -c "$SANDBOX/dirs/logs"
	t new-session -d -s notes -x 160 -y 45 -c "$SANDBOX/dirs/notes"
	t kill-session -t 0
	attach_driver work

	local entry pane dir conda_env marker
	for entry in "${PANES[@]}"; do
		IFS='|' read -r pane dir conda_env marker <<< "$entry"
		run_hidden "$pane" ":"   # wait for the first prompt
		[ -z "$conda_env" ] || type_in "$pane" "conda activate $conda_env"
		type_in "$pane" "$marker"
		run_hidden "$pane" ":"
	done
	# One more prompt each, so per-prompt hooks have seen the last command.
	for entry in "${PANES[@]}"; do
		run_hidden "${entry%%|*}" ":"
	done

	run_hidden work:1.0 ":"
	type_in work:1.0 "less big.log"
	wait_for pane_runs work:1.0 less || die "less did not start"
}

# --- checks ------------------------------------------------------------------

FAILED=0
pass() { echo "  ok    $1"; }
skip() { echo "  skip  $1 ($2)"; }
fail() { echo "  FAIL  $1"; shift; printf '%s\n' "$@" | sed 's/^/          /'; FAILED=1; }

check_equal() {
	if [ "$2" = "$3" ]; then
		pass "$1"
	else
		fail "$1" "expected: ${2:-(empty)}" "got:      ${3:-(empty)}"
	fi
}

layout() {
	t list-panes -a -F '#{session_name}:#{window_index}.#{pane_index} #{window_name} #{window_layout}' |
		sed -E 's/ [0-9a-f]{4},/ /; s/,[0-9]+([]},[]|$)/\1/g' | sort
}

pane_list() {
	t list-panes -a -F '#{session_name}:#{window_index}.#{pane_index}' | sort
}

check_history() {
	local pane="$1" marker="$2" file="$3" other foreign=""
	if [ -z "$HISTORY_DIR" ]; then
		skip "$pane history" "run with --history DIR"
		return
	elif [ -e "$SANDBOX/histfile-locked" ]; then
		skip "$pane history" "your .bashrc makes HISTFILE read-only"
		return
	fi
	for other in "${PANES[@]}"; do
		other="${other##*|}"
		[ "$other" = "$marker" ] || ! grep -qF "$other" "$file" || foreign="$other"
	done
	if ! grep -qF "$marker" "$file"; then
		fail "$pane history" "missing: $marker"
	elif [ -n "$foreign" ]; then
		fail "$pane history" "contains another pane's command: $foreign"
	else
		pass "$pane history"
	fi
}

check_panes() {
	local entry pane dir conda_env marker out
	for entry in "${PANES[@]}"; do
		IFS='|' read -r pane dir conda_env marker <<< "$entry"
		if ! t display-message -p -t "$pane" >/dev/null 2>&1; then
			fail "$pane exists"
			continue
		fi
		out="$SANDBOX/out/${pane//[:.]/-}"
		run_hidden "$pane" "pwd > '$out.dir'; echo \"\${CONDA_DEFAULT_ENV:-}\" > '$out.env'; history > '$out.hist'"
		check_equal "$pane directory" "$SANDBOX/dirs/$dir" "$(cat "$out.dir")"
		if [ -n "$conda_env" ]; then
			check_equal "$pane conda env" "$conda_env" "$(cat "$out.env")"
		fi
		check_history "$pane" "$marker" "$out.hist"
	done
}

check_program() {
	if ! ps -ao "ppid args" >/dev/null 2>&1; then
		skip "work:1.0 runs less again" "this system's ps has no -o, so resurrect cannot save programs"
	elif wait_for pane_runs work:1.0 less; then
		pass "work:1.0 runs less again"
	else
		fail "work:1.0 runs less again" "running: $(t display-message -p -t work:1.0 '#{pane_current_command}' 2>/dev/null)"
	fi
}

# --- main --------------------------------------------------------------------

if [ "$USER_RC" -eq 1 ]; then
	# Without a name to use, the panes are left in whatever env .bashrc sets.
	PANES[0]="work:0.0|editor|$CONDA_ENV|echo marker-$TAG-editor"
	PANES[1]="work:0.1|server||echo marker-$TAG-server"
fi

real_tmux list-sessions >/dev/null
[ "$?" -ne 124 ] || die "your real tmux does not respond, so it could not be checked for damage afterwards"
rc_before="$(rc_fingerprint)"
real_panes_before="$(real_panes)"
write_sandbox_files

echo "$(tmux -V) on $(uname -s), sandbox $SANDBOX"
echo "1. start a server and open 4 panes in 2 sessions"
start_server
populate
panes_before="$(pane_list)"
layout_before="$(layout)"

echo "2. save (C-b C-s)"
press C-s
wait_for test -e "$SANDBOX/saved" || die "the save did not finish within ${TIMEOUT}s"
[ -e "$SAVE_DIR/last" ] || die "no save file in $SAVE_DIR"

echo "3. kill the server"
stop_server t || die "the test server cannot be stopped safely"
wait_for server_gone || die "the test server did not stop"

echo "4. start an empty server and restore (C-b C-r)"
start_server
press C-r
wait_for test -e "$SANDBOX/restored" || die "the restore did not finish within ${TIMEOUT}s"

echo "5. compare"
check_equal "all panes are back" "$panes_before" "$(pane_list)"
check_equal "window names and layout" "$layout_before" "$(layout)"
check_panes
check_program

if [ "$ATTACH" -eq 1 ]; then
	stop_server driver
	t attach
fi

echo "6. check that nothing reached your real setup"
if stop_servers; then pass "test servers are gone"; else fail "test servers are gone"; fi
check_equal "real .bashrc and .bash_profile unchanged" "$rc_before" "$(rc_fingerprint)"
check_equal "no trace in real save files or history" "" "$(traces_in_real_files)"
if [ -z "$real_panes_before" ]; then
	skip "real tmux server untouched" "none was running"
else
	# Panes you opened meanwhile are fine; one that is gone is reported.
	check_equal "real tmux server and all its panes still running" "" \
		"$(comm -23 <(echo "$real_panes_before") <(real_panes))"
fi

if [ "$FAILED" -eq 0 ]; then
	echo "passed"
else
	echo "failed"
fi
exit "$FAILED"
