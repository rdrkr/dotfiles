#!/bin/bash
#
# Resident Deskflow-aware JankyBorders toggle (macOS side).
#
# The MacBook (Deskflow client) and the Dell (Deskflow server) each draw a
# border around their own focused window, so with both screens lit there is no
# single "this is where my keyboard goes" indicator. This script makes the Mac
# side follow Deskflow: the active-window border is shown only while Deskflow
# input is on this Mac, and made transparent while it is on the Dell (whose
# komorebi borders are toggled the same way by
# .config/komorebi/deskflow-focus-borders.ps1).
#
# Deskflow has no hooks, but the client logs `entering computer` /
# `leaving computer`, and its connects and disconnects.
# This script tails that log; Deskflow must have file logging on (Deskflow
# GUI -> Settings -> "Log to file", path below). Calling `borders` while the
# Homebrew service's instance is running updates that instance live.
#
# Started from AeroSpace's after-startup-command. Single-instance: a new run
# stops the previous one first, so running it again by hand is safe. It
# detaches itself (nohup, background) and returns at once, so closing the
# terminal it was started from does not stop it.
#
# Environment:
#   DESKFLOW_LOG  Deskflow client log file
#                 (default: ~/Library/Logs/Deskflow/deskflow.log)

# Re-launch detached from the terminal: a hang-up from closing it would
# otherwise stop the watcher and leave the border on for good.
if [[ -z "$DESKFLOW_FOCUS_BORDERS_DETACHED" ]]; then
  DESKFLOW_FOCUS_BORDERS_DETACHED=1 nohup "$0" "$@" >/dev/null 2>&1 &
  exit 0
fi

# Homebrew's bin may be missing when launched outside a login shell.
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"

LOG="${DESKFLOW_LOG:-$HOME/Library/Logs/Deskflow/deskflow.log}"

# Active-border colour when this Mac has input (same as bordersrc) and when it
# does not (fully transparent).
ON_COLOR=0xffebdbb2
OFF_COLOR=0x00000000

# Last state applied: "on", "off", or empty when not yet known.
state=""

# State the border should be in; differs from `state` while an update is pending.
wanted=on

# update_borders COLOR
#   Sets the running instance's active-border colour. With no instance up yet
#   (login, service restart) `borders` becomes a resident instance itself
#   instead of returning, which would block this script and leave a duplicate
#   drawing over the real one, so a call that lingers is killed and reported as
#   a failure.
update_borders() {
  local pid
  borders active_color="$1" >/dev/null 2>&1 &
  pid=$!
  for _ in {1..20}; do
    sleep 0.05
    kill -0 "$pid" 2>/dev/null || { wait "$pid"; return; }
  done
  kill "$pid" 2>/dev/null
  wait "$pid" 2>/dev/null
  return 1
}

# set_border STATE
#   Shows ("on") or hides ("off") the active-window border, skipping the
#   `borders` call when STATE is already in effect. A failed update leaves
#   `state` unchanged, so the main loop tries again.
set_border() {
  local color="$ON_COLOR"
  wanted="$1"
  [[ "$wanted" == "$state" ]] && return
  [[ "$wanted" == off ]] && color="$OFF_COLOR"
  update_borders "$color" && state="$wanted"
}

# stop_previous
#   Terminates earlier instances of this script (their EXIT traps stop their
#   tails as well). Detached instances are reparented to launchd (PPID 1), so
#   matching on that skips their process-substitution subshells. Found by
#   process rather than a pidfile, which a cleaned or differing TMPDIR (GUI
#   launch vs terminal) would lose, leaving two watchers fighting.
stop_previous() {
  local pid
  for pid in $(pgrep -P 1 -f deskflow-focus-borders.sh); do
    [[ "$pid" != "$$" ]] && kill "$pid" 2>/dev/null
  done
}

# cleanup
#   Stops the tail and restores the border when this instance exits.
cleanup() {
  [[ -n "$tail_pid" ]] && kill "$tail_pid" 2>/dev/null
  set_border on
}

stop_previous
trap cleanup EXIT
# No HUP: nohup ignores it, so the watcher outlives its terminal.
trap 'exit 0' TERM INT

# Input is local until Deskflow says otherwise (e.g. Mac used on its own).
set_border on

# ensure_log_dir
#   Recreates the log file's directory if it is missing. Deskflow reopens the
#   log on every write and silently drops lines when the directory is gone
#   (e.g. after a ~/Library/Logs cleanup), which would leave this watcher
#   blind and the border stuck on.
ensure_log_dir() {
  [[ -d "${LOG%/*}" ]] || mkdir -p "${LOG%/*}"
}

ensure_log_dir

# tail -F follows the file by name, so it waits for the log to appear and
# survives Deskflow rotating it. -n 0: only react to switches from now on.
exec 3< <(tail -F -n 0 "$LOG" 2>/dev/null)
tail_pid=$!

# connected
#   Succeeds when the Deskflow client process holds an established TCP
#   connection (to the server), i.e. the Dell can still own the input.
connected() {
  lsof -nP -a -c deskflow-core -iTCP -sTCP:ESTABLISHED >/dev/null 2>&1
}

# Seconds between connection checks while the border is hidden.
WATCHDOG_INTERVAL=5

while true; do
  if read -r -t "$WATCHDOG_INTERVAL" line <&3; then
    case "$line" in
      # Only a clean disconnect logs "disconnected from server"; a server that
      # vanishes (Dell asleep, network drop, keep-alive timeout) logs
      # "server is dead" and then "failed to connect to server: ..." retries.
      *"disconnected from server"* | *"entering computer"* | \
        *"stopped client"* | *"server is dead"* | *"failed to connect to server"*)
        set_border on ;;
      # A client can never hold the cursor at the moment it connects, so input
      # is on the Dell then. Deskflow 1.27 logs "connected to server" only at
      # debug level; "connected to secure socket" is its INFO-level equivalent.
      *"leaving computer"* | *"connected to server"* | \
        *"connected to secure socket"*)
        set_border off ;;
    esac
  elif kill -0 "$tail_pid" 2>/dev/null; then
    # Timed out with no log line (macOS /bin/bash 3.2 returns 1 on a read
    # timeout, same as EOF, so a live tail is what tells them apart).
    # Watchdog for drops that leave nothing in the log (Mac slept, Deskflow
    # quit, log rotated mid-event): if the border is hidden but there is no
    # live connection, input must be local.
    ensure_log_dir
    [[ "$wanted" == off ]] && ! connected && wanted=on
    set_border "$wanted"
  else
    break # tail ended
  fi
done
