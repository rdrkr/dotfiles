import { emit, once } from "@tauri-apps/api/event";
import { currentMonitor } from "@tauri-apps/api/window";
import { BsThreeDots } from "solid-icons/bs";
import { startWidget } from "zebar";
import { MenuBarItem } from "@components/menu-bar-item.component";
import {
  TRAY_MENU,
  TRAY_MENU_EVENTS,
  trayApps,
  trayMenuSize,
} from "@components/tray-menu";
import { useProviders } from "@providers/index";
import { toggleSurface } from "@providers/surfaces";

/** "..." button that opens a menu with the apps in the system tray. */
export function TrayMenuButton() {
  const providers = useProviders();

  /**
   * Opens the menu with its right edge aligned to the button's.
   * @returns Promise that resolves when the menu closes.
   */
  async function openMenu(button: HTMLElement) {
    const closed = Promise.withResolvers<void>();
    await once(TRAY_MENU_EVENTS.closed, () => closed.resolve());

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
    await closed.promise;
  }

  return (
    <MenuBarItem
      label="Running apps"
      onActivate={({ currentTarget }) =>
        void toggleSurface(
          "tray-menu",
          () => openMenu(currentTarget),
          () => emit(TRAY_MENU_EVENTS.close),
        )
      }
    >
      <BsThreeDots class="w-4 h-4" />
    </MenuBarItem>
  );
}
