import { SystrayIcon } from "zebar";
import { PopupSize } from "@components/popup-menu";

/** Layout of the tray menu, in pixels. */
export const TRAY_MENU = {
  /** Widget name in `zpack.json`. */
  name: "tray-menu",
  /** Number of icons per row. */
  columns: 5,
  /** Width and height of one icon's cell. */
  cellSize: 38,
  /** Space around the cells, including the border. */
  padding: 7,
} as const;

/** IDs of the Windows tray icons that have their own item in the bar. */
const SYSTEM_ICON_IDS = {
  volume: "7820ae73-23e3-4229-82c1-e41cb67d5b9c",
  network: "7820ae74-23e3-4229-82c1-e41cb67d5b9c",
  power: "7820ae75-23e3-4229-82c1-e41cb67d5b9c",
};

/**
 * Selects the tray icons that belong to apps, leaving out the system icons the
 * bar already shows.
 * @param icons - All tray icons, if known yet.
 */
export function trayApps(icons: SystrayIcon[] | undefined): SystrayIcon[] {
  const systemIds = Object.values(SYSTEM_ICON_IDS);
  return (icons ?? []).filter(({ id }) => !systemIds.includes(id));
}

/**
 * Computes the size of the tray menu.
 * @param appCount - Number of apps to show.
 */
export function trayMenuSize(appCount: number): PopupSize {
  const { columns, cellSize, padding } = TRAY_MENU;
  const rows = Math.max(1, Math.ceil(appCount / columns));
  return {
    width: columns * cellSize + 2 * padding,
    height: rows * cellSize + 2 * padding,
  };
}
