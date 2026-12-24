/* @refresh reload */
import "@/index.css";
import { IconTypes } from "solid-icons";
import { FaSolidCheck, FaSolidGear } from "solid-icons/fa";
import { For, Show } from "solid-js";
import { Dynamic, render } from "solid-js/web";
import { createPopup } from "@components/popup-menu";
import {
  CURRENT_POWER_MODE_KEY,
  POWER_MODE_MENU,
  POWER_MODES,
  PowerMenuChoice,
} from "@components/power-modes";

render(() => <PowerModeMenu />, document.getElementById("root")!);

/** Properties of {@link MenuEntry}. */
type MenuEntryProps = {
  /** Icon before the text. */
  icon: IconTypes;
  /** Text of the entry. */
  text: string;
  /** Whether the entry is the current choice; omit if it is not a choice. */
  checked?: boolean;
  /** Called when the entry is clicked. */
  onSelect: () => void;
};

/** One line of the menu. */
function MenuEntry(props: MenuEntryProps) {
  return (
    <button
      type="button"
      role={props.checked === undefined ? "menuitem" : "menuitemradio"}
      aria-checked={props.checked}
      class="flex w-full items-center gap-2.5 rounded-md px-2.5 cursor-default hover:bg-gruvbox-text/15 active:bg-gruvbox-text/30"
      style={{ height: `${POWER_MODE_MENU.rowHeight}px` }}
      onClick={() => props.onSelect()}
    >
      <Dynamic component={props.icon} class="h-4 w-4 shrink-0" />
      <span class="grow text-left">{props.text}</span>
      <Show when={props.checked}>
        <FaSolidCheck class="h-3 w-3 shrink-0" />
      </Show>
    </button>
  );
}

/** Menu to choose the Windows power mode or open the power settings. */
function PowerModeMenu() {
  const close = createPopup<PowerMenuChoice>(POWER_MODE_MENU.name);
  const current = localStorage.getItem(CURRENT_POWER_MODE_KEY);

  return (
    <div
      role="menu"
      class="h-full rounded-xl border border-gruvbox-muted bg-gruvbox-base text-gruvbox-text select-none"
      style={{ padding: `${POWER_MODE_MENU.padding - 1}px` }}
      onContextMenu={(event) => event.preventDefault()}
    >
      <For each={POWER_MODES}>
        {({ id, name, icon }) => (
          <MenuEntry
            icon={icon}
            text={name}
            checked={id === current}
            onSelect={() => void close({ modeId: id })}
          />
        )}
      </For>
      <div
        class="flex items-center px-2.5"
        style={{ height: `${POWER_MODE_MENU.separatorHeight}px` }}
      >
        <div class="h-px w-full bg-gruvbox-muted" />
      </div>
      <MenuEntry
        icon={FaSolidGear}
        text="Power settings…"
        onSelect={() => void close("settings")}
      />
    </div>
  );
}
