#!/bin/sh
# rex-statusbar-prefix.sh - shows or clears the tmux-prefix indicator in the
# statusbar of one Rex pane: the session segment turns red while ctrl+a is
# pending, as tmux's status line did.
#
# Usage: rex-statusbar-prefix.sh PID on|off
#   PID     the pid of the pane's child process (Rex's `process` method,
#           .child.pid); statusbar is that process or one of its children
#   on|off  "on" sets the bar's `status` line to the running status, whose
#           template draws the session segment red; "off" sets it back
#
# Called from ~/.config/rex/init.lua. A pane without statusbar (started with
# REX_NO_STATUSBAR=1) is left alone. statusbar's own `update` only works from
# inside its session, so this rebuilds that session's environment
# (STATUSBAR_STATE, STATUSBAR_SESSION_ID) from its state file.

PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
pid="$1"
state="$2"
[ -n "$pid" ] || exit 0

# find_statusbar PID: prints PID if it is statusbar, else the pid of its
# statusbar child (Rex runs `login`, whose zsh execs statusbar).
find_statusbar() {
  if [ "$(basename "$(ps -o comm= -p "$1" 2>/dev/null)")" = "statusbar" ]; then
    echo "$1"
  else
    pgrep -P "$1" -x statusbar | head -n 1
  fi
}

sb_pid="$(find_statusbar "$pid")"
[ -n "$sb_pid" ] || exit 0

for sock in /tmp/statusbar-state-"$sb_pid"-*.sock; do
  [ -S "$sock" ] || exit 0
  state_file="${sock%.sock}"
done
session="$(awk '$1 == "session" { print $2; exit }' "$state_file")"

case "$state" in
  on) status=running ;;
  *) status=normal ;;
esac

STATUSBAR_STATE="$state_file" STATUSBAR_SESSION_ID="$session" \
  exec statusbar update status --status "$status"
