import { createEffect, createSignal, Show } from "solid-js";
import { Dynamic } from "solid-js/web";
import { BatteryOutput } from "zebar";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { togglePopup } from "@components/popup-menu";
import {
  CURRENT_POWER_MODE_KEY,
  POWER_MODE_MENU,
  POWER_MODES,
  PowerMenuChoice,
  powerModeMenuSize,
} from "@components/power-modes";
import { openSurface, setPowerMode } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** Width of the battery icon's fill at 100%, in SVG units. */
const FULL_WIDTH = 19;

/** Symbol drawn over the battery and tooltip text, by charging state. */
const POWER_STATES: Partial<
  Record<BatteryOutput["state"], { text: string; symbol: string }>
> = {
  charging: { text: "charging", symbol: "M13.5 0.5 7.5 7.5h4l-1 5 6-7h-4z" },
  full: {
    text: "plugged in",
    symbol: "M9.5 2.5v2.5h-1v2a3 3 0 0 0 2.4 2.9v2.1h1.2v-2.1a3 3 0 0 0 2.4-2.9v-2h-1v-2.5h-1.2v2.5h-1.6v-2.5z",
  },
};

/**
 * Formats a duration as hours and minutes.
 * @param ms - Duration in milliseconds.
 * @returns Text such as "1:05".
 */
function formatDuration(ms: number): string {
  const minutes = Math.round(ms / 60_000);
  return `${Math.floor(minutes / 60)}:${String(minutes % 60).padStart(2, "0")}`;
}

/**
 * Battery charge, with a bolt over the icon while charging and a plug when full
 * on external power, next to the icon of the current power mode. Opens a menu to
 * choose the power mode.
 */
export function BatteryWidget() {
  const providers = useProviders();
  const [modeId, setModeId] = createSignal<string | null>(null);
  const mode = () => POWER_MODES.find(({ id }) => id === modeId());

  createEffect(() => setModeId(providers.system?.powerMode ?? null));

  /** Opens the menu, or closes it if it is open. */
  function toggleMenu(item: HTMLElement) {
    localStorage.setItem(CURRENT_POWER_MODE_KEY, modeId() ?? "");
    return togglePopup(POWER_MODE_MENU.name, item, powerModeMenuSize(), applyChoice);
  }

  /** Carries out what was chosen in the menu. */
  async function applyChoice(choice: PowerMenuChoice) {
    try {
      if (choice === "settings") {
        await openSurface("power-settings");
        return;
      }
      await setPowerMode(choice.modeId);
      // The next status line can be seconds away.
      setModeId(choice.modeId);
    } catch (e) {
      console.error("[Battery] power menu choice failed:", e);
    }
  }

  const charge = () => Math.round(providers.battery?.chargePercent ?? 0);
  const power = () => {
    const state = providers.battery?.state;
    return state && POWER_STATES[state];
  };
  const label = () => {
    const { timeTillFull, timeTillEmpty } = providers.battery ?? {};
    return [
      `Battery: ${charge()}%`,
      power()?.text,
      mode()?.name,
      timeTillFull && `${formatDuration(timeTillFull)} until full`,
      timeTillEmpty && `${formatDuration(timeTillEmpty)} remaining`,
    ]
      .filter(Boolean)
      .join(", ");
  };

  return (
    <Show when={providers.battery}>
      <MenuBarItem
        label={label()}
        onActivate={({ currentTarget }) => void toggleMenu(currentTarget)}
      >
        <Show when={mode()}>
          {(current) => <Dynamic component={current().icon} class="w-3.5 h-3.5" />}
        </Show>
        <svg viewBox="0 0 26 13" class="w-[26px] h-[13px]" aria-hidden="true">
          <rect
            x="0.5" y="0.5" width="22" height="12" rx="3.5"
            fill="none" stroke="currentColor" stroke-opacity="0.6"
          />
          <path d="M24 4.5v4a2.2 2.2 0 0 0 0-4z" fill="currentColor" fill-opacity="0.6" />
          <rect
            x="2" y="2" width={(FULL_WIDTH * charge()) / 100} height="9" rx="2"
            fill="currentColor"
          />
          <Show when={power()}>
            {(state) => (
              <path
                d={state().symbol}
                fill="currentColor"
                stroke="var(--color-gruvbox-base)"
                stroke-width="1.6"
                stroke-linejoin="round"
                paint-order="stroke"
              />
            )}
          </Show>
        </svg>
        {charge()}%
      </MenuBarItem>
    </Show>
  );
}
