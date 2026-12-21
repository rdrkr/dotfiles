-- Rex configuration, migrated from tmux (~/.config/tmux/tmux.conf) and
-- Ghostty (~/.config/ghostty/config).
--
-- Keys keep the meaning they had under Ghostty + tmux: Ghostty's own
-- shortcuts, then tmux's prefix (ctrl+a) bindings - tmux's defaults, the
-- ones tmux.conf adds, and those of its plugins - mapped to Rex actions.
-- Rex's default shortcuts (cmd+t, cmd+d, ...) stay as they are unless a
-- binding below takes the key.

------------------------------------------------------------------------------
-- tmux prefix, with the status bar's prefix indicator
------------------------------------------------------------------------------
--
-- ctrl+a (`set -g prefix ^A`) enters the exclusive key mode "tmux" for one
-- shortcut, instead of being a plain key sequence, so that the status bar
-- can show it: the user segment turns red while the prefix is pending and
-- green again after the next key, as tmux's status line did. Escape cancels.
-- Keys the mode doesn't bind do nothing, like unbound keys after tmux's prefix.

--- The terminal block type, for rex.block.call.
local terminal = "com.superlogical.terminal"

--- Runs a tmux command in the private tmux server that draws a pane's status
--- bar (~/.config/tmux/rex.conf). Waiting for it doesn't hold up keys: while an
--- action waits for a command, Rex keeps handling keys and other actions.
--- @param block_id string|nil the pane
--- @param ... string the tmux command and its arguments
--- @return string|nil output what tmux printed; nil when the pane has no such server
local function bar_tmux(block_id, ...)
  if not block_id then return nil end
  local result = rex.exec({ "/bin/sh", "-c",
    'PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"; s="rex-${1#block:}"; shift; exec tmux -L "$s" "$@"',
    "sh", block_id, ... }, { timeout = 2 })
  return result and result.ok and result.stdout or nil
end

--- Shows (`on`) or clears (`off`) the prefix indicator in a pane's status bar.
--- @param block_id string|nil the pane; nothing happens when it's unknown
--- @param state string "on" or "off"
local function indicate_prefix(block_id, state)
  bar_tmux(block_id, "set", "-g", "@prefix_pending", state == "on" and "1" or "0")
end

rex.mode("tmux", { exclusive = true })

--- ctrl+a: light the indicator and wait for one tmux key.
rex.action{
  name = "tmux_prefix",
  title = "tmux Prefix",
  description = "Wait for one tmux key, showing the prefix in the status bar.",
  category = "tmux",
  --- @param ctx table the action context; ctx.block_id is the focused pane
  run = function(ctx)
    indicate_prefix(ctx.block_id, "on")
    rex.client.queue("client.mode.enter", { name = "tmux", once = true })
  end,
}
rex.bind("ctrl+a", "tmux_prefix")

--- A key after ctrl+a: clear the indicator, then run that key's Rex action.
rex.action{
  name = "tmux_key",
  title = "tmux Key",
  description = "Run a tmux binding's Rex action and clear the prefix indicator.",
  category = "tmux",
  --- @param ctx table the action context; ctx.block_id is the focused pane
  --- @param args table `run`: the Rex action to perform, `with`: its arguments
  run = function(ctx, args)
    indicate_prefix(ctx.block_id, "off")
    if args.run then
      rex.client.queue(args.run, args.with or {})
    end
  end,
}

--- Binds `key` pressed after the tmux prefix to a Rex action.
--- @param key string the key after the prefix, in Rex key syntax
--- @param action string the Rex action to run
--- @param args table|nil the action's arguments
local function tmux(key, action, args)
  rex.bind("tmux/" .. key, "tmux_key", { run = action, with = args })
end

--- Escape cancels the prefix: only the indicator is cleared.
rex.bind("tmux/escape", "tmux_key", {})

------------------------------------------------------------------------------
-- Ghostty
------------------------------------------------------------------------------

