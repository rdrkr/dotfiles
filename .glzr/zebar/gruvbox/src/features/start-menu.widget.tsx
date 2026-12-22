import { FaBrandsMicrosoft } from "solid-icons/fa";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";

/**
 * Windows logo. A click opens the Start menu, a right click the power user
 * menu (Win+X).
 */
export function StartMenuWidget() {
  return (
    <MenuBarItem
      label="Start"
      onActivate={() => runBarAction("start")}
      onSecondaryActivate={() => runBarAction("power-menu")}
    >
      <FaBrandsMicrosoft class="w-4 h-4 text-gruvbox-watermelon" />
    </MenuBarItem>
  );
}
