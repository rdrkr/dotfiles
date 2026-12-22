import { createProvider, KomorebiOutput, KomorebiProvider, shellExec } from "zebar";

/** Pause between two checks of the subscription, in milliseconds. */
const CHECK_INTERVAL_MS = 5_000;

/** How long komorebi gets to answer a check, in milliseconds. */
const REPLY_TIMEOUT_MS = 2_000;

/** Resolves after the given number of milliseconds. */
const delay = (ms: number) =>
  new Promise<void>((resolve) => setTimeout(resolve, ms));

/**
 * Subscribes zebar's existing socket to komorebi again, which makes komorebi
 * push its current state to it.
 * @returns Whether komorebi accepted the request.
 */
async function requestState(): Promise<boolean> {
  try {
    const result = await shellExec("komorebic", [
      "subscribe-socket",
      "zebar.sock",
    ]);
    return result.code === 0;
  } catch {
    return false;
  }
}

/**
 * Follows komorebi's state and keeps doing so when the subscription is lost.
 *
 * komorebi silently drops a subscriber once it fails to connect to its socket,
 * and forgets all of them when it restarts. Subscribing again is harmless while
 * the subscription is alive and repairs it when it is not, so that is done
 * periodically. The provider is only recreated when no state arrives in reply:
 * every restart leaks a listener thread in zebar and briefly removes the
 * socket, which is itself a way to get dropped.
 *
 * @param onOutput - Called with every state komorebi reports.
 * @returns Function that ends the connection.
 */
export function connectKomorebi(
  onOutput: (output: KomorebiOutput) => void,
): () => void {
  let provider: KomorebiProvider;
  let lastReplyAt = 0;
  let isStopped = false;

  /** Creates the provider and starts forwarding its output. */
  function connect() {
    provider = createProvider({ type: "komorebi" });
    provider.onOutput((output) => {
      lastReplyAt = Date.now();
      onOutput(output);
    });
    provider.onError((error) => {
      lastReplyAt = Date.now();
      console.error("[Komorebi] provider error:", error);
    });
  }

  /** Stops the provider, which fails if another bar already stopped it. */
  const disconnect = () => provider.stop().catch(() => undefined);

  /** Checks the subscription until the connection is ended. */
  async function watch() {
    while (!isStopped) {
      await delay(CHECK_INTERVAL_MS);
      const requestedAt = Date.now();
      const isRequested = await requestState();
      await delay(REPLY_TIMEOUT_MS);

      if (!isStopped && isRequested && lastReplyAt < requestedAt) {
        console.warn("[Komorebi] no reply, reconnecting");
        await disconnect();
        if (!isStopped) connect();
      }
    }
  }

  connect();
  void watch();

  return () => {
    isStopped = true;
    void disconnect();
  };
}
