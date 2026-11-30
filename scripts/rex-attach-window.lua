-- rex-attach-window.lua - opens a new Rex app window on an existing session.
--
-- Usage: rex do rex-attach-window.lua --args '{"client_id": "...", "session_id": "..."}'
--   client_id   the Rex app to open the window in
--   session_id  the session the new window shows
--
-- Run by cmd+n (window_attach_or_new in ~/.config/rex/init.lua) when a
-- session no window shows exists. It runs as a script, apart from the
-- action, because the app answers an action's requests only after the action
-- returns, and the steps below must happen in order with a pause between.
--
-- A new window always starts on a new session of its own, so the window is
-- switched to the target session, and the session it started on is removed.

local client_id = rex.args.client_id
local target = rex.args.session_id
if not client_id or not target then rex.stop(2) end

--- Lists the ids of all sessions as a set, session_id -> true.
--- @return table<string, boolean>
local function session_set()
  local set = {}
  local list = rex.call("session.list") or {}
  for _, session in ipairs(list.sessions or {}) do
    set[session.session_id] = true
  end
  return set
end

--- Asks the app to perform one of its actions and waits for its answer.
--- @param action string the app's action
--- @param args table|nil the action's arguments
--- @return table|nil result, string|nil error
local function perform(action, args)
  return rex.call("client.perform", { client_id = client_id, action = action, args = args })
end

local before = session_set()
perform("client.window.new")
-- The app answers before the new window can take a session switch.
rex.sleep(0.5)
perform("session.select", { session_id = target })

local created = {}
for id in pairs(session_set()) do
  if not before[id] then table.insert(created, id) end
end
if #created == 1 then
  -- Session methods only answer for a session this script is attached to.
  rex.call("session.attach", { session_id = created[1] })
  rex.call("session.destroy", { session_id = created[1] })
end