--- shift+enter sends alt+enter (ESC CR) to the program in the pane,
--- as Ghostty's `keybind = shift+enter=text:\x1b\r` did.
rex.bind("shift+enter", "pane.send_key", { key = "alt+enter" })

--- cmd+alt+left/right switch tabs. Ghostty sent \e[1;11D / \e[1;11C, which
--- tmux bound to previous-window / next-window (user-keys User0 / User1).
--- (Rex's default for these keys is moving pane focus; prefix + arrows does
--- that, as in tmux.)
rex.bind("cmd+alt+left", "client.tab.previous")
rex.bind("cmd+alt+right", "client.tab.next")

--- ctrl+tab / ctrl+shift+tab switch tabs, as Ghostty + tmux did
--- (`bind -n C-Tab next-window`, `bind -n C-BTab previous-window`).
rex.bind("ctrl+tab", "client.tab.next")
rex.bind("ctrl+shift+tab", "client.tab.previous")

------------------------------------------------------------------------------
-- Windows and sessions, as with Ghostty + tmux
------------------------------------------------------------------------------
--
-- Each Ghostty window ran tmux, which attached to the oldest detached session
-- or started a new one (_tmux_attach_local in .zshrc). Here:
-- * cmd+n opens a window on the first session no window shows, or a new one.
-- * cmd+w closes the window; its session keeps running, ready for cmd+n.
-- * Exiting a session's last shell ends the session and closes its window
--   (_rex_close_window_on_last_exit in .zshrc).
--
-- Rex doesn't say which sessions a window shows. A session counts as not
-- shown when none of its panes was ever claimed by a client (no window
-- displayed it), or when cmd+w closed the window showing it. A window closed
-- some other way keeps its session counted as shown, so cmd+n starts a new
-- session rather than showing one session in two windows.

--- The rex command-line tool, which runs scripts/rex-attach-window.lua.
local rex_cli = os.getenv("HOME") .. "/Library/Application Support/com.superlogical.rex"
  .. "/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"

--- Opens a new window on an existing or a new session (see window_attach_or_new).
local attach_script = os.getenv("HOME") .. "/scripts/rex-attach-window.lua"

--- Sessions whose window cmd+w closed, as session_id -> true.
local detached = {}

--- Lists the sessions a client is attached to, as session_id -> true.
--- @param client_id string|nil the client
--- @return table<string, boolean>
local function attached_sessions(client_id)
  local set = {}
  local list = rex.call("client.list") or {}
  for _, client in ipairs(list.clients or {}) do
    if client.client_id == client_id then
      for _, id in ipairs(client.session_ids or {}) do set[id] = true end
    end
  end
  return set
end

--- Reports whether a session isn't shown in any window (see above) and
--- still has panes to show.
--- @param session_id string the session to check
--- @param keep_attached boolean whether the calling app was already attached
--- @return boolean
local function is_detached(session_id, keep_attached)
  -- session.view only answers for an attached session; attaching returns
  -- the same view. An action's calls act as the app, so detaching a session
  -- the app shows would release its panes and make it look detached.
  local attached = rex.call("session.attach", { session_id = session_id })
  if not keep_attached then
    rex.call("session.detach", { session_id = session_id })
  end
  local view = attached and attached.view
  if not view then return false end
  local panes = 0
  for _, window in ipairs(view.windows or {}) do
    for _, layer in ipairs(window.layers or {}) do
      for _, block in ipairs(layer.blocks or {}) do
        if block.owner and not detached[session_id] then return false end
        panes = panes + 1
      end
    end
  end
  -- An empty session (no panes left) is nothing to go back to.
  return panes > 0
end

--- Lists the ids of all sessions, in Rex's session order.
--- @return string[]
local function session_ids()
  local ids = {}
  local list = rex.call("session.list") or {}
  for _, session in ipairs(list.sessions or {}) do
    table.insert(ids, session.session_id)
  end
  return ids
end

--- Picks the Rex app to open a window in: the caller when it is an app
--- (cmd+n pressed in it), else the first app on this Mac (e.g. from the CLI).
--- @param caller string|nil the client that ran the action
--- @return string|nil client_id
local function app_client(caller)
  local list = rex.call("client.list") or {}
  local first
  for _, client in ipairs(list.clients or {}) do
    local local_app = client.info and client.info.kind == "app"
      and client.principal and client.principal.transport == "unix"
    if local_app then
      if client.client_id == caller then return caller end
      first = first or client.client_id
    end
  end
  return first
end

--- cmd+n: a new window on the first session no window shows, else a new
--- session in a new window. A shortcut recorded for cmd+n in Rex's settings
--- takes precedence over this binding.
rex.action{
  name = "window_attach_or_new",
  title = "New Window (Attach to Detached Session)",
  description = "Open a window on a session no window shows, or on a new session.",
  category = "Window",
  --- @param ctx table the action context; ctx.session_id is the current window's
  run = function(ctx)
    local attached = attached_sessions(ctx.client_id)
    local target
    for _, id in ipairs(session_ids()) do
      if id ~= ctx.session_id and is_detached(id, attached[id]) then
        target = id
        break
      end
    end
    if target then detached[target] = nil end

    -- The window is opened by a detached script (scripts/rex-attach-window.lua):
    -- the app answers this action's requests only after it returns, and queueing
    -- New Window and New Session from a key press opens two windows.
    rex.exec({ "/bin/sh", "-c", 'nohup "$0" do "$1" --args "$2" >/dev/null 2>&1 &',
      rex_cli, attach_script,
      rex.json.encode({ client_id = app_client(ctx.client_id), session_id = target }),
    })
  end,
}
rex.bind("cmd+n", "window_attach_or_new")

--- cmd+w: close the window, leaving its session for cmd+n to show again.
rex.action{
  name = "window_close_detach",
  title = "Close Window (Keep Session)",
  description = "Close the window; its session keeps running for cmd+n.",
  category = "Window",
  --- @param ctx table the action context; ctx.session_id is the window's session
  run = function(ctx)
    if ctx.session_id then detached[ctx.session_id] = true end
    rex.client.queue("client.window.close")
  end,
}
rex.bind("cmd+w", "window_close_detach")

--- cmd+shift+w does what cmd+w does by default: close the focused pane, else
--- the tab, else the window.
rex.bind("cmd+shift+w", "client.close")

--- Saves the focused pane's screen and scrollback to a text file and opens
--- it in the default app, like Ghostty's `write_scrollback_file:open`.
rex.action{
  name = "write_scrollback_file",
  title = "Open Scrollback in Editor",
  description = "Write the pane's screen and scrollback to a file and open it.",
  category = "Pane",
  --- @param ctx table the action context; ctx.block_id is the focused pane
  run = function(ctx)
    -- With the status bar, the scrollback is tmux's; Rex only has the screen.
    local text = bar_tmux(ctx.block_id, "capture-pane", "-p", "-J", "-S", "-")
      or rex.block.call(terminal, "format", {
        block_id = ctx.block_id, format = "text", trim = true,
      }).content
    rex.exec({ "/bin/sh", "-c",
      'f=$(mktemp -t rex-scrollback) && mv "$f" "$f.txt" && cat > "$f.txt" && open "$f.txt"',
    }, { stdin = text })
  end,
}
rex.bind("alt+shift+j", "write_scrollback_file")

------------------------------------------------------------------------------
-- tmux: prefix itself
------------------------------------------------------------------------------

--- prefix a sends a literal ctrl+a to the program (tmux-sensible's
--- `bind a send-prefix`), e.g. for the shell's beginning-of-line.
tmux("a", "pane.send_key", { key = "ctrl+a" })
--- prefix ctrl+a goes back to where focus was before (tmux-sensible's
--- `bind C-a last-window`; Rex's history covers tabs and panes).
tmux("ctrl+a", "client.navigate.back")

------------------------------------------------------------------------------
-- tmux: windows (Rex tabs)
------------------------------------------------------------------------------

tmux("c", "client.tab.new")                      -- new-window
tmux("n", "client.tab.next")                     -- next-window
tmux("ctrl+n", "client.tab.next")                -- tmux-sensible
tmux("ctrl+p", "client.tab.previous")            -- tmux-sensible
tmux("l", "client.navigate.back")                -- last-window
tmux(",", "client.tab.rename")                   -- rename-window
tmux("shift+7", "client.tab.close")              -- & kill-window
tmux("shift+1", "pane.move_to_new_tab")          -- ! break-pane
tmux("w", "session.switch")                      -- choose-tree

--- prefix 1-9 go to that tab (`set -g base-index 1`, so 1 is the first).
for i = 1, 9 do
  tmux(tostring(i), "client.tab.goto", { index = i })
end

------------------------------------------------------------------------------
-- tmux: panes
------------------------------------------------------------------------------

tmux("shift+5", "pane.split", { direction = "right" })   -- % split -h
tmux("shift+'", "pane.split", { direction = "down" })    -- " split -v
tmux("x", "pane.close")                                  -- kill-pane
tmux("z", "pane.zoom")                                   -- resize-pane -Z
tmux("o", "pane.focus_next")                             -- select-pane -t :.+
tmux(";", "client.navigate.back")                        -- last-pane
tmux("shift+[", "pane.move", { direction = "up" })       -- { swap-pane -U
tmux("shift+]", "pane.move", { direction = "down" })     -- } swap-pane -D
tmux("space", "client.palette.toggle")                   -- tmux-which-key menu
tmux("shift+=", "pane.balance")                          -- select-layout -E

--- prefix arrows move focus; ctrl+arrows resize by 1 and alt+arrows by 5,
--- as in tmux.
for _, dir in ipairs({ "left", "right", "up", "down" }) do
  tmux(dir, "pane.focus", { direction = dir })
  tmux("ctrl+" .. dir, "pane.resize", { direction = dir, amount = 1 })
  tmux("alt+" .. dir, "pane.resize", { direction = dir, amount = 5 })
end

------------------------------------------------------------------------------
-- tmux: sessions, copy mode, misc
------------------------------------------------------------------------------

tmux("s", "session.switch")                      -- choose-session
tmux("shift+4", "session.rename")                -- $ rename-session
tmux("shift+9", "session.previous")              -- ( switch-client -p
tmux("shift+0", "session.next")                  -- ) switch-client -n

--- prefix [ enters copy mode (vi keys, v selects, y yanks): tmux's in a pane
--- with the status bar, as the scrollback is there, else Rex's.
rex.action{
  name = "copy_mode",
  title = "Copy Mode",
  description = "Browse and copy the pane's scrollback with vi keys.",
  category = "tmux",
  --- @param ctx table the action context; ctx.block_id is the focused pane
  run = function(ctx)
    indicate_prefix(ctx.block_id, "off")
    if not bar_tmux(ctx.block_id, "copy-mode") then
      rex.client.queue("pane.copy_mode.enter")
    end
  end,
}
rex.bind("tmux/[", "copy_mode")

tmux("]", "pane.paste")                          -- paste-buffer
tmux("shift+/", "client.palette.toggle")         -- ? list-keys
tmux("shift+;", "client.palette.toggle")         -- : command-prompt
tmux("shift+r", "client.config.reload")          -- tmux-sensible: R reloads config

------------------------------------------------------------------------------
-- tmux plugins
------------------------------------------------------------------------------

tmux("p", "pane.new_floating")                   -- tmux-floax (prefix p)
tmux("shift+f", "pane.go_to")                    -- tmux-fzf (prefix F)
