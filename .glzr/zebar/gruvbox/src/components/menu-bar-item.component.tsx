import { JSX, ParentComponent } from "solid-js";
import { ClassNameValue, twMerge } from "tailwind-merge";

/** Properties of {@link MenuBarItem}. */
export type MenuBarItemProps = {
  /** Tooltip, also used as the accessible name. */
  label: string;
  /** Extra classes for the button. */
  class?: ClassNameValue;
  /** Called on a left click. */
  onActivate?: (event: MouseEvent & { currentTarget: HTMLButtonElement }) => void;
  /** Called on a right click. */
  onSecondaryActivate?: () => void;
  /** Called when the mouse wheel is turned over the item. */
  onWheel?: JSX.EventHandler<HTMLButtonElement, WheelEvent>;
};

/**
 * Clickable menu bar entry that highlights on hover and press, like the items
 * of the macOS menu bar.
 */
export const MenuBarItem: ParentComponent<MenuBarItemProps> = (props) => (
  <button
    type="button"
    title={props.label}
    aria-label={props.label}
    class={twMerge(
      "h-[22px] px-2 inline-flex shrink-0 items-center gap-1.5 rounded-full whitespace-nowrap leading-none cursor-default",
      "transition-colors hover:bg-gruvbox-text/15 active:bg-gruvbox-text/30",
      props.class,
    )}
    onClick={(event) => props.onActivate?.(event)}
    onContextMenu={(event) => {
      event.preventDefault();
      event.stopPropagation();
      props.onSecondaryActivate?.();
    }}
    onWheel={(event) => {
      const { onWheel } = props;
      if (typeof onWheel === "function") onWheel(event);
    }}
  >
    {props.children}
  </button>
);
