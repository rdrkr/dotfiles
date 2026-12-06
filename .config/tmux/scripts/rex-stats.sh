#!/bin/sh
# rex-stats.sh - streams one macOS system figure for the Rex status bar
# (.config/tmux/rex.conf), one line per sample; tmux shows the latest line.
#
# Usage: rex-stats.sh cpu|mem
#   cpu  CPU usage (user + sys), every 5 seconds
#   mem  memory free, every 10 seconds
#
# One long-running job rather than a command per refresh: tmux shows a "not
# ready" text in the bar while a job has no output yet. The streams end by
# themselves (SIGPIPE) once tmux is gone.

case "$1" in
  cpu) exec /usr/bin/top -l 0 -s 5 -n 0 |
    /usr/bin/awk '/^CPU usage:/ { printf "%.0f%%\n", $3 + $5; fflush() }' ;;
  mem) while /usr/bin/memory_pressure | /usr/bin/awk '/percentage/ { print $5 }'; do sleep 10; done ;;
  *) echo "usage: ${0##*/} cpu|mem" >&2; exit 2 ;;
esac
