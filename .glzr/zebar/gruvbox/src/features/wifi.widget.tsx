import { BsWifi, BsWifi1, BsWifi2, BsWifiOff } from "solid-icons/bs";
import { Dynamic } from "solid-js/web";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** Icons by the lowest signal strength they stand for, strongest first. */
const SIGNAL_ICONS = [
  { minBars: 4, icon: BsWifi },
  { minBars: 2, icon: BsWifi2 },
  { minBars: 0, icon: BsWifi1 },
];

/** Wi-Fi signal; opens the list of available networks. */
export function WifiWidget() {
  const providers = useProviders();
  const ssid = () => providers.system?.wifi?.ssid;
  const icon = () => {
    const bars = providers.system?.wifi?.bars ?? 0;
    return ssid()
      ? SIGNAL_ICONS.find(({ minBars }) => bars >= minBars)?.icon
      : BsWifiOff;
  };

  return (
    <MenuBarItem
      label={ssid() ? `Wi-Fi: ${ssid()}` : "Wi-Fi: not connected"}
      onActivate={() => runBarAction("wifi")}
    >
      <Dynamic component={icon()} class="w-4 h-4" />
    </MenuBarItem>
  );
}
