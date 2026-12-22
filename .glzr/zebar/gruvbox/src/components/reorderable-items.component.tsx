import { Component, createMemo, createSignal, For } from "solid-js";
import { Dynamic } from "solid-js/web";
import { createStoredSignal } from "@components/signal-storage.hook";

/** Properties of {@link ReorderableItems}. */
export type ReorderableItemsProps = {
  /** Items by id, in their default order. */
  items: Record<string, Component>;
  /** localStorage key under which the chosen order is kept. */
  storageKey: string;
};

/**
 * Applies a stored order to the items that exist now. Items the stored order
 * does not know yet go to their default position.
 * @param stored - Ids in the order the user chose.
 * @param defaults - Ids of all items in their default order.
 */
function mergeOrder(stored: string[], defaults: string[]): string[] {
  return defaults.reduce(
    (order, id, index) =>
      order.includes(id) ? order : order.toSpliced(index, 0, id),
    stored.filter((id) => defaults.includes(id)),
  );
}

/**
 * Finds where to insert an item so its center ends up closest to the pointer.
 * @param otherWidths - Widths of the other items, in display order.
 * @param width - Width of the dragged item.
 * @param offset - Pointer position from the start of the row.
 */
function insertionIndex(
  otherWidths: number[],
  width: number,
  offset: number,
): number {
  let start = 0;
  const distances = [...otherWidths, 0].map((otherWidth) => {
    const distance = Math.abs(start + width / 2 - offset);
    start += otherWidth;
    return distance;
  });
  return distances.indexOf(Math.min(...distances));
}

/**
 * Row of items that can be rearranged by dragging them with Cmd held, as in the
 * macOS menu bar. The order is remembered.
 *
 * komorebic-hotkeys.ahk turns Cmd (Win) + drag into Ctrl + drag, so that is what
 * arrives here.
 */
export function ReorderableItems(props: ReorderableItemsProps) {
  const [stored, setStored] = createStoredSignal<string[]>(
    [],
    () => props.storageKey,
  );
  const order = createMemo(() => mergeOrder(stored(), Object.keys(props.items)));
  const [dragged, setDragged] = createSignal<string>();
  let row!: HTMLDivElement;
  let isClickBlocked = false;

  /** Starts a drag when Cmd is held; other presses are left to the item. */
  function startDrag(event: PointerEvent) {
    isClickBlocked = event.button === 0 && (event.ctrlKey || event.metaKey);
    if (!isClickBlocked) return;
    const index = [...row.children].findIndex((element) =>
      element.contains(event.target as Node),
    );
    setDragged(order()[index]);
    // Captured by the row because moving an item's element would release it.
    row.setPointerCapture(event.pointerId);
  }

  /** Moves the dragged item to the pointer. */
  function drag(event: PointerEvent) {
    const id = dragged();
    if (!id) return;
    const widths = [...row.children].map(
      (element) => element.getBoundingClientRect().width,
    );
    const from = order().indexOf(id);
    const to = insertionIndex(
      widths.toSpliced(from, 1),
      widths[from] ?? 0,
      event.clientX - row.getBoundingClientRect().left,
    );
    if (to !== from) setStored(order().toSpliced(from, 1).toSpliced(to, 0, id));
  }

  /** Ends the drag. */
  const endDrag = () => setDragged(undefined);

  return (
    <div
      ref={row}
      class="flex h-full items-center"
      onPointerDown={startDrag}
      onPointerMove={drag}
      onPointerUp={endDrag}
      onLostPointerCapture={endDrag}
      on:click={{
        capture: true,
        handleEvent: (event) => {
          if (isClickBlocked) event.stopPropagation();
        },
      }}
    >
      <For each={order()}>
        {(id) => (
          <div
            class="flex shrink-0 rounded-full"
            classList={{ "bg-gruvbox-text/30": dragged() === id }}
          >
            <Dynamic component={props.items[id]} />
          </div>
        )}
      </For>
    </div>
  );
}
