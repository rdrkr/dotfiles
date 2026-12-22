/* @refresh reload */
import "@/index.css";
import { render } from "solid-js/web";
import { motion } from "solid-motionone";
import { ProvidersProvider } from "@providers/index";
import { Group } from "@components/group.component";
import { ReorderableItems } from "@components/reorderable-items.component";
import { MediaWidget } from "@features/media.widget";
import { StartMenuWidget } from "@features/start-menu.widget";
import { WeatherWidget } from "@features/weather.widget";
import { WifiWidget } from "@features/wifi.widget";
import { BluetoothWidget } from "@features/bluetooth.widget";
import { VolumeWidget } from "@features/volume.widget";
import { TrayMenuButton } from "@features/tray-menu-button.widget";
import { KeyboardLayoutWidget } from "@features/keyboard-layout.widget";
import { DateTimeWidget } from "@features/date-time.widget";
import { BatteryWidget } from "@features/battery.widget";
import { NetworkSpeedWidget } from "@features/network-speed.widget";
import { onMount } from "solid-js";
import { WorkspacesGlazewmWidget } from "@/features/workspaces.glazewm.widget";
import { FocusedWindowTitleGlazewmWidget } from "@/features/focused-window-title.glazewm.widget";
motion;

/** Items on the right of the bar by id, in their default order. */
const STATUS_ITEMS = {
  tray: TrayMenuButton,
  network: NetworkSpeedWidget,
  weather: WeatherWidget,
  volume: VolumeWidget,
  bluetooth: BluetoothWidget,
  wifi: WifiWidget,
  keyboard: KeyboardLayoutWidget,
  battery: BatteryWidget,
  clock: DateTimeWidget,
};

render(() => <App />, document.getElementById("root")!);

export function LeftGroup() {
  return (
    <Group
      animationOptions={{
        initial: {
          x: "-200%",
        },
        animate: {
          x: 0,
        },
        transition: {
          duration: 2.0,
        },
      }}
      class="justify-self-start justify-start gap-1.5 pl-1.5"
    >
      <StartMenuWidget />
      <WorkspacesGlazewmWidget />
      <MediaWidget />
    </Group>
  );
}

export function CenterGroup() {
  return (
    <Group
      animationOptions={{
        initial: {
          y: "-200%",
        },
        animate: {
          y: 0,
        },
        transition: {
          duration: 2.0,
        },
      }}
      class="justify-self-center"
    >
      <FocusedWindowTitleGlazewmWidget />
    </Group>
  );
}

export function RightGroup() {
  return (
    <Group
      animationOptions={{
        initial: {
          x: "200%",
        },
        animate: {
          x: 0,
        },
        transition: {
          duration: 2.0,
        },
      }}
      class="justify-self-end justify-end gap-0 px-1"
    >
      <ReorderableItems items={STATUS_ITEMS} storageKey="status-item-order" />
    </Group>
  );
}

function App() {
  onMount(() => {
    setTimeout(() => {
      for (let i = 0; i < document.styleSheets.length; i++) {
        if (document.styleSheets[i]?.href?.includes("/__zebar/normalize.css")) {
          document.styleSheets[i]!.disabled = true;
        }
      }
    }, 2000);
  });
  return (
    <ProvidersProvider>
      <div class="h-full grid grid-cols-3 px-[16px] items-end">
        <LeftGroup />
        <CenterGroup />
        <RightGroup />
      </div>
    </ProvidersProvider>
  );
}
