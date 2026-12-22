import { currentMonitor } from "@tauri-apps/api/window";
import { BsThreeDots } from "solid-icons/bs";
import { startWidget } from "zebar";
import { MenuBarItem } from "@components/menu-bar-item.component";
import {
  TRAY_MENU,
  TRAY_MENU_CLOSED_AT,
  trayApps,
  trayMenuSize,
} from "@components/tray-menu";
import { useProviders } from "@providers/index";

/**
 * Time after the menu closed in which a click does not open it again. Pressing
 * the button takes focus from an open menu, which closes it before the click
 * arrives; that click is meant to dismiss it.
 */
const REOPEN_DELAY_MS = 400;

/** "..." button that opens a menu with the apps in the system tray. */
export function TrayMenuButton() {
  const providers = useProviders();

  /** Opens the menu with its right edge aligned to the button's. */
  async function openMenu(button: HTMLElement) {
    const closedAt = Number(localStorage.getItem(TRAY_MENU_CLOSED_AT) ?? 0);
    if (Date.now() - closedAt < REOPEN_DELAY_MS) return;

    const { width, height } = trayMenuSize(trayApps(providers.tray?.icons).length);
    const left = Math.max(0, button.getBoundingClientRect().right - width);
    const monitor = (await currentMonitor())?.name;

    await startWidget("tray-menu", {
      anchor: "top_left",
      offsetX: `${Math.round(left)}px`,
      offsetY: `${TRAY_MENU.top}px`,
      width: `${width}px`,
      height: `${height}px`,
      monitorSelection: monitor
        ? { type: "name", match: monitor }
        : { type: "primary" },
      dockToEdge: { enabled: false, edge: null, windowMargin: "0px" },
    });
  }

  return (
    <MenuBarItem
      label="Running apps"
      onActivate={({ currentTarget }) => void openMenu(currentTarget)}
    >
      <BsThreeDots class="w-4 h-4" />
    </MenuBarItem>
  );
}
