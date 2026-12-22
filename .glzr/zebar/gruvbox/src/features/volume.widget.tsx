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

/** Volume change per pixel of scrolling, in percent. */
const VOLUME_PER_PIXEL = 0.015;

/** Pause after which scrolling starts from the device's volume again, in ms. */
const SCROLL_PAUSE_MS = 500;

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

  let scroll = { target: 0, at: 0 };

  /**
   * Changes the volume by the distance scrolled. The target is tracked here
   * because fast scrolling outpaces the volume the device reports back.
   */
  function changeVolume(event: WheelEvent) {
    const now = Date.now();
    const from =
      now - scroll.at < SCROLL_PAUSE_MS ? scroll.target : device()?.volume ?? 0;
    const target = from - event.deltaY * VOLUME_PER_PIXEL;
    scroll = { target: Math.min(100, Math.max(0, target)), at: now };
    void providers.audio?.setVolume(scroll.target);
  }

  return (
    <Show when={device()}>
      <MenuBarItem
        label={`${device()?.name}: ${isMuted() ? "muted" : `${volume()}%`}`}
        onActivate={() => runBarAction("sound")}
        onSecondaryActivate={() => providers.audio?.setMute(!isMuted())}
        onWheel={changeVolume}
      >
        <Dynamic component={icon()} class="w-5 h-5" />
      </MenuBarItem>
    </Show>
  );
}
