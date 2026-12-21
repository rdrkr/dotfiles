-- rex-attach-window.lua - opens a new Rex app window on an existing or a new session.
--
-- Usage: rex do rex-attach-window.lua --args '{"client_id": "...", "session_id": "..."}'
--   client_id   the Rex app to open the window in
--   session_id  the session the new window shows; a new one when left out
--
-- Run by cmd+n (window_attach_or_new in ~/.config/rex/init.lua). It runs as a
-- script, apart from the action, because the app answers an action's requests
-- only after the action returns, and the steps below must happen in order with
-- a pause between.
--
-- A new window starts on the session of the window in use (since Rex 1.0.1),
-- so it is then switched to the target session or to a new one.

local client_id = rex.args.client_id
local target = rex.args.session_id
if not client_id then rex.stop(2) end

--- Asks the app to perform one of its actions and waits for its answer.
--- @param action string the app's action
--- @param args table|nil the action's arguments
--- @return table|nil result, string|nil error
local function perform(action, args)
  return rex.call("client.perform", { client_id = client_id, action = action, args = args })
end

-- Without a new window, the next step would replace the session in the old one.
local _, err = perform("client.window.new")
if err then rex.stop(1) end
-- The app answers before the new window can take a session switch.
rex.sleep(0.5)
if target then
  perform("session.select", { session_id = target })
else
  perform("session.new")
end
