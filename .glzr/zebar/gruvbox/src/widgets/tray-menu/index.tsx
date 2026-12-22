/* @refresh reload */
import "@/index.css";
import { emit, listen } from "@tauri-apps/api/event";
import { createSignal, For, onCleanup, onMount } from "solid-js";
import { render } from "solid-js/web";
import { createProvider, currentWidget, SystrayOutput } from "zebar";
import {
  TRAY_MENU,
  TRAY_MENU_EVENTS,
  trayApps,
} from "@components/tray-menu";

render(() => <TrayMenu />, document.getElementById("root")!);

/** Closes the menu and tells the bar. */
async function closeMenu() {
  await emit(TRAY_MENU_EVENTS.closed);
  await currentWidget().close();
}

/**
 * Grid of the apps in the system tray, named by their tooltips. Left and
 * right clicks are passed on to the app's own tray icon. Closes when it loses
 * focus, on Escape and when the bar asks for it.
 */
function TrayMenu() {
  const [tray, setTray] = createSignal<SystrayOutput>();

  // The bar uses this same provider, so it must not be stopped from here.
  createProvider({ type: "systray" }).onOutput(setTray);

  /** Passes a click on to a tray icon, then closes the menu. */
  async function forward(click: Promise<void> | undefined) {
    try {
      await click;
    } catch (e) {
      console.error("[TrayMenu] click failed:", e);
    }
    await closeMenu();
  }

  onMount(() => {
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") void closeMenu();
    };
    void listen(TRAY_MENU_EVENTS.close, closeMenu);
    window.addEventListener("blur", closeMenu);
    window.addEventListener("keydown", onKeyDown);
    onCleanup(() => {
      window.removeEventListener("blur", closeMenu);
      window.removeEventListener("keydown", onKeyDown);
    });
  });

  return (
    <div
      class="h-full flex flex-wrap content-start overflow-y-auto [scrollbar-width:none] rounded-xl border border-gruvbox-muted bg-gruvbox-base text-gruvbox-text select-none"
      style={{ padding: `${TRAY_MENU.padding - 1}px` }}
      onContextMenu={(event) => event.preventDefault()}
    >
      <For
        each={trayApps(tray()?.icons)}
        fallback={<div class="m-auto">No running apps</div>}
      >
        {(icon) => (
          <button
            type="button"
            title={icon.tooltip}
            aria-label={icon.tooltip}
            class="flex items-center justify-center rounded-md cursor-default hover:bg-gruvbox-text/15 active:bg-gruvbox-text/30"
            style={{
              width: `${TRAY_MENU.cellSize}px`,
              height: `${TRAY_MENU.cellSize}px`,
            }}
            onClick={() => void forward(tray()?.onLeftClick(icon.id))}
            onContextMenu={() => void forward(tray()?.onRightClick(icon.id))}
          >
            <img src={icon.iconUrl} alt="" class="h-[18px] w-[18px]" />
          </button>
        )}
      </For>
    </div>
  );
}
