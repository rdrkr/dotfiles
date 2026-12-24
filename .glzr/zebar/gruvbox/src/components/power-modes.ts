import { IconTypes } from "solid-icons";
import { FaSolidLeaf, FaSolidRocket, FaSolidScaleBalanced } from "solid-icons/fa";
import { PopupSize } from "@components/popup-menu";

/** Windows power mode. */
export interface PowerMode {
  /** GUID by which Windows identifies the mode. */
  id: string;
  /** Name used in the Windows settings. */
  name: string;
  /** Icon shown in the bar and the menu. */
  icon: IconTypes;
}

/** Selectable power modes, in menu order. */
export const POWER_MODES: PowerMode[] = [
  {
    id: "961cc777-2547-4f9d-8174-7d86181b8a7a",
    name: "Best power efficiency",
    icon: FaSolidLeaf,
  },
  {
    id: "00000000-0000-0000-0000-000000000000",
    name: "Balanced",
    icon: FaSolidScaleBalanced,
  },
  {
    id: "ded574b5-45a0-4f42-8737-46345c09c238",
    name: "Best performance",
    icon: FaSolidRocket,
  },
];

/** Layout of the power mode menu, in pixels. */
export const POWER_MODE_MENU = {
  /** Widget name in `zpack.json`. */
  name: "power-mode-menu",
  /** Outer width. */
  width: 220,
  /** Height of one entry. */
  rowHeight: 32,
  /** Height of the separator, including the space around it. */
  separatorHeight: 9,
  /** Space around the entries, including the border. */
  padding: 6,
} as const;

/** Choice in the power mode menu: a mode's GUID, or the settings page. */
export type PowerMenuChoice = { modeId: string } | "settings";

/**
 * localStorage key through which the bar tells the menu the current mode's GUID.
 */
export const CURRENT_POWER_MODE_KEY = "current-power-mode";

/** Computes the size of the power mode menu. */
export function powerModeMenuSize(): PopupSize {
  const { width, rowHeight, separatorHeight, padding } = POWER_MODE_MENU;
  const rows = POWER_MODES.length + 1;
  return { width, height: rows * rowHeight + separatorHeight + 2 * padding };
}
