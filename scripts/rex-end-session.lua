-- rex-end-session.lua - ends a Rex session once its last pane is gone.
--
-- Usage: rex do rex-end-session.lua session_id=...
--   session_id  the session to end
--
-- Started by Stop-RexEmptySession in profile.ps1 as a shell exits. Gives up
-- after 10 seconds, leaving a session that still has panes alone.

local session_id = rex.args.session_id
if not session_id or not rex.call("session.attach", { session_id = session_id }) then rex.stop(0) end

for _ = 1, 100 do
  local list = rex.call("session.list_blocks", { session_id = session_id })
  if not list then rex.stop(0) end
  if #(list.blocks or {}) == 0 then
    rex.call("session.destroy", { session_id = session_id })
    rex.stop(0)
  end
  rex.sleep(0.1)
end
