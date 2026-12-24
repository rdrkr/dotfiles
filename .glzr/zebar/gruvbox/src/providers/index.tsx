import * as zebar from "zebar";
import { createStore } from "solid-js/store";
import { onCleanup, onMount, useContext } from "solid-js";
import { createContext, ParentProps } from "solid-js";
import { connectKomorebi } from "@providers/komorebi-connection";
import { SystemStatus, watchSystemStatus } from "@providers/system-status";

/**
 * Provider group for the built-in system providers.
 *
 * Komorebi is intentionally NOT part of this group: it has its own connection
 * (see {@link connectKomorebi}) that recovers from a lost subscription.
 */
export const providers = zebar.createProviderGroup({
  audio: { type: "audio" },
  weather: { type: "weather" },
  date: { type: "date", formatting: "EEE d MMM HH:mm" },
  keyboard: { type: "keyboard" },
  media: { type: "media" },
  tray: { type: "systray" },
  battery: { type: "battery" },
});

/**
 * Combined provider output type: the system provider group outputs plus the
 * window manager's state and the network, Bluetooth and power mode status.
 */
export type Providers = Partial<typeof providers.outputMap> & {
  /** Komorebi's monitors and workspaces. */
  komorebi?: zebar.KomorebiOutput;
  /** Network speed, Wi-Fi, Bluetooth and power mode. */
  system?: SystemStatus;
};

/** Solid context carrying the reactive provider store. */
export const ProvidersContext = createContext<Providers>(providers.outputMap);

/**
 * Returns the current provider outputs from context.
 */
export function useProviders() {
  return useContext(ProvidersContext);
}

/**
 * Wraps children with provider context, initializing all providers and
 * forwarding their outputs into a reactive store.
 */
export function ProvidersProvider(props: ParentProps) {
  const [output, setOutput] = createStore<Providers>(providers.outputMap);

  onMount(() => {
    providers.onOutput((outputMap) => setOutput(outputMap));
    const disconnect = [
      connectKomorebi((komorebi) => setOutput({ komorebi })),
      watchSystemStatus((system) => setOutput({ system })),
    ];

    onCleanup(() => {
      disconnect.forEach((stop) => stop());
      providers.stopAll();
    });
  });

  return (
    <ProvidersContext.Provider value={output}>
      {props.children}
    </ProvidersContext.Provider>
  );
}
