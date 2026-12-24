#!/bin/sh
# rex-stats.sh - streams one macOS or Linux (WSL) system figure for the Rex status bar
# (.config/tmux/rex.conf), one line per sample; tmux shows the latest line.
#
# Usage: rex-stats.sh cpu|mem
#   cpu  CPU usage (user + sys), every 5 seconds
#   mem  memory free, every 10 seconds
#
# One long-running job rather than a command per refresh: tmux shows a "not
# ready" text in the bar while a job has no output yet. The streams end by
# themselves (SIGPIPE) once tmux is gone.

case "$(uname -s) $1" in
  "Darwin cpu") exec /usr/bin/top -l 0 -s 5 -n 0 |
    /usr/bin/awk '/^CPU usage:/ { printf "%.0f%%\n", $3 + $5; fflush() }' ;;
  "Darwin mem") while /usr/bin/memory_pressure | /usr/bin/awk '/percentage/ { print $5 }'; do sleep 10; done ;;
  "Linux cpu") while head -n 1 /proc/stat; do sleep 5; done |
    awk '{ total = 0; for (i = 2; i <= 9; i++) total += $i; idle = $5 + $6
           printf "%.0f%%\n", 100 * (1 - (idle - last_idle) / (total - last_total)); fflush()
           last_idle = idle; last_total = total }' ;;
  "Linux mem") while awk '/^MemTotal/ { total = $2 } /^MemAvailable/ { printf "%.0f%%\n", 100 * $2 / total }' /proc/meminfo
    do sleep 10; done ;;
  *) echo "usage: ${0##*/} cpu|mem" >&2; exit 2 ;;
esac
