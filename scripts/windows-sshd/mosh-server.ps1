<#
.SYNOPSIS
    Stand-in for mosh-server on native Windows, run by mosh clients over ssh.

.DESCRIPTION
    Clients such as Rootshell run `mosh-server new ...` through the ssh login
    shell (pwsh) and read the "MOSH CONNECT <port> <key>" line it prints. The
    real server is MSYS2's /usr/bin/mosh-server, but run directly it stays on
    the ssh session's console and is killed when that console closes, right
    after the client disconnects from ssh. This starts it in its own hidden
    console instead, waits for its connect line, and relays it.

    The session always runs pwsh, so the profile and psmux behave as in
    Windows Terminal. A command the client passes after `--` is replaced:
    Rootshell sends `$SHELL -l`, which has no meaning on Windows.

    Installed by install.ps1 to ~\.local\bin\mosh-server.ps1.

.PARAMETER args
    The mosh-server arguments as the client sent them, e.g.
    `new -s -c 256 -l LANG=en_US.UTF-8`.

.EXAMPLE
    mosh-server new -s -c 256 -l LANG=en_US.UTF-8
#>

# Set by the POSIX wrapper for this script's own arguments. Left set, every shell
# in the session passes /c/... paths to git and node unconverted, and they fail.
Remove-Item Env:MSYS2_ARG_CONV_EXCL -ErrorAction SilentlyContinue

$moshServer = 'C:\msys64\usr\bin\mosh-server.exe'
$bash = 'C:\msys64\usr\bin\bash.exe'
if (-not (Test-Path -LiteralPath $moshServer)) {
    [Console]::Error.WriteLine("mosh-server: $moshServer not found (pacman -S mosh)")
    exit 1
}

$moshArgs = @($args | ForEach-Object { [string]$_ })
$sep = [array]::IndexOf($moshArgs, '--')
if ($sep -ge 0) { $moshArgs = @($moshArgs | Select-Object -First $sep) }
$moshArgs += '--', ((Get-Process -Id $PID).Path -replace '\\', '/'), '-NoLogo'

$log = Join-Path ([IO.Path]::GetTempPath()) "mosh-server-$PID.log"
$logPosix = $log -replace '\\', '/'
$quoted = ($moshArgs | ForEach-Object { "'" + ($_ -replace "'", "'\''") + "'" }) -join ' '
$script = "export LANG=C.UTF-8; exec /usr/bin/mosh-server $quoted > '$logPosix' 2>&1"

Start-Process -FilePath $bash -ArgumentList "-c `"$script`"" -WindowStyle Hidden

$deadline = (Get-Date).AddSeconds(30)
$lines = @()
while ((Get-Date) -lt $deadline) {
    if (Test-Path -LiteralPath $log) {
        $lines = @(Get-Content -LiteralPath $log -ErrorAction SilentlyContinue)
        if ($lines -match '^MOSH CONNECT ' -or $lines -match 'detached, pid') { break }
    }
    Start-Sleep -Milliseconds 200
}

$connect = $lines -match '^MOSH CONNECT '
if (-not $connect) {
    [Console]::Error.WriteLine('mosh-server: no MOSH CONNECT line within 30s')
    $lines | ForEach-Object { [Console]::Error.WriteLine($_) }
    exit 1
}
Write-Output ''
Write-Output $connect[0]
Remove-Item -LiteralPath $log -ErrorAction SilentlyContinue
