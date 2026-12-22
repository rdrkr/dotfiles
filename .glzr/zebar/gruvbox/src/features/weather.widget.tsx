import { FaSolidSun } from "solid-icons/fa";
import { Show } from "solid-js";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** Outside temperature; opens the Windows widgets board. */
export function WeatherWidget() {
  const providers = useProviders();

  return (
    <Show when={providers.weather}>
      {(weather) => (
        <MenuBarItem label="Weather" onActivate={() => runBarAction("weather")}>
          <FaSolidSun class="w-3.5 h-3.5" />
          {Math.round(weather().celsiusTemp)}°
        </MenuBarItem>
      )}
    </Show>
  );
}
