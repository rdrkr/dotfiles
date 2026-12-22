#Requires AutoHotkey v2.0.2
#SingleInstance Force

if not A_IsAdmin {
	Run "*RunAs " A_AhkPath ' "' A_ScriptFullPath '"'
	ExitApp
}

; At normal priority a busy CPU can pause the script halfway through a hotkey, long
; enough for a modifier to be released unnoticed (see Send below).
ProcessSetPriority("High")

/**
 * Runs a komorebic command and waits for it to finish.
 * @param {String} cmd Arguments for komorebic.exe.
 */
Komorebic(cmd) {
	RunWait("komorebic.exe " cmd, , "Hide")
}

/**
 * Runs a komorebic command without waiting, so a hotkey is ready again at once.
 * @param {String} cmd Arguments for komorebic.exe.
 */
KomorebicAsync(cmd) {
	Run("komorebic.exe " cmd, , "Hide")
}

/** Modifier keys a hotkey can be holding while it sends other keys. */
global MODIFIER_KEYS := ["LWin", "RWin", "LCtrl", "RCtrl", "LAlt", "RAlt", "LShift", "RShift"]

/**
 * Replaces the built-in Send for every hotkey: sends the keys, then makes sure no
 * modifier stays down.
 *
 * Send releases the held modifiers and presses them again afterwards. One that is
 * let go in between is pressed again for good. Only modifiers held on the local
 * keyboard are checked: Deskflow's are injected, so they never look physically held.
 * @param {String} keys Keys in Send syntax.
 */
Send(keys) {
	held := []
	for key in MODIFIER_KEYS
		if GetKeyState(key, "P")
			held.Push(key)
	SendInput(keys)
	if held.Length
		SetTimer(ReleaseStuckKeys.Bind(held), -100)
}

/**
 * Releases the given keys that are down for Windows but not on the keyboard.
 * @param {Array} keys Key names to check.
 */
ReleaseStuckKeys(keys) {
	for key in keys
		if GetKeyState(key) && !GetKeyState(key, "P")
			SendInput("{Blind}{vkE8}{" key " up}")   ; vkE8: see ~LWin below
}

/**
 * Timer that ends app switching: once Win is up, releases the Alt that AltTab holds.
 *
 * AltTab does that itself, but only if the keyboard hook sees Win go up, which it does
 * not when Windows skips a hook that is slow under load.
 */
ReleaseSwitcherAlt() {
	if GetKeyState("LWin")
		return
	SetTimer(, 0)
	ReleaseStuckKeys(["LAlt"])
}

