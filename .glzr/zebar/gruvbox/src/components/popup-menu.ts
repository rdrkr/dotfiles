import { emit, listen, once } from "@tauri-apps/api/event";
import { currentMonitor } from "@tauri-apps/api/window";
import { onCleanup, onMount } from "solid-js";
import { currentWidget, startWidget } from "zebar";
import { toggleSurface } from "@providers/surfaces";

/** Distance of popup menus from the top of the screen, in pixels. */
const POPUP_TOP = 44;

/** Size of a popup menu, in pixels. */
export interface PopupSize {
  /** Outer width. */
  width: number;
  /** Outer height. */
  height: number;
}

/**
 * Names the events exchanged between the bar and a popup menu, which is its own
 * window.
 * @param name - Widget name of the popup in `zpack.json`.
 */
const popupEvents = (name: string) => ({
  /** Sent by the bar to close the menu. */
  close: `${name}:close`,
  /** Sent by the menu when it closes, with the user's choice if any. */
  closed: `${name}:closed`,
});

/**
 * Opens a popup menu with its right edge aligned to a bar item's.
 * @param name - Widget name of the popup in `zpack.json`.
 * @param item - Bar item the menu belongs to.
 * @param size - Size of the menu.
 * @returns Promise that resolves when the menu closes, with the user's choice.
 */
async function openPopup<T>(
  name: string,
  item: HTMLElement,
  { width, height }: PopupSize,
): Promise<T | null> {
  const closed = Promise.withResolvers<T | null>();
  await once<T | null>(popupEvents(name).closed, ({ payload }) =>
    closed.resolve(payload),
  );

  const left = Math.max(0, item.getBoundingClientRect().right - width);
  const monitor = (await currentMonitor())?.name;

  await startWidget(name, {
    anchor: "top_left",
    offsetX: `${Math.round(left)}px`,
    offsetY: `${POPUP_TOP}px`,
    width: `${width}px`,
    height: `${height}px`,
    monitorSelection: monitor
      ? { type: "name", match: monitor }
      : { type: "primary" },
    dockToEdge: { enabled: false, edge: null, windowMargin: "0px" },
  });
  return closed.promise;
}

/**
 * Opens the popup menu of a bar item, or closes it if it is open.
 * @param name - Widget name of the popup in `zpack.json`.
 * @param item - Bar item the menu belongs to.
 * @param size - Size of the menu.
 * @param onChoice - Called with what the user chose, if anything.
 */
export async function togglePopup<T>(
  name: string,
  item: HTMLElement,
  size: PopupSize,
  onChoice?: (choice: T) => Promise<void>,
): Promise<void> {
  let choice: T | null = null;
  await toggleSurface(
    name,
    async () => {
      choice = await openPopup<T>(name, item, size);
    },
    () => emit(popupEvents(name).close),
  );
  if (choice !== null) await onChoice?.(choice);
}

/**
 * Makes the current window behave as a popup menu: it closes when it loses
 * focus, on Escape and when the bar asks for it.
 * @returns Function that closes the menu, passing the user's choice to the bar.
 */
export function createPopup<T>(name: string): (choice?: T) => Promise<void> {
  const events = popupEvents(name);
  let isClosing = false;

  /** Tells the bar that the menu closes, then closes it. */
  async function close(choice?: T) {
    if (isClosing) return;
    isClosing = true;
    await emit(events.closed, choice ?? null);
    await currentWidget().close();
  }

  onMount(() => {
    const dismiss = () => void close();
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") dismiss();
    };
    void listen(events.close, dismiss);
    window.addEventListener("blur", dismiss);
    window.addEventListener("keydown", onKeyDown);
    onCleanup(() => {
      window.removeEventListener("blur", dismiss);
      window.removeEventListener("keydown", onKeyDown);
    });
  });

  return close;
}
