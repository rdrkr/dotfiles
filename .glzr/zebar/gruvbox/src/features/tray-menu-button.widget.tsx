import { BsThreeDots } from "solid-icons/bs";
import { MenuBarItem } from "@components/menu-bar-item.component";
import { togglePopup } from "@components/popup-menu";
import { TRAY_MENU, trayApps, trayMenuSize } from "@components/tray-menu";
import { useProviders } from "@providers/index";

/** "..." button that opens a menu with the apps in the system tray. */
export function TrayMenuButton() {
  const providers = useProviders();
  const menuSize = () => trayMenuSize(trayApps(providers.tray?.icons).length);

  return (
    <MenuBarItem
      label="Running apps"
      onActivate={({ currentTarget }) =>
        void togglePopup(TRAY_MENU.name, currentTarget, menuSize())
      }
    >
      <BsThreeDots class="w-4 h-4" />
    </MenuBarItem>
  );
}
