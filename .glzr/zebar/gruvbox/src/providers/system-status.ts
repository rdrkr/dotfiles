import { shellSpawn } from "zebar";
import { scriptsDirectory } from "@providers/bar-actions";

/** Handle of a running shell command. */
type ShellProcess = Awaited<ReturnType<typeof shellSpawn<string>>>;

/** Delay before the status script is started again after it ended. */
const RESTART_DELAY_MS = 5_000;

/** Status line written by `scripts/system-status.ps1`. */
interface StatusLine {
  /** Total bytes received across all interfaces, null if unreadable. */
  received: number | null;
  /** Total bytes sent across all interfaces, null if unreadable. */
  sent: number | null;
  /** Wi-Fi connection, null if unreadable. */
  wifi: WifiStatus | null;
  /** Bluetooth radio, null if unreadable. */
  bluetooth: BluetoothStatus | null;
  /** GUID of the Windows power mode, null if unreadable. */
  powerMode: string | null;
}

/** Wi-Fi connection state. */
export interface WifiStatus {
  /** Name of the connected network, null when not connected. */
  ssid: string | null;
  /** Signal strength from 0 to 5. */
  bars: number;
}

/** Bluetooth radio state. */
export interface BluetoothStatus {
  /** Whether the radio is on, null when there is no radio. */
  on: boolean | null;
  /** Names of the connected devices. */
  devices: string[];
}

/** Network, Bluetooth and power mode status shown in the bar. */
export interface SystemStatus {
  /** Download speed in bytes per second. */
  downloadSpeed: number;
  /** Upload speed in bytes per second. */
  uploadSpeed: number;
  /** Wi-Fi connection, null if unreadable. */
  wifi: WifiStatus | null;
  /** Bluetooth radio, null if unreadable. */
  bluetooth: BluetoothStatus | null;
  /** GUID of the Windows power mode, null if unreadable. */
  powerMode: string | null;
}

/**
 * Computes the speed between two readings of a byte counter.
 * @param current - Latest counter value.
 * @param previous - Counter value of the reading before it.
 * @param elapsedMs - Time between both readings, in milliseconds.
 * @returns Bytes per second; 0 when unknown or when the counter was reset.
 */
function speedBetween(
  current: number | null | undefined,
  previous: number | null | undefined,
  elapsedMs: number,
): number {
  if (current == null || previous == null || elapsedMs <= 0) return 0;
  return (Math.max(0, current - previous) / elapsedMs) * 1000;
}

/**
 * Runs the status script and reports what it reads, restarting it if it ends.
 * @param onStatus - Called with every status.
 * @returns Function that stops the script.
 */
export function watchSystemStatus(
  onStatus: (status: SystemStatus) => void,
): () => void {
  let process: ShellProcess | undefined;
  let previous: { line: StatusLine; at: number } | undefined;
  let isStopped = false;

  /** Parses a line of output and reports it as a status. */
  function handleLine(text: string) {
    if (!text.trim()) return;
    try {
      const line = JSON.parse(text) as StatusLine;
      const at = Date.now();
      const elapsedMs = previous ? at - previous.at : 0;
      onStatus({
        downloadSpeed: speedBetween(line.received, previous?.line.received, elapsedMs),
        uploadSpeed: speedBetween(line.sent, previous?.line.sent, elapsedMs),
        wifi: line.wifi,
        bluetooth: line.bluetooth,
        powerMode: line.powerMode,
      });
      previous = { line, at };
    } catch (e) {
      console.error("[SystemStatus] unreadable line:", text, e);
    }
  }

  /** Schedules another start unless the watcher was stopped. */
  function restartLater() {
    if (!isStopped) setTimeout(start, RESTART_DELAY_MS);
  }

  /** Starts the script. */
  async function start() {
    if (isStopped) return;
    try {
      process = await shellSpawn(
        "powershell",
        ["-NoProfile", "-ExecutionPolicy", "Bypass", "-File", "system-status.ps1"],
        { cwd: scriptsDirectory() },
      );
      process.onStdout(handleLine);
      process.onStderr((text) => console.error("[SystemStatus]", text));
      process.onExit(restartLater);
      if (isStopped) process.kill();
    } catch (e) {
      console.error("[SystemStatus] could not start:", e);
      restartLater();
    }
  }

  /** Ends the watcher and its script. */
  function stop() {
    isStopped = true;
    process?.kill();
  }

  // Reloading the page skips Solid's cleanup and would leave the script behind.
  window.addEventListener("pagehide", stop);
  void start();

  return () => {
    window.removeEventListener("pagehide", stop);
    stop();
  };
}
