import { TbBluetooth, TbBluetoothConnected, TbBluetoothOff } from "solid-icons/tb";
import { Show } from "solid-js";
import { Dynamic } from "solid-js/web";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/**
 * Bluetooth state with the connected devices in its tooltip; opens the
 * Bluetooth settings. Hidden on machines without a Bluetooth radio.
 */
export function BluetoothWidget() {
  const providers = useProviders();
  const isOn = () => providers.system?.bluetooth?.on ?? null;
  const devices = () => providers.system?.bluetooth?.devices ?? [];

  /** Icon and description for the current state. */
  const state = () => {
    if (!isOn()) return { icon: TbBluetoothOff, text: "off" };
    return devices().length > 0
      ? { icon: TbBluetoothConnected, text: devices().join(", ") }
      : { icon: TbBluetooth, text: "on" };
  };

  return (
    <Show when={isOn() !== null}>
      <MenuBarItem
        label={`Bluetooth: ${state().text}`}
        onActivate={() => runBarAction("bluetooth")}
      >
        <Dynamic component={state().icon} class="w-4 h-4" />
      </MenuBarItem>
    </Show>
  );
}
