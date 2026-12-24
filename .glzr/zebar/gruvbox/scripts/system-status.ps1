<#
.SYNOPSIS
Streams network, Bluetooth and power mode status to the menu bar.

.DESCRIPTION
Writes one compact JSON object per line to stdout every -IntervalMs:

  received, sent       cumulative bytes over all active network interfaces
  wifi.ssid            connected network, null when not on Wi-Fi
  wifi.bars            signal strength from 0 to 5
  bluetooth.on         whether the Bluetooth radio is on, null without a radio
  bluetooth.devices    names of the connected devices
  powerMode            GUID of the power mode for the power source in use

One resident process replaces starting PowerShell on every poll. It ends when
the bar that started it does.

.PARAMETER IntervalMs
Delay between two status lines, in milliseconds.
#>
param([int]$IntervalMs = 3000)

[Console]::OutputEncoding = New-Object System.Text.UTF8Encoding($false)
Add-Type -AssemblyName System.Runtime.WindowsRuntime, System.Windows.Forms
Add-Type -Namespace Native -Name Power -MemberDefinition @'
[DllImport("powrprof.dll")] public static extern uint PowerGetUserConfiguredACPowerMode(out System.Guid mode);
[DllImport("powrprof.dll")] public static extern uint PowerGetUserConfiguredDCPowerMode(out System.Guid mode);
'@

# Windows PowerShell only resolves WinRT types that were named with their
# assembly once.
$null = @(
    [Windows.Networking.Connectivity.NetworkInformation, Windows.Networking.Connectivity, ContentType = WindowsRuntime]
    [Windows.Devices.Radios.Radio, Windows.Devices.Radios, ContentType = WindowsRuntime]
    [Windows.Devices.Enumeration.DeviceInformation, Windows.Devices.Enumeration, ContentType = WindowsRuntime]
    [Windows.Devices.Bluetooth.BluetoothDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
    [Windows.Devices.Bluetooth.BluetoothLEDevice, Windows.Devices.Bluetooth, ContentType = WindowsRuntime]
)

$asTask = [System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
    $_.Name -eq 'AsTask' -and $_.IsGenericMethod -and $_.GetParameters().Count -eq 1 -and
    $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1'
} | Select-Object -First 1

<#
.SYNOPSIS
Waits for a WinRT async operation and returns its result.
#>
function Wait-WinRt($Operation, [type]$ResultType) {
    $task = $asTask.MakeGenericMethod($ResultType).Invoke($null, @($Operation))
    $task.GetAwaiter().GetResult()
}

<#
.SYNOPSIS
Sums the traffic counters of all active, non-loopback interfaces.
#>
function Get-Traffic {
    $received = 0
    $sent = 0
    [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces() |
        Where-Object { $_.OperationalStatus -eq 'Up' -and $_.NetworkInterfaceType -ne 'Loopback' } |
        ForEach-Object {
            $statistics = $_.GetIPv4Statistics()
            $received += $statistics.BytesReceived
            $sent += $statistics.BytesSent
        }
    @{ received = $received; sent = $sent }
}

<#
.SYNOPSIS
Reads the connected Wi-Fi network and its signal strength.
#>
function Get-Wifi {
    $connection = [Windows.Networking.Connectivity.NetworkInformation]::GetConnectionProfiles() |
        Where-Object { $_.IsWlanConnectionProfile -and $_.GetNetworkConnectivityLevel() -ne 'None' } |
        Select-Object -First 1
    if (-not $connection) { return @{ ssid = $null; bars = 0 } }
    @{
        ssid = $connection.WlanConnectionProfileDetails.GetConnectedSsid()
        bars = [int]$connection.GetSignalBars()
    }
}

<#
.SYNOPSIS
Reads the Bluetooth radio state and the names of connected devices.
#>
function Get-Bluetooth {
    $radio = Wait-WinRt ([Windows.Devices.Radios.Radio]::GetRadiosAsync()) `
        ([System.Collections.Generic.IReadOnlyList[Windows.Devices.Radios.Radio]]) |
        Where-Object { $_.Kind -eq 'Bluetooth' } | Select-Object -First 1
    if (-not $radio) { return @{ on = $null; devices = @() } }

    $devices = foreach ($type in [Windows.Devices.Bluetooth.BluetoothDevice], [Windows.Devices.Bluetooth.BluetoothLEDevice]) {
        $selector = $type::GetDeviceSelectorFromConnectionStatus('Connected')
        Wait-WinRt ([Windows.Devices.Enumeration.DeviceInformation]::FindAllAsync($selector)) `
            ([Windows.Devices.Enumeration.DeviceInformationCollection]) | ForEach-Object Name
    }
    @{
        on      = "$($radio.State)" -eq 'On'
        devices = @($devices | Where-Object { $_ } | Sort-Object -Unique)
    }
}

<#
.SYNOPSIS
Reads the GUID of the power mode chosen for the power source in use.
#>
function Get-PowerMode {
    $mode = [guid]::Empty
    $onBattery = [System.Windows.Forms.SystemInformation]::PowerStatus.PowerLineStatus -eq 'Offline'
    $result = if ($onBattery) { [Native.Power]::PowerGetUserConfiguredDCPowerMode([ref]$mode) }
        else { [Native.Power]::PowerGetUserConfiguredACPowerMode([ref]$mode) }
    if ($result -eq 0) { "$mode" }
}

<#
.SYNOPSIS
Runs a status reader, returning $null when it fails (e.g. during a resume from
sleep) so one source cannot stop the stream.
#>
function Read-Status([scriptblock]$Reader) {
    try { & $Reader } catch { $null }
}

$parentId = (Get-CimInstance Win32_Process -Filter "ProcessId=$PID").ParentProcessId
$parent = Get-Process -Id $parentId -ErrorAction SilentlyContinue

while ($parent -and -not $parent.HasExited) {
    $traffic = Read-Status { Get-Traffic }
    $status = [ordered]@{
        received  = $traffic.received
        sent      = $traffic.sent
        wifi      = Read-Status { Get-Wifi }
        bluetooth = Read-Status { Get-Bluetooth }
        powerMode = Read-Status { Get-PowerMode }
    }
    [Console]::Out.WriteLine(($status | ConvertTo-Json -Compress -Depth 4))
    Start-Sleep -Milliseconds $IntervalMs
}
