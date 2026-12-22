#!/bin/bash
# Runs the single Homebridge instance (all plugins, camera included) through hb-service in the
# user's GUI login session, the only context macOS grants camera access to. Started by
# Homebridge.app's launcher (see install-app.sh); it lives outside the app bundle so changing it
# does not change the app's signature and with it the camera and microphone grants.
export PATH=/opt/homebrew/opt/node@24/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin
export UIX_STORAGE_PATH="${HOME}/.homebridge"
export HOMEBRIDGE_CONFIG_UI_TERMINAL=1
cd "$UIX_STORAGE_PATH" || exit 1

# The webcam relay runs here because only this app's children have the camera grant.
relay_config="${HOME}/dotfiles/scripts/homebridge/mediamtx.yml"
(while true; do mediamtx "$relay_config"; sleep 5; done) &

exec node /opt/homebrew/lib/node_modules/homebridge-config-ui-x/dist/bin/hb-service.js \
  run -I -U "$UIX_STORAGE_PATH"
