#!/bin/bash
# Installs Homebridge as ~/Applications/Homebridge.app, run by the LaunchAgent com.homebridge.hub
# in the GUI login session, with camera and microphone access granted to the app itself.
#
# The bundle is replaced only when its built content differs from the installed one: its ad-hoc
# signature is what macOS keys the camera and microphone grants on, so an unneeded rebuild would
# bring the permission prompts back. Re-running it with nothing changed does nothing.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
label=com.homebridge.hub
app="${HOME}/Applications/Homebridge.app"
agent="${HOME}/Library/LaunchAgents/${label}.plist"
domain="gui/$(id -u)"

build="$(mktemp -d)"
trap 'rm -rf "$build"' EXIT

##
# Builds the app bundle (launcher binary and Info.plist, signed ad-hoc) into the given path.
# $1: path of the .app bundle to create
##
build_app() {
  local out="$1"
  mkdir -p "${out}/Contents/MacOS"
  clang -O2 -Wall -Wextra -o "${out}/Contents/MacOS/Homebridge" "${here}/launcher.c"
  cat > "${out}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDisplayName</key><string>Homebridge</string>
  <key>CFBundleExecutable</key><string>Homebridge</string>
  <key>CFBundleIdentifier</key><string>${label}</string>
  <key>CFBundleName</key><string>Homebridge</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>2.0</string>
  <key>CFBundleVersion</key><string>2.0</string>
  <key>LSBackgroundOnly</key><true/>
  <key>NSCameraUsageDescription</key><string>Homebridge streams the Logitech C920 to HomeKit.</string>
  <key>NSMicrophoneUsageDescription</key><string>Homebridge streams audio from the Logitech C920 to HomeKit.</string>
</dict>
</plist>
PLIST
  codesign --force --sign - --identifier "$label" "$out"
}

##
# Writes the LaunchAgent plist that keeps the app's launcher running run.sh.
# $1: path of the plist file to write
##
write_agent() {
  cat > "$1" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>${label}</string>
  <key>ProgramArguments</key>
  <array>
    <string>${app}/Contents/MacOS/Homebridge</string>
    <string>${here}/run.sh</string>
  </array>
  <key>WorkingDirectory</key><string>${HOME}/.homebridge</string>
  <key>StandardOutPath</key><string>${HOME}/.homebridge/homebridge.log</string>
  <key>StandardErrorPath</key><string>${HOME}/.homebridge/homebridge.log</string>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
</dict>
</plist>
PLIST
}

changed=0

build_app "${build}/Homebridge.app"
if ! cmp -s "${build}/Homebridge.app/Contents/MacOS/Homebridge" "${app}/Contents/MacOS/Homebridge" 2>/dev/null ||
  ! cmp -s "${build}/Homebridge.app/Contents/Info.plist" "${app}/Contents/Info.plist" 2>/dev/null; then
  mkdir -p "$(dirname "$app")"
  rm -rf "$app"
  mv "${build}/Homebridge.app" "$app"
  echo "Installed ${app} - approve the camera and microphone prompts for Homebridge once."
  changed=1
fi

write_agent "${build}/agent.plist"
if ! cmp -s "${build}/agent.plist" "$agent"; then
  mkdir -p "$(dirname "$agent")"
  mv "${build}/agent.plist" "$agent"
  echo "Wrote ${agent}"
  changed=1
fi

if ! launchctl print "${domain}/${label}" &>/dev/null; then
  launchctl bootstrap "$domain" "$agent"
  echo "Started ${label}"
elif ((changed)); then
  launchctl bootout "${domain}/${label}" || true
  # bootout returns before the job is gone, and bootstrapping it meanwhile fails
  for _ in {1..20}; do launchctl print "${domain}/${label}" &>/dev/null || break; sleep 0.5; done
  launchctl bootstrap "$domain" "$agent"
  echo "Restarted ${label}"
else
  echo "Homebridge.app is up to date"
fi
