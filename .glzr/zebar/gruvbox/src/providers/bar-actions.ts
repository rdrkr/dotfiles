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
  | "battery"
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
 * @returns What the script printed.
 */
async function runScript(...args: string[]): Promise<string> {
  const { stdout } = await shellExec(
    "cmd",
    ["/d", "/c", AUTOHOTKEY, "bar-actions.ahk", ...args],
    { cwd: scriptsDirectory() },
  );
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
    () => runScript(action),
    async (closed) => {
      const windowHandle = await closed;
      if (windowHandle) await runScript("close", windowHandle);
    },
  );
}
