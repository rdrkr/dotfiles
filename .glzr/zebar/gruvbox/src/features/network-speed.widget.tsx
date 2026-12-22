import { FaSolidArrowDown, FaSolidArrowUp } from "solid-icons/fa";
import { For } from "solid-js";
import { Dynamic } from "solid-js/web";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** SI unit thresholds for human-readable byte formatting. */
const SI_UNITS = [
  { threshold: 1e9, unit: "GB" },
  { threshold: 1e6, unit: "MB" },
  { threshold: 1e3, unit: "KB" },
] as const;

/**
 * Converts a bytes-per-second value into a human-readable SI string.
 * @param bytesPerSec - Raw speed in bytes per second.
 * @returns Formatted string like "1.5 MB/s".
 */
function formatSpeed(bytesPerSec: number): string {
  for (const { threshold, unit } of SI_UNITS) {
    if (bytesPerSec >= threshold) {
      return `${(bytesPerSec / threshold).toFixed(1)} ${unit}/s`;
    }
  }
  return `${bytesPerSec.toFixed(0)} B/s`;
}

/** Speeds to show, in display order. */
const SPEEDS = [
  { key: "downloadSpeed", icon: FaSolidArrowDown },
  { key: "uploadSpeed", icon: FaSolidArrowUp },
] as const;

/** Current download and upload speeds; opens the network settings. */
export function NetworkSpeedWidget() {
  const providers = useProviders();

  return (
    <MenuBarItem
      label="Network speed"
      class="gap-2 tabular-nums"
      onActivate={() => runBarAction("network")}
    >
      <For each={SPEEDS}>
        {({ key, icon }) => (
          // The fixed width keeps the other items still when the speed changes.
          <span class="flex w-[80px] items-center gap-1">
            <Dynamic component={icon} class="w-3 h-3" />
            {formatSpeed(providers.system?.[key] ?? 0)}
          </span>
        )}
      </For>
    </MenuBarItem>
  );
}
