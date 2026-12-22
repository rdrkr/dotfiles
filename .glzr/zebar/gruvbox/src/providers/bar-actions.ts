import { currentWidget, shellExec } from "zebar";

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
 * Opens a native Windows surface, such as the notification center.
 * @param action - Surface to open.
 */
export async function runBarAction(action: BarAction): Promise<void> {
  try {
    await shellExec("cmd", ["/d", "/c", AUTOHOTKEY, "bar-actions.ahk", action], {
      cwd: scriptsDirectory(),
    });
  } catch (e) {
    console.error(`[BarActions] ${action} failed:`, e);
  }
}
