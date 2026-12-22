import {
  BsVolumeDownFill,
  BsVolumeMuteFill,
  BsVolumeOffFill,
  BsVolumeUpFill,
} from "solid-icons/bs";
import { Show } from "solid-js";
import { Dynamic } from "solid-js/web";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** Volume change per mouse wheel step, in percent. */
const WHEEL_STEP = 2;

/** Icons by the lowest volume they stand for, loudest first. */
const VOLUME_ICONS = [
  { minVolume: 50, icon: BsVolumeUpFill },
  { minVolume: 1, icon: BsVolumeDownFill },
  { minVolume: 0, icon: BsVolumeOffFill },
];

/**
 * Volume of the default output. A click opens the sound output panel, a right
 * click toggles mute and the mouse wheel changes the volume.
 */
export function VolumeWidget() {
  const providers = useProviders();
  const device = () => providers.audio?.defaultPlaybackDevice;
  const volume = () => Math.round(device()?.volume ?? 0);
  const isMuted = () => device()?.isMuted ?? false;
  const icon = () =>
    isMuted()
      ? BsVolumeMuteFill
      : VOLUME_ICONS.find(({ minVolume }) => volume() >= minVolume)?.icon;

  return (
    <Show when={device()}>
      <MenuBarItem
        label={`${device()?.name}: ${isMuted() ? "muted" : `${volume()}%`}`}
        onActivate={() => runBarAction("sound")}
        onSecondaryActivate={() => providers.audio?.setMute(!isMuted())}
        onWheel={(event) => {
          const target = volume() - Math.sign(event.deltaY) * WHEEL_STEP;
          void providers.audio?.setVolume(Math.min(100, Math.max(0, target)));
        }}
      >
        <Dynamic component={icon()} class="w-5 h-5" />
      </MenuBarItem>
    </Show>
  );
}
