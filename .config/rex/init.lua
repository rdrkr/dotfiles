-- Rex configuration, migrated from tmux (~/.config/tmux/tmux.conf) and
-- Ghostty (~/.config/ghostty/config).
--
-- Keys keep the meaning they had under Ghostty + tmux: Ghostty's own
-- shortcuts, then tmux's prefix (ctrl+a) bindings - tmux's defaults, the
-- ones tmux.conf adds, and those of its plugins - mapped to Rex actions.
-- Rex's default shortcuts (cmd+t, cmd+d, ...) stay as they are unless a
-- binding below takes the key.

--- The tmux prefix (`set -g prefix ^A`). Every tmux binding below is a key
--- sequence starting with it, e.g. "ctrl+a>c".
local prefix = "ctrl+a"

--- Binds `key` pressed after the tmux prefix to a Rex action.
--- @param key string the key after the prefix, in Rex key syntax
--- @param action string the Rex action to run
--- @param args table|nil the action's arguments
local function tmux(key, action, args)
  rex.bind(prefix .. ">" .. key, action, args)
end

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

--- Saves the focused pane's screen and scrollback to a text file and opens
--- it in the default app, like Ghostty's `write_scrollback_file:open`.
rex.action{
  name = "write_scrollback_file",
  title = "Open Scrollback in Editor",
  description = "Write the pane's screen and scrollback to a file and open it.",
  category = "Pane",
  --- @param ctx table the action context; ctx.block_id is the focused pane
  run = function(ctx)
    local text = rex.block.call("com.superlogical.terminal", "format", {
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
tmux("[", "pane.copy_mode.enter")                -- copy-mode (vi keys, v selects, y yanks)
tmux("]", "pane.paste")                          -- paste-buffer
tmux("shift+/", "client.palette.toggle")         -- ? list-keys
tmux("shift+;", "client.palette.toggle")         -- : command-prompt
tmux("shift+r", "client.config.reload")          -- tmux-sensible: R reloads config

------------------------------------------------------------------------------
-- tmux plugins
------------------------------------------------------------------------------

tmux("p", "pane.new_floating")                   -- tmux-floax (prefix p)
tmux("shift+f", "pane.go_to")                    -- tmux-fzf (prefix F)