; Whether komorebi tiling and its WM hotkeys are active. Enabled on every
; start/reload; flipped by ToggleKomorebi (like AeroSpace's `enable toggle`).
global gKomorebiEnabled := true

/**
 * WM hotkeys and what they do, active only while komorebi is enabled.
 *
 * They are switched with Hotkey() rather than `#HotIf gKomorebiEnabled`: only a
 * #HotIf made of a single WinActive/WinExist call is evaluated by the keyboard hook
 * itself. Any other one makes every press wait for the script's main thread, and
 * under load Windows gives up on the hook and passes the key through. Combine
 * windows with GroupAdd instead of && and ||.
 *
 * Ctrl+Alt+Win+Left/Right are deliberately unbound: Deskflow uses them to jump to
 * the neighbouring machine (.config/deskflow/deskflow-server.conf).
 */
global WM_HOTKEYS := Map(
	; Focus windows
	"^Left", "focus left",
	"^Right", "focus right",
	"^Up", "focus up",
	"^Down", "focus down",
	"!^#Down", "focus down",
	"!^#Up", "focus up",
	; Move windows
	"+^Left", "move left",
	"+^Right", "move right",
	"+^Up", "move up",
	"+^Down", "move down",
	"^!+#Left", "move left",
	"^!+#Down", "move down",
	"^!+#Up", "move up",
	"^!+#Right", "move right",
	; Workspaces
	"!1", "focus-workspace 0",
	"!2", "focus-workspace 1",
	"!3", "focus-workspace 2",
	"!4", "focus-workspace 3",
	"!5", "focus-workspace 4",
	"!6", "focus-workspace 5",
	; Next/previous workspace (skipping empty workspaces)
	"^!Right", (*) => CycleWorkspaceSkipEmpty(1),
	"^!Left", (*) => CycleWorkspaceSkipEmpty(-1),
	; Move to workspace
	"^+1", "move-to-workspace 0",
	"^+2", "move-to-workspace 1",
	"^+3", "move-to-workspace 2",
	"^+4", "move-to-workspace 3",
	"^+5", "move-to-workspace 4",
	"^+6", "move-to-workspace 5",
	; Resize
	"^-", "resize-axis horizontal decrease",
	"^=", "resize-axis horizontal increase",
	"+^-", "resize-axis vertical decrease",
	"+^=", "resize-axis vertical increase",
	; Layout
	"!/", "toggle-float",
	"!,", "flip-layout horizontal",
	; Close
	"!+q", "close"
)
for key, action in WM_HOTKEYS
	Hotkey(key, WmHotkeyCallback(action))

/**
 * Returns the hotkey callback for an entry of WM_HOTKEYS.
 * @param {String|Func} action komorebic arguments, or a function to call.
 * @returns {Func} The callback.
 */
WmHotkeyCallback(action) => action is Func ? action : (*) => KomorebicAsync(action)

; Toggle komorebi on/off. While off, komorebi is paused (windows are left where
; they are and no longer managed) and the WM_HOTKEYS pass through to the active
; app untouched.
ToggleKomorebi() {
	global gKomorebiEnabled
	gKomorebiEnabled := !gKomorebiEnabled
	for key in WM_HOTKEYS
		Hotkey(key, gKomorebiEnabled ? "On" : "Off")
	Komorebic("toggle-pause")
	ToolTip(gKomorebiEnabled ? "komorebi enabled" : "komorebi disabled")
	SetTimer(() => ToolTip(), -1500)
}

; Put the active window into Windows' own move mode - what the system menu's
; "Move" entry does (Alt+Space, M, which Alt+Space's language switching below
; makes unreachable). Handy for windows with no title bar to drag, such as
; Windows Terminal. One arrow-key tap arms the mode so the window follows the
; mouse at once; then a click or Enter drops it, Esc puts it back, and the
; arrow keys nudge it. komorebi re-tiles a window it manages once the move
; ends, so float it first (Alt+/) to keep it where it was dropped.
MoveActiveWindow() {
	hwnd := WinExist("A")
	if !hwnd
		return
	PostMessage(0x0112, 0xF010, 0, , hwnd)   ; WM_SYSCOMMAND, SC_MOVE
	Sleep(50)                                ; let the move loop start
	Send("{Right}{Left}")
}

; State maintained by komorebi-nav-subscriber.ps1 and cached for fast access.
global gNavStateFile := EnvGet("LOCALAPPDATA") "\komorebi-nav-state.txt"
global gNavBits := ""        ; last-known population bitmap ("1"=populated)
global gNavOptCur := -1       ; optimistic current ws index for rapid presses
global gNavOptTime := 0       ; tick of the last optimistic update

; Focus the next/previous *populated* workspace on the focused monitor,
; skipping empty ones. `dir` is 1 for next or -1 for previous. Reads the small
; state file kept fresh by the resident subscriber (see
; komorebi-nav-subscriber.ps1) so the key press never blocks on a query.
; Falls back to a plain cycle until the subscriber has produced state.
CycleWorkspaceSkipEmpty(dir) {
	global gNavStateFile, gNavBits, gNavOptCur, gNavOptTime

	cur := -1
	bits := ""
	try {
		parts := StrSplit(Trim(FileRead(gNavStateFile)), "|")
		if (parts.Length = 2 && parts[2] != "") {
			cur := Integer(parts[1])
			bits := parts[2]
			gNavBits := bits
		}
	}
	if (bits = "")
		bits := gNavBits   ; reuse last good value if the file was mid-write

	if (bits = "") {
		; Subscriber not ready yet: fall back to komorebi's own cycling.
		KomorebicAsync("cycle-workspace " (dir > 0 ? "next" : "previous"))
		return
	}

	; For rapid repeated presses the file may lag behind; trust our own most
	; recent target for a short window instead of the (stale) file value.
	if (gNavOptCur >= 0 && (A_TickCount - gNavOptTime) < 600)
		cur := gNavOptCur
	if (cur < 0)
		cur := 0

	n := StrLen(bits)
	target := -1
	loop n {
		t := Mod(Mod(cur + dir * A_Index, n) + n, n)
		if (t != cur && SubStr(bits, t + 1, 1) = "1") {
			target := t
			break
		}
	}
	if (target < 0)
		return   ; no other populated workspace

	gNavOptCur := target
	gNavOptTime := A_TickCount
	KomorebicAsync("focus-workspace " target)
}

; Disable Win+L lock screen so AHK can intercept it
RegWrite(1, "REG_DWORD", "HKEY_CURRENT_USER\Software\Microsoft\Windows\CurrentVersion\Policies\System", "DisableLockWorkstation")

; Let a busy hook take 1 second, the most Windows allows, before it is skipped (300 ms
; by default). Applies from the next sign-in.
RegWrite(1000, "REG_DWORD", "HKEY_CURRENT_USER\Control Panel\Desktop", "LowLevelHooksTimeout")

; Start Komorebi
Komorebic("start")
if ProcessExist("komorebi.exe")
	ProcessSetPriority("High", "komorebi.exe")

; Start Komorebi Bar or Zebar
; Run("*RunAs komorebi-bar.exe", , "Hide", &BarPID)
; Sleep(1000)
;if !ProcessExist(BarPID) {
	RunWait(A_ComSpec ' /c cd /d "' EnvGet("USERPROFILE") '\.glzr\zebar\gruvbox" && pnpm build', , "Hide")
	; Explorer starts zebar without this script's elevation: Windows keeps tray icon
	; messages of normal apps from an elevated zebar, which would miss them.
	Run('explorer.exe "' A_ProgramFiles '\glzr.io\Zebar\zebar.exe"')
;}

; Start the resident komorebi event subscriber that keeps workspace-population
; state fresh for fast empty-skipping navigation (see CycleWorkspaceSkipEmpty).
Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' A_ScriptDir '\komorebi-nav-subscriber.ps1"', , "Hide")

; Start the resident Deskflow watcher that hides komorebi's borders while
; Deskflow input is on the Mac, so only one machine shows a focused window
; (see deskflow-focus-borders.ps1).
Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' A_ScriptDir '\deskflow-focus-borders.ps1"', , "Hide")

; Start the resident watcher that switches the screens with the desk keyboard:
; external monitor only while the Keychron is connected to this machine, laptop
; panel only once it leaves (see scripts\keyboard-display-watch.ps1). It lives in
; the dotfiles scripts folder, which A_ScriptDir cannot reach: it reports this
; file's symlinked location under %USERPROFILE%\.config, not the clone's.
Run('powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "' EnvGet("USERPROFILE") '\dotfiles\scripts\keyboard-display-watch.ps1"', , "Hide")

; Language switching (Alt+Space -> Ctrl+Shift)
!Space:: Send("{Ctrl Down}{Shift}{Ctrl Up}")

; Block the Start menu on a lone Win press (like a lone Cmd press on macOS,
; which does nothing). Windows opens Start when Win is released with no other
; key pressed in between; sending the unassigned virtual key vkE8 while Win is
; down makes every Win press look like a combo, so Start never opens. The `~`
; lets Win itself through, so all Win combos (ours and native ones) still
; work, and because LWin is also a prefix key (`LWin & Tab` below) the `~`
; makes this fire on key-down instead of waiting for the release.
~LWin:: Send("{Blind}{vkE8}")
~RWin:: Send("{Blind}{vkE8}")

; App switching (Cmd+Tab -> Alt+Tab)
LWin & Tab::AltTab
LWin & Tab up:: SetTimer(ReleaseSwitcherAlt, 100)
!Tab:: return
+!Tab:: return

; Window tabs
; Chrome only: Alt+Shift+Comma/Period are the previous/next-tab commands of the
; Tab Group Nav extension (.config/chrome/tab-group-nav), which, unlike Ctrl+Tab,
; steps into collapsed tab groups and re-collapses them on exit. Alt+Shift+Y is
; its new-tab-in-group command, overriding Cmd+T (Chrome reserves Ctrl+T itself).
#HotIf WinActive("ahk_exe chrome.exe")
#!Left:: Send("!+,")
#!Right:: Send("!+.")
+#[:: Send("!+,")
+#]:: Send("!+.")
#t:: Send("!+y")
#HotIf
; All other applications:
; Preserve the existing Ctrl+Tab behavior.
#!Left:: Send("^+{Tab}")
#!Right:: Send("^{Tab}")
+#[:: Send("^+{Tab}")
+#]:: Send("^{Tab}")

; Quit the active app (Cmd+Q -> Alt+F4)
#q:: Send("!{f4}")

; Exit RDP full screen (Ctrl+Alt+Cmd+B -> Ctrl+Alt+Pause)
^!#b:: Send("^!{Pause}")

; Page navigation (Cmd+Arrows -> Back/Forward)
#Left:: Send("{Browser_Back}")
#Right:: Send("{Browser_Forward}")
#Up:: Send("^{Home}")
#HotIf WinActive("ahk_class CabinetWClass")
#Down:: Send("{Enter}")
#HotIf
#Down:: Send("^{End}")

; Shift + Cmd + Arrows
+#Left:: Send("+{Home}")
+#Right:: Send("+{End}")
+#Up:: Send("+^{Home}")
+#Down:: Send("+^{End}")

; Option + Arrows -> Ctrl + Arrows (Jump word). IntelliJ is excluded: its macOS
; keymap binds the Option chords directly (see intellij-mac-keymap.py).
#HotIf !WinActive("ahk_exe idea64.exe")
!Left:: Send("^{Left}")
!Right:: Send("^{Right}")
!Up:: Send("^{Up}")
!Down:: Send("^{Down}")
+!Left:: Send("+^{Left}")
+!Right:: Send("+^{Right}")
+!Up:: Send("+^{Up}")
+!Down:: Send("+^{Down}")
#HotIf

; Option + Backspace -> Ctrl + Backspace (delete the previous word). Native
; Windows apps only know Ctrl+Backspace; Alt+Backspace is Undo in classic edit
; controls and does nothing in most others. Terminals are excluded: there the
; chord must reach psmux untouched, which forwards it as Ctrl+W (.psmux.conf),
; and outside psmux PSReadLine (profile.ps1) and zsh bind its ESC DEL form to
; backward-kill-word. IntelliJ is excluded too: its macOS keymap binds the chord
; directly (see intellij-mac-keymap.py).
for exe in ["WindowsTerminal.exe", "OpenConsole.exe", "conhost.exe", "idea64.exe"]
	GroupAdd("OwnOptionBackspace", "ahk_exe " exe)
#HotIf !WinActive("ahk_group OwnOptionBackspace")
!Backspace:: Send("^{Backspace}")
#HotIf

; Essential Mac shortcuts (Cmd+C, Cmd+V, etc.) mapped from Win (#)
for exe in ["ms-teams.exe", "idea64.exe"]
	GroupAdd("OwnShiftEnter", "ahk_exe " exe)
#HotIf WinActive("ahk_group OwnShiftEnter")
+Enter:: Send("+{Enter}")
#HotIf
+Enter:: Send("^j")
#,:: Send("^,")
#a:: Send("^a")
#b:: Send("^b")
#c:: Send("^c")
#d:: Send("^d")
#e:: Send("^e")
#f:: Send("^f")
#g:: Send("^g")
#h:: Send("^h")
#i:: Send("^i")
#j:: Send("^j")
#k:: Send("^k")
#l:: Send("^l")
#m:: Send("^m")
#n:: Send("^n")
#o:: Send("^o")
#p:: Send("^p")
#r:: Send("^r")
#s:: Send("^s")
#t:: Send("^t")
#u:: Send("^u")
#v:: Send("^v")
#w:: Send("^w")
#x:: Send("^x")
#y:: Send("^y")
#z:: Send("^z")
+#a:: Send("^+a")
+#f:: Send("^+f")
+#m:: Send("#!k")
+#n:: Send("^+n")
+#p:: Send("^+p")
+#s:: Send("^+s")
+#t:: Send("^+t")
#Backspace:: Send("{Delete}")
+#Backspace:: Send("+{Delete}")

; Screenshots (Cmd+Shift+3 / Cmd+Shift+4)
; macOS writes both straight to a file; these map onto the closest Windows
; built-ins, which save into %USERPROFILE%\Pictures\Screenshots rather than the
; desktop:
;   Win+PrintScreen - the whole desktop, file only.
;   Win+Shift+S     - the Snipping Tool crosshair. It always copies to the
;                     clipboard, and writes the file too while Snipping Tool's
;                     "Automatically save screenshots" stays on (the Windows 11
;                     default). Turning that setting off makes this clipboard-only.
; Sending Win+Shift+S here does not re-enter the +#s hotkey above: AHK ignores
; the input its own Send generates.
+#3:: Send("#{PrintScreen}")
+#4:: Send("#+s")

; IntelliJ's macOS Cmd chords. They would win over a WM_HOTKEYS entry with the same
; keys, so intellij-mac-keymap.py leaves out the chords the window manager owns.
#Include %A_ScriptDir%\intellij-mac-hotkeys.ahk

; Disable mouse zoom
^WheelUp:: return
^WheelDown:: return

; Cmd + left click -> Ctrl + left click (macOS-style multi-select, open link in
; a new tab, etc.). The Win key is released first so the target app only sees
; Ctrl, and the button is held for as long as the physical button is held so
; Ctrl+drag selections keep working.
#LButton:: {
	Send("{LWin up}{RWin up}{Ctrl down}")
	Click("Down")
	KeyWait("LButton")
	Click("Up")
	Send("{Ctrl up}")
}
+#LButton:: {
	Send("{LWin up}{RWin up}{Ctrl down}{Shift down}")
	Click("Down")
	KeyWait("LButton")
	Click("Up")
	Send("{Shift up}{Ctrl up}")
}
; Cmd + Option + left click (IntelliJ's go to implementation)
#HotIf WinActive("ahk_exe idea64.exe")
!#LButton:: {
	Send("{LWin up}{RWin up}{Ctrl down}{Alt down}")
	Click("Down")
	KeyWait("LButton")
	Click("Up")
	Send("{Alt up}{Ctrl up}")
}
#HotIf

