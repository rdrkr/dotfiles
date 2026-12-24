-- Rex configuration for macOS and Windows, migrated from tmux
-- (~/.config/tmux/tmux.conf), Ghostty (~/.config/ghostty/config) and Windows
-- Terminal (.config/windows-terminal/settings.json). On Windows, %AppData%\rex
-- is a junction to this folder (Link-RexConfig in install.ps1).
--
-- Keys keep the meaning they had under Ghostty + tmux: Ghostty's own
-- shortcuts, then tmux's prefix (ctrl+a) bindings - tmux's defaults, the
-- ones tmux.conf adds, and those of its plugins - mapped to Rex actions.
-- Rex's default shortcuts (cmd+t, cmd+d, ...) stay as they are unless a
-- binding below takes the key.

------------------------------------------------------------------------------
-- Platform
------------------------------------------------------------------------------

--- The terminal block type, for rex.block.call.
local terminal = "com.superlogical.terminal"

--- What differs between the systems, as one record per system:
---   mod        the modifier of app shortcuts. On Windows, AutoHotkey turns
---              Win+key into Ctrl+key (.config/komorebi/komorebic-hotkeys.ahk)
---   home       the home directory
---   cli        the rex command-line tool, which runs scripts/rex-attach-window.lua
---   transport  how an app on this machine connects to the server
---   last_directory  the file a new session's first shell takes its directory from
---              (Set-RexStartDirectory in profile.ps1); nil where Rex itself uses the
---              directory of the pane in use
---   queues     whether the app performs what an action queues in the window whose
---              key ran it. Rex for Windows does so in its first window, so there
---              keys that act on a window are bound straight to Rex's own actions
---   prefix_helper  where Rex can't show by itself that the prefix is pending: `script`,
---              the AutoHotkey script that does, and `menu`, the file it reads the keys from
---   bar        returns the command line that runs a command (a list) in the
---              private tmux or psmux server named `server`, of the pane `block_id`
---   launch     starts a command (a list) that outlives the action running it
---   close_window  closes the window whose key ran the action
---   open_text  writes text to a new .txt file and opens it in the default app
---   shortcuts  bindings only this system has: { key, action, args? }
local platforms = {
  macos = function()
    local home = os.getenv("HOME")
    return {
      mod = "cmd",
      home = home,
      cli = home .. "/Library/Application Support/com.superlogical.rex"
        .. "/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
      transport = "unix",
      queues = true,
      bar = function(server, command)
        return { "/bin/sh", "-c",
          'PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"; exec tmux -L "$@"',
          "sh", server, unpack(command) }
      end,
      launch = function(command)
        rex.exec({ "/bin/sh", "-c", 'nohup "$@" >/dev/null 2>&1 &', "sh", unpack(command) })
      end,
      close_window = function() rex.client.queue("client.window.close") end,
      open_text = function(text)
        rex.exec({ "/bin/sh", "-c",
          'f=$(mktemp -t rex-scrollback) && mv "$f" "$f.txt" && cat > "$f.txt" && open "$f.txt"',
        }, { stdin = text })
      end,
      shortcuts = {
        -- Ghostty sent \e[1;11D / \e[1;11C for these, which tmux bound to
        -- previous-window / next-window (user-keys User0 / User1). Rex's default
        -- is moving pane focus; prefix + arrows does that, as in tmux.
        { "cmd+alt+left", "client.tab.previous" },
        { "cmd+alt+right", "client.tab.next" },
      },
    }
  end,
  windows = function()
    local launch = function(command)
      rex.exec.start(command, { detach = true, stdout = false, stderr = false })
    end
    local autohotkey = os.getenv("LOCALAPPDATA") .. "\\Programs\\AutoHotkey\\v2\\AutoHotkey64.exe"
    return {
      mod = "ctrl",
      home = os.getenv("USERPROFILE"),
      cli = os.getenv("LOCALAPPDATA") .. "\\Superlogical\\Rex\\bin\\rex.exe",
      transport = "named_pipe",
      last_directory = os.getenv("LOCALAPPDATA") .. "\\rex-last-directory.txt",
      queues = false,
      prefix_helper = {
        script = { autohotkey, os.getenv("USERPROFILE") .. "\\dotfiles\\scripts\\rex-prefix.ahk" },
        menu = os.getenv("LOCALAPPDATA") .. "\\rex-tmux-keys.txt",
      },
      bar = function(server, command, block_id)
        local process = rex.block.call(terminal, "process", { block_id = block_id })
        if process and process.child and process.child.name == "wsl.exe" then
          return { "wsl.exe", "-e", "tmux", "-L", server, unpack(command) }
        end
        return { "psmux", "-L", server, unpack(command) }
      end,
      launch = launch,
      -- A queued Close Window would close the app's first window. The key was just
      -- pressed, so the right one is the active window.
      close_window = function()
        local _, err = rex.exec({ autohotkey, "/ErrorStdOut", "*" }, { stdin = 'if WinActive("ahk_exe rexapp.exe")\n\tWinClose("A")\n', timeout = 2 })
        if err then rex.log("error", "close_window: " .. err) end
      end,
      open_text = function(text)
        local path = ("%s\\rex-scrollback-%d.txt"):format(os.getenv("TEMP"), os.time())
        local file = assert(io.open(path, "wb"))
        file:write(text)
        file:close()
        launch({ "explorer.exe", path })
      end,
      -- Windows Terminal's keys. Win+Alt+Left/Right arrive as ctrl+(shift+)tab.
      shortcuts = {
        { "ctrl+c", "pane.copy" },
        { "ctrl+v", "pane.paste" },
        { "ctrl+shift+f", "client.find.open" },
        { "ctrl+t", "client.tab.new" },
        { "ctrl+k", "clear_pane" },
        { "alt+shift+d", "pane.split.auto" },
      },
    }
  end,
}

--- The record of the system this runs on.
local platform = platforms[package.config:sub(1, 1) == "\\" and "windows" or "macos"]()

------------------------------------------------------------------------------
-- tmux prefix, with the status bar's prefix indicator
------------------------------------------------------------------------------
--
-- ctrl+a (`set -g prefix ^A`) enters the exclusive key mode "tmux" for one
-- shortcut, instead of being a plain key sequence, so that the status bar
-- can show it: the user segment turns red while the prefix is pending and
-- green again after the next key, as tmux's status line did. Escape cancels.
-- Keys the mode doesn't bind do nothing, like unbound keys after tmux's prefix.
--
-- Without `platform.queues` it is a plain key sequence: the mode could only be
-- entered in the app's first window, and Rex for Windows doesn't list a mode's keys.
-- There, scripts/rex-prefix.ahk shows the indicator and the keys.

--- Runs a tmux command in the private tmux server that draws a pane's status
--- bar (~/.config/tmux/rex.conf; psmux with ~/.config/psmux/rex.conf on Windows).
--- Waiting for it doesn't hold up keys: while an action waits for a command, Rex
--- keeps handling keys and other actions.
--- @param block_id string|nil the pane
--- @param ... string the tmux command and its arguments
--- @return string|nil output what tmux printed; nil when the pane has no such server
local function bar_tmux(block_id, ...)
  if not block_id then return nil end
  local server = "rex-" .. block_id:gsub("^block:", "")
  local result = rex.exec(platform.bar(server, { ... }, block_id), { timeout = 2 })
  return result and result.ok and result.stdout or nil
end

--- Shows (`on`) or clears (`off`) the prefix indicator in a pane's status bar.
--- @param block_id string|nil the pane; nothing happens when it's unknown
--- @param state string "on" or "off"
local function indicate_prefix(block_id, state)
  bar_tmux(block_id, "set", "-g", "@prefix_pending", state == "on" and "1" or "0")
end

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
if platform.queues then
  rex.mode("tmux", { exclusive = true })
  rex.bind("ctrl+a", "tmux_prefix")
end

if platform.prefix_helper then
  --- The pane whose indicator is lit, or nil.
  local pending

  rex.action{
    name = "tmux_prefix_begin",
    title = "tmux Prefix Begin",
    description = "Light the prefix indicator (sent by rex-prefix.ahk before ctrl+a).",
    category = "tmux",
    --- @param ctx table the action context; ctx.block_id is the focused pane
    run = function(ctx)
      pending = ctx.block_id
      indicate_prefix(ctx.block_id, "on")
      -- a quick next key ends the prefix while the line above still runs
      if pending ~= ctx.block_id then indicate_prefix(ctx.block_id, "off") end
    end,
  }
  rex.bind("ctrl+f24", "tmux_prefix_begin")

  rex.action{
    name = "tmux_prefix_end",
    title = "tmux Prefix End",
    description = "Clear the prefix indicator (run by rex-prefix.ahk after the next key).",
    category = "tmux",
    run = function()
      local block_id = pending
      pending = nil
      indicate_prefix(block_id, "off")
    end,
  }
end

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

--- Returns the binding for `key` pressed after the tmux prefix.
--- @param key string the key after the prefix, in Rex key syntax
--- @return string
local function prefixed(key)
  return (platform.queues and "tmux/" or "ctrl+a>") .. key
end

--- The menu of tmux keys, in the order they are bound: "key<tab>label" strings.
local menu = {}

--- What shift makes of a key on a US keyboard, where that isn't the capital letter.
local shifted = {
  ["1"] = "!", ["4"] = "$", ["5"] = "%", ["7"] = "&", ["9"] = "(", ["0"] = ")",
  ["'"] = '"', ["["] = "{", ["]"] = "}", ["="] = "+", ["/"] = "?", [";"] = ":",
}

--- Adds an entry to the menu of tmux keys.
--- @param key string the key, in Rex key syntax or as it should be shown
--- @param label string what the key does
local function menu_entry(key, label)
  local shown = key:gsub("^shift%+(.)$", function(char) return shifted[char] or char:upper() end)
  table.insert(menu, shown .. "\t" .. label)
end

--- Binds `key` pressed after the tmux prefix to a Rex action.
--- @param key string the key after the prefix, in Rex key syntax
--- @param label string|nil what the menu says about the key; nil leaves it out
--- @param action string the Rex action to run
--- @param args table|nil the action's arguments
local function tmux(key, label, action, args)
  if label then menu_entry(key, label) end
  if platform.queues then
    rex.bind(prefixed(key), "tmux_key", { run = action, with = args })
  else
    rex.bind(prefixed(key), action, args)
  end
end

--- Escape cancels the prefix: only the indicator is cleared. It cancels a key
--- sequence by itself.
if platform.queues then rex.bind(prefixed("escape"), "tmux_key", {}) end

------------------------------------------------------------------------------
-- Ghostty
------------------------------------------------------------------------------

--- shift+enter sends alt+enter (ESC CR) to the program in the pane,
--- as Ghostty's `keybind = shift+enter=text:\x1b\r` did.
rex.bind("shift+enter", "pane.send_key", { key = "alt+enter" })

--- ctrl+tab / ctrl+shift+tab switch tabs, as Ghostty + tmux did
--- (`bind -n C-Tab next-window`, `bind -n C-BTab previous-window`).
rex.bind("ctrl+tab", "client.tab.next")
rex.bind("ctrl+shift+tab", "client.tab.previous")

--- Clears the screen and the scrollback, like Windows Terminal's `clearBuffer`.
--- With the status bar both belong to tmux, so Rex's own Clear Terminal would only
--- blank the pane until the next redraw.
rex.action{
  name = "clear_pane",
  title = "Clear Screen and Scrollback",
  description = "Clear the pane, and the scrollback kept by the status bar's tmux.",
  category = "Pane",
  --- @param ctx table the action context; ctx.block_id is the focused pane
  run = function(ctx)
    if bar_tmux(ctx.block_id, "clear-history") then
      bar_tmux(ctx.block_id, "send-keys", "C-l")
    else
      rex.block.call(terminal, "write", { block_id = ctx.block_id, data = "\12" })
    end
  end,
}

for _, shortcut in ipairs(platform.shortcuts) do
  rex.bind(shortcut[1], shortcut[2], shortcut[3])
end

------------------------------------------------------------------------------
-- Windows and sessions, as with Ghostty + tmux
------------------------------------------------------------------------------
--
-- Each Ghostty window ran tmux, which attached to the oldest detached session
-- or started a new one (_tmux_attach_local in .zshrc). Here (with ctrl for cmd
-- on Windows):
-- * cmd+n opens a window on the first session no window shows, or a new one.
-- * cmd+w closes the window; its session keeps running, ready for cmd+n.
-- * Exiting a session's last shell ends the session and closes its window
--   (_rex_close_window_on_last_exit in .zshrc, Stop-RexEmptySession in profile.ps1).
--
-- Rex doesn't say which sessions a window shows. A session counts as not
-- shown when none of its panes was ever claimed by a client (no window
-- displayed it), or when cmd+w closed the window showing it. A window closed
-- some other way keeps its session counted as shown, so cmd+n starts a new
-- session rather than showing one session in two windows.
--
-- All of this is about the sessions of this machine, also when the window in use
-- shows one of another host.

--- Opens a new window on an existing or a new session (see window_attach_or_new).
local attach_script = platform.home .. "/scripts/rex-attach-window.lua"

--- Sessions whose window cmd+w closed, as session_id -> true.
local detached = {}

--- Reports whether a session isn't shown in any window (see above) and
--- still has panes to show.
--- @param session_id string the session to check
--- @return boolean
local function is_detached(session_id)
  -- session.view only answers for an attached session; attaching returns
  -- the same view. Never detach here: an action's calls act as the app, so
  -- that would release the panes of a session it shows in another window.
  local attached = rex.call("session.attach", { session_id = session_id })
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
--- (cmd+n pressed in it), else the first app on this machine (e.g. from the CLI).
--- @param caller string|nil the client that ran the action
--- @return string|nil client_id
local function app_client(caller)
  local list = rex.call("client.list") or {}
  local first
  for _, client in ipairs(list.clients or {}) do
    local local_app = client.info and client.info.kind == "app"
      and client.principal and client.principal.transport == platform.transport
    if local_app then
      if client.client_id == caller then return caller end
      first = first or client.client_id
    end
  end
  return first
end

--- Records a pane's directory as the one the next new session starts in.
--- @param block_id string|nil the pane; nothing happens when it's unknown
local function remember_directory(block_id)
  if not (platform.last_directory and block_id) then return end
  local reported = rex.block.call(terminal, "pwd", { block_id = block_id })
  local process = rex.block.call(terminal, "process", { block_id = block_id })
  local path = reported and reported.pwd or process and process.foreground and process.foreground.cwd
  local file = path and io.open(platform.last_directory, "wb")
  if file then
    file:write(path)
    file:close()
  end
end

--- Returns the directory for a new session when no pane of this machine is in use.
--- @return string
local function start_directory()
  local file = platform.last_directory and io.open(platform.last_directory, "rb")
  local path = file and file:read("*a")
  if file then file:close() end
  return path and path ~= "" and path or platform.home
end

--- cmd+n: a new window on the first session no window shows, else a new
--- session in a new window. A shortcut recorded for cmd+n in Rex's settings
--- takes precedence over this binding.
rex.action{
  name = "window_attach_or_new",
  title = "New Window (Attach to Detached Session)",
  description = "Open a window on a session no window shows, or on a new session.",
  category = "Window",
  args = { away = "boolean?" },
  --- @param ctx table the action context; ctx.session_id is the current window's
  --- @param args table `away`: whether the window in use shows another host's session
  run = function(ctx, args)
    -- An action's calls go to the host of the session in use. Run from the command
    -- line, they go to this machine.
    if ctx.server then
      platform.launch({ platform.cli, "do", "window_attach_or_new", "away=true" })
      return
    end
    local current = not args.away and ctx.session_id or nil
    local target
    for _, id in ipairs(session_ids()) do
      if id ~= current and is_detached(id) then
        target = id
        break
      end
    end
    if target then
      detached[target] = nil
    elseif current then
      remember_directory(ctx.block_id)
    end

    -- The window is opened by a detached script (scripts/rex-attach-window.lua):
    -- the app answers this action's requests only after it returns, and queueing
    -- New Window and New Session from a key press opens two windows.
    platform.launch({ platform.cli, "do", attach_script, "--args",
      rex.json.encode({
        client_id = app_client(ctx.client_id), session_id = target, own_session = not platform.queues,
        create_in = not target and not current and start_directory() or nil,
      }) })
  end,
}
rex.bind(platform.mod .. "+n", "window_attach_or_new")

--- cmd+w: close the window, leaving its session for cmd+n to show again.
rex.action{
  name = "window_close_detach",
  title = "Close Window (Keep Session)",
  description = "Close the window; its session keeps running for cmd+n.",
  category = "Window",
  --- @param ctx table the action context; ctx.session_id is the window's session
  run = function(ctx)
    if ctx.session_id then detached[ctx.session_id] = true end
    platform.close_window()
  end,
}
rex.bind(platform.mod .. "+w", "window_close_detach")

--- cmd+shift+w does what cmd+w does by default: close the focused pane, else
--- the tab, else the window.
rex.bind(platform.mod .. "+shift+w", "client.close")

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
    platform.open_text(text)
  end,
}
rex.bind("alt+shift+j", "write_scrollback_file")

------------------------------------------------------------------------------
-- tmux: prefix itself
------------------------------------------------------------------------------

--- prefix a sends a literal ctrl+a to the program (tmux-sensible's
--- `bind a send-prefix`), e.g. for the shell's beginning-of-line.
tmux("a", "send ctrl+a", "pane.send_key", { key = "ctrl+a" })
--- prefix ctrl+a cancels the prefix, as escape does. tmux-sensible's
--- `bind C-a last-window` is on prefix l only.
menu_entry("ctrl+a", "cancel")
rex.bind(prefixed("ctrl+a"), "tmux_key", {})

------------------------------------------------------------------------------
-- tmux: windows (Rex tabs)
------------------------------------------------------------------------------

tmux("c", "new tab", "client.tab.new")                      -- new-window
tmux("n", "next tab", "client.tab.next")                    -- next-window
tmux("ctrl+n", "next tab", "client.tab.next")               -- tmux-sensible
tmux("ctrl+p", "previous tab", "client.tab.previous")       -- tmux-sensible
tmux("l", "last pane or tab", "client.navigate.back")       -- last-window
tmux(",", "rename tab", "client.tab.rename")                -- rename-window
tmux("shift+7", "close tab", "client.tab.close")            -- & kill-window
tmux("shift+1", "pane to new tab", "pane.move_to_new_tab")  -- ! break-pane
tmux("w", "switch session", "session.switch")               -- choose-tree

--- prefix 1-9 go to that tab (`set -g base-index 1`, so 1 is the first).
menu_entry("1-9", "go to tab")
for i = 1, 9 do
  tmux(tostring(i), nil, "client.tab.goto", { index = i })
end

------------------------------------------------------------------------------
-- tmux: panes
------------------------------------------------------------------------------

tmux("shift+5", "split right", "pane.split", { direction = "right" })   -- % split -h
tmux("shift+'", "split down", "pane.split", { direction = "down" })     -- " split -v
tmux("x", "close pane", "pane.close")                                   -- kill-pane
tmux("z", "zoom pane", "pane.zoom")                                     -- resize-pane -Z
tmux("o", "next pane", "pane.focus_next")                               -- select-pane -t :.+
tmux(";", "last pane or tab", "client.navigate.back")                   -- last-pane
tmux("shift+[", "move pane up", "pane.move", { direction = "up" })      -- { swap-pane -U
tmux("shift+]", "move pane down", "pane.move", { direction = "down" })  -- } swap-pane -D
tmux("space", "command palette", "client.palette.toggle")               -- tmux-which-key menu
tmux("shift+=", "balance panes", "pane.balance")                        -- select-layout -E

--- prefix arrows move focus; ctrl+arrows resize by 1 and alt+arrows by 5,
--- as in tmux.
menu_entry("arrows", "focus pane")
menu_entry("ctrl+arrows", "resize pane")
menu_entry("alt+arrows", "resize pane by 5")
for _, dir in ipairs({ "left", "right", "up", "down" }) do
  tmux(dir, nil, "pane.focus", { direction = dir })
  tmux("ctrl+" .. dir, nil, "pane.resize", { direction = dir, amount = 1 })
  tmux("alt+" .. dir, nil, "pane.resize", { direction = dir, amount = 5 })
end

------------------------------------------------------------------------------
-- tmux: sessions, copy mode, misc
------------------------------------------------------------------------------

tmux("s", "switch session", "session.switch")            -- choose-session
tmux("shift+4", "rename session", "session.rename")      -- $ rename-session
tmux("shift+9", "previous session", "session.previous")  -- ( switch-client -p
tmux("shift+0", "next session", "session.next")          -- ) switch-client -n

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
rex.bind(prefixed("["), "copy_mode")
menu_entry("[", "copy mode")

tmux("]", "paste", "pane.paste")                             -- paste-buffer
tmux("shift+/", "command palette", "client.palette.toggle")  -- ? list-keys
tmux("shift+;", "command palette", "client.palette.toggle")  -- : command-prompt
tmux("shift+r", "reload config", "client.config.reload")     -- tmux-sensible: R reloads config

------------------------------------------------------------------------------
-- tmux plugins
------------------------------------------------------------------------------

tmux("p", "floating pane", "pane.new_floating")  -- tmux-floax (prefix p)
tmux("shift+f", "go to anything", "pane.go_to")  -- tmux-fzf (prefix F)

------------------------------------------------------------------------------
-- The helper that shows the prefix (see the tmux prefix section)
------------------------------------------------------------------------------

if platform.prefix_helper then
  local file = io.open(platform.prefix_helper.menu, "wb")
  if file then
    file:write(table.concat(menu, "\n"))
    file:close()
  end
  platform.launch(platform.prefix_helper.script)
end
