/**
 * How long after closing a surface still counts as open, in milliseconds.
 * Pressing a bar item takes focus from the open surface, which can close it just
 * before the press reaches the page.
 */
const JUST_CLOSED_MS = 300;

/** Menu, flyout or window that a bar item opened. */
interface Surface {
  /** Settles when the surface has closed. */
  closed: Promise<unknown>;
  /** When it closed in epoch milliseconds, Infinity while it is open. */
  closedAt: number;
}

/** Latest surface opened per id. */
const surfaces = new Map<string, Surface>();

/** Ids of the surfaces that were open when the mouse was last pressed. */
let openAtPress = new Set<string>();

window.addEventListener(
  "pointerdown",
  () => {
    const threshold = Date.now() - JUST_CLOSED_MS;
    openAtPress = new Set(
      [...surfaces]
        .filter(([, { closedAt }]) => closedAt > threshold)
        .map(([id]) => id),
    );
  },
  { capture: true },
);

/**
 * Handles a click on the item of a surface: opens the surface, or leaves it
 * closed if it was open when the mouse was pressed.
 * @param id - Identifies the surface.
 * @param open - Opens it; the promise must settle once it has closed.
 * @param close - Closes it if losing focus did not. Receives the promise
 * returned by `open`.
 */
export async function toggleSurface<T>(
  id: string,
  open: () => Promise<T>,
  close?: (closed: Promise<T>) => Promise<void>,
): Promise<void> {
  const previous = surfaces.get(id);
  try {
    if (previous && openAtPress.delete(id)) {
      surfaces.delete(id);
      await close?.(previous.closed as Promise<T>);
      return;
    }
    const surface: Surface = { closed: open(), closedAt: Infinity };
    surfaces.set(id, surface);
    await surface.closed.finally(() => {
      surface.closedAt = Date.now();
    });
  } catch (e) {
    console.error(`[Surfaces] ${id} failed:`, e);
  }
}
