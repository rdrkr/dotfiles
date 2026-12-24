#Requires AutoHotkey v2.0.2
#SingleInstance Force
#NoTrayIcon

/**
 * Shows in Rex for Windows that tmux's prefix (ctrl+a) is pending, as on macOS: the
 * status bar's user segment turns red and a menu lists the keys that can follow.
 *
 * Rex runs the shortcuts by itself (.config/rex/init.lua), with or without this script.
 * It only can't tell anyone that it waits for a key, and lists no more than six of them.
 *
 * Started by init.lua whenever Rex loads it, in place of the one running.
 */

ProcessSetPriority("High")

/** The Rex app's windows. */
global REX_WINDOW := "ahk_exe rexapp.exe"

/** The rex command-line tool. */
global REX_CLI := EnvGet("LOCALAPPDATA") "\Superlogical\Rex\bin\rex.exe"

/** The menu's entries, written by init.lua: one "key<tab>label" per line. */
global MENU_FILE := EnvGet("LOCALAPPDATA") "\rex-tmux-keys.txt"

/** The menu's look: Gruvbox colors, and sizes in pixels at 100% scaling. */
global STYLE := {
	background: "1d2021", key: "fabd2f", label: "ebdbb2", font: "Segoe UI",
	columns: 4, keyWidth: 72, labelWidth: 150, rowHeight: 24, margin: 16, bottom: 40
}

/** The menu window, and the modification time of the MENU_FILE it was made from. */
global gMenu := "", gMenuVersion := ""

/** Watches for the key after the prefix, without keeping it from Rex. */
global gNextKey := InputHook("V L0 I")
gNextKey.KeyOpt("{All}", "+N")
gNextKey.KeyOpt("{LCtrl}{RCtrl}{LShift}{RShift}{LAlt}{RAlt}{LWin}{RWin}", "-N")
gNextKey.OnKeyDown := (*) => EndPrefix()

#HotIf WinActive("ahk_exe rexapp.exe")
$^a:: {
	if gNextKey.InProgress {
		SendInput("^a")
		EndPrefix()
		return
	}
	; ctrl+f24 runs init.lua's tmux_prefix_begin. It goes first, as any key after
	; ctrl+a would end the shortcut.
	SendInput("^{F24}^a")
	gNextKey.Start()
	SetTimer(ShowMenu, -250)
	SetTimer(EndWhenInactive, 100)
}
#HotIf

/** Clears the indicator and the menu. */
EndPrefix() {
	gNextKey.Stop()
	SetTimer(ShowMenu, 0)
	SetTimer(EndWhenInactive, 0)
	if gMenu
		gMenu.Hide()
	Run('"' REX_CLI '" do tmux_prefix_end', , "Hide")
}

/** Timer that ends a pending prefix once another app is in front. */
EndWhenInactive() {
	if !WinActive(REX_WINDOW)
		EndPrefix()
}

/** Shows the menu at the bottom of the active Rex window, without taking the focus. */
ShowMenu() {
	global gMenu, gMenuVersion
	hwnd := WinActive(REX_WINDOW)
	if !hwnd || !FileExist(MENU_FILE)
		return
	version := FileGetTime(MENU_FILE)
	if version != gMenuVersion {
		if gMenu
			gMenu.Destroy()
		gMenu := BuildMenu(StrSplit(RTrim(FileRead(MENU_FILE, "UTF-8"), "`n"), "`n"))
		gMenuVersion := version
	}
	WinGetPos(&x, &y, &width, &height, hwnd)
	DetectHiddenWindows(true)
	WinGetPos(, , &menuWidth, &menuHeight, gMenu)
	gMenu.Show(Format("NA x{} y{}", x + (width - menuWidth) // 2,
		y + height - menuHeight - STYLE.bottom * A_ScreenDPI // 96))
}

/**
 * Creates the menu window, hidden.
 * @param {Array} entries "key<tab>label" strings, laid out in columns.
 * @returns {Gui} The window. Clicks go through it and it never gets the focus.
 */
BuildMenu(entries) {
	window := Gui("-Caption +AlwaysOnTop +ToolWindow -DPIScale +E0x08000020", "Rex tmux keys")
	scale := A_ScreenDPI / 96
	pixels := (size) => Round(size * scale)
	window.BackColor := STYLE.background
	window.MarginX := window.MarginY := pixels(STYLE.margin)
	window.SetFont("s10", STYLE.font)
	rows := Ceil(entries.Length / STYLE.columns)
	for index, entry in entries {
		parts := StrSplit(entry, "`t")
		x := pixels(STYLE.margin + (index - 1) // rows * (STYLE.keyWidth + STYLE.labelWidth))
		y := pixels(STYLE.margin + Mod(index - 1, rows) * STYLE.rowHeight)
		; 0x80 (SS_NOPREFIX) shows & as it is
		window.AddText(Format("x{} y{} w{} 0x80 c{}", x, y, pixels(STYLE.keyWidth), STYLE.key), parts[1])
		window.AddText(Format("x{} y{} w{} 0x80 c{}", x + pixels(STYLE.keyWidth), y,
			pixels(STYLE.labelWidth), STYLE.label), parts[2])
	}
	window.Show("Hide AutoSize")
	; DWMWA_WINDOW_CORNER_PREFERENCE, DWMWCP_ROUND
	DllCall("dwmapi\DwmSetWindowAttribute", "Ptr", window.Hwnd, "UInt", 33, "Int*", 2, "UInt", 4)
	return window
}
