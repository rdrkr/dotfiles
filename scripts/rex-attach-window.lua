-- rex-attach-window.lua - opens a new Rex app window on an existing or a new session.
--
-- Usage: rex do rex-attach-window.lua --args '{"client_id": "...", "session_id": "..."}'
--   client_id   the Rex app to open the window in
--   session_id  the session the new window shows; a new one when left out
--   create_in   with no session_id: the directory to create the new session in, on
--               this machine; without it, the app creates the session, on the host
--               of the window in use
--   own_session true if the app's new windows start on a new session of their
--               own, and session actions only reach its first window (Windows)
--
-- Run by cmd+n (window_attach_or_new in ~/.config/rex/init.lua). It runs as a
-- script, apart from the action, because the app answers an action's requests
-- only after the action returns, and the steps below must happen in order with
-- a pause between.
--
-- A new window starts on the session of the window in use (since Rex 1.0.1),
-- so it is then switched to the target session or to a new one. With own_session,
-- the target's tabs move into the new window's session instead, still running.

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

--- Lists the server's sessions as session_id -> true.
--- @return table<string, boolean>
local function sessions()
  local ids = {}
  for _, session in ipairs((rex.call("session.list") or {}).sessions or {}) do
    ids[session.session_id] = true
  end
  return ids
end

--- Waits up to 10 seconds for a session that isn't in `known` and has a tab.
--- @param known table<string, boolean> session_id -> true
--- @return string|nil session_id, table|nil view
local function new_session(known)
  for _ = 1, 100 do
    for id in pairs(sessions()) do
      local attached = not known[id] and rex.call("session.attach", { session_id = id })
      if attached and #(attached.view.windows or {}) > 0 then return id, attached.view end
    end
    rex.sleep(0.1)
  end
end

--- Moves a session's tabs and label to the session of a new window, in place of
--- the tab that one started with, and ends the emptied session.
--- @param from string the session to move
--- @param to string the new window's session
--- @param initial table[] the tabs the new window's session started with
local function move_session(from, to, initial)
  local attached = rex.call("session.attach", { session_id = from })
  if not attached then return end
  -- Detached, so that the moved panes are left for the app to claim.
  rex.call("session.detach", { session_id = to })
  for _, window in ipairs(attached.view.windows or {}) do
    local _, err = rex.call("session.transfer_window", {
      session_id = from, window_id = window.window_id, to_session_id = to,
      focus = window.window_id == attached.view.active_window_id,
    })
    if err then return end
  end
  local label
  for _, session in ipairs((rex.call("session.list") or {}).sessions or {}) do
    if session.session_id == from then label = session.label end
  end
  rex.call("session.destroy", { session_id = from })
  rex.call("session.attach", { session_id = to })
  for _, window in ipairs(initial) do
    rex.call("session.close_window", { session_id = to, window_id = window.window_id })
  end
  if label then rex.call("session.set_label", { session_id = to, label = label }) end
end

if not target and rex.args.create_in then
  local created = rex.call("session.create", { initial_windows = { {
    layout = rex.layout.block{
      flavor = "com.superlogical.terminal.shell", options = { cwd = rex.args.create_in },
    },
  } } })
  target = created and created.session_id
end

local known = sessions()

-- Without a new window, the next step would replace the session in the old one.
local _, err = perform("client.window.new")
if err then rex.stop(1) end

if rex.args.own_session then
  if target then
    local id, view = new_session(known)
    if id then move_session(target, id, view.windows) end
  end
  rex.stop(0)
end

-- The app answers before the new window can take a session switch.
rex.sleep(0.5)
if target then
  perform("session.select", { session_id = target })
else
  perform("session.new")
end
