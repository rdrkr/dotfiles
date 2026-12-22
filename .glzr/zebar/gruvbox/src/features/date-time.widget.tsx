import { MenuBarItem } from "@components/menu-bar-item.component";
import { runBarAction } from "@providers/bar-actions";
import { useProviders } from "@providers/index";

/** Clock that opens the notification center and calendar. */
export function DateTimeWidget() {
  const providers = useProviders();

  return (
    <MenuBarItem
      label="Notifications and calendar"
      class="text-gruvbox-mint"
      onActivate={() => runBarAction("notifications")}
    >
      {providers.date?.formatted}
    </MenuBarItem>
  );
}