; Ctrl + Shift + left click -> middle click (for mice with no middle button):
; open a link in a new tab, close a tab, paste in terminals, etc. Ctrl and
; Shift are released first so the target app sees a plain middle click, and
; the middle button is held for as long as the physical left button is held so
; middle-drag (autoscroll, panning) works too. This replaces the app's own
; Ctrl+Shift+click (e.g. Chrome's open-link-in-a-new-foreground-tab).
^+LButton:: {
	Send("{LCtrl up}{RCtrl up}{LShift up}{RShift up}")
	Click("Middle Down")
	KeyWait("LButton")
	Click("Middle Up")
}

; Move the active window with the mouse or arrow keys (see MoveActiveWindow)
!+m:: MoveActiveWindow()

; Enable/disable komorebi (like AeroSpace's `enable toggle`)
!+p:: ToggleKomorebi()

; WM Exit
!+e:: {
	Komorebic("stop")
	if ProcessExist("komorebi-bar.exe")
		ProcessClose("komorebi-bar.exe")
	if ProcessExist("zebar.exe")
		ProcessClose("zebar.exe")
}

; Restart WM and Bars (Stop and start itself)
!+;:: {
	Komorebic("stop")
;	if ProcessExist("komorebi-bar.exe")
;		ProcessClose("komorebi-bar.exe")
	if ProcessExist("zebar.exe")
		ProcessClose("zebar.exe")
	Reload()
}
