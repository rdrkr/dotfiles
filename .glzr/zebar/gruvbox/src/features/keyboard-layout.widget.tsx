import { FaSolidKeyboard } from "solid-icons/fa";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** Current input language; opens a menu to switch to another one. */
export function KeyboardLayoutWidget() {
  const providers = useProviders();

  return (
    <MenuBarItem
      label="Input language"
      class="text-gruvbox-lavender italic"
      onActivate={() => runBarAction("language")}
    >
      <FaSolidKeyboard class="w-4 h-4" />
      {providers.keyboard?.layout.split("-")[0]}
    </MenuBarItem>
  );
}
