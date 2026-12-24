import { currentWidget, shellExec } from "zebar";
import { toggleSurface } from "@providers/surfaces";

/** Native Windows surfaces the bar can open, see `scripts/bar-actions.ahk`. */
export type BarAction =
  | "start"
  | "power-menu"
  | "notifications"
  | "wifi"
  | "sound"
  | "bluetooth"
  | "power-settings"
  | "network"
  | "weather"
  | "language";

/** Path of the per-user AutoHotkey install, expanded by cmd. */
const AUTOHOTKEY =
  "%LOCALAPPDATA%\\Programs\\AutoHotkey\\v2\\AutoHotkey64.exe";

/**
 * Returns the absolute path of the widget pack's `scripts` directory.
 */
export function scriptsDirectory(): string {
  const { htmlPath } = currentWidget();
  return `${htmlPath.slice(0, htmlPath.lastIndexOf("\\dist\\"))}\\scripts`;
}

/**
 * Runs `scripts/bar-actions.ahk` until it ends.
 * @param args - Arguments for the script.
 * @returns Its exit code and what it printed.
 */
function runScript(...args: string[]) {
  return shellExec(
    "cmd",
    ["/d", "/c", AUTOHOTKEY, "bar-actions.ahk", ...args],
    { cwd: scriptsDirectory() },
  );
}

/**
 * Opens a native Windows surface.
 * @param action - Surface to open.
 * @returns Promise that resolves when the surface closes or loses focus, with
 * its window handle or "" if unknown.
 */
export async function openSurface(action: BarAction): Promise<string> {
  const { stdout } = await runScript(action);
  return stdout.trim();
}

/**
 * Opens a native Windows surface, such as the notification center, or closes it
 * if it is open.
 * @param action - Surface to toggle.
 */
export function runBarAction(action: BarAction): Promise<void> {
  return toggleSurface(
    action,
    () => openSurface(action),
    async (closed) => {
      const windowHandle = await closed;
      if (windowHandle) await runScript("close", windowHandle);
    },
  );
}

/**
 * Sets the Windows power mode for the power source in use.
 * @param modeId - GUID of the mode.
 * @throws If Windows refuses the mode.
 */
export async function setPowerMode(modeId: string): Promise<void> {
  const { code } = await runScript("power-mode", modeId);
  if (code !== 0) throw new Error(`Setting power mode ${modeId} failed: ${code}`);
}
