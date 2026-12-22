# Copyright (c) 2026, Ronen Druker. All rights reserved.

<#
.SYNOPSIS
    Runs winget without administrator rights, also from an elevated shell.
.DESCRIPTION
    winget refuses to upgrade user-scope packages from an elevated process
    (0x8A15007D) and has no setting to allow it. From an elevated shell this script
    runs winget through a temporary scheduled task with the user's normal token,
    streams its output and exits with its exit code. Machine-scope installers still
    elevate themselves through UAC. From a normal shell winget is run directly.
.PARAMETER WingetArgs
    Arguments for winget, as an array.
.PARAMETER WorkerDir
    Used by the scheduled task only: the directory holding the request to execute.
.EXAMPLE
    winget-unelevated.ps1 -WingetArgs upgrade, '--all'
#>
[CmdletBinding()]
param(
    [string[]]$WingetArgs = @(),
    [string]$WorkerDir
)

$ErrorActionPreference = 'Stop'

<# Seconds the scheduled task gets to start before it is given up on #>
$StartTimeout = 15

function Get-RunFile {
    <#
    .SYNOPSIS
        Returns the paths of the files the caller and the scheduled task exchange.
    .PARAMETER Directory
        Directory of this run.
    .OUTPUTS
        System.Collections.Hashtable. Paths keyed Request, Output, Errors and ExitCode.
    #>
    param([Parameter(Mandatory)][string]$Directory)

    @{
        Request  = Join-Path $Directory 'request.json'
        Output   = Join-Path $Directory 'output.log'
        Errors   = Join-Path $Directory 'error.log'
        ExitCode = Join-Path $Directory 'exit-code.txt'
    }
}

function Test-Elevated {
    <#
    .SYNOPSIS
        Returns whether the current process runs with an elevated (administrator) token.
    .OUTPUTS
        System.Boolean.
    #>
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Invoke-Worker {
    <#
    .SYNOPSIS
        Runs the requested winget command, writing its exit code last as the completion marker.
    .PARAMETER Directory
        Directory of this run.
    #>
    param([Parameter(Mandatory)][string]$Directory)

    $files = Get-RunFile $Directory
    $code = 1
    try {
        $arguments = @((Get-Content $files.Request -Raw | ConvertFrom-Json).args) |
            ForEach-Object { if ($_ -match '[\s"]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }
        $process = Start-Process winget -ArgumentList $arguments -NoNewWindow -PassThru `
            -RedirectStandardOutput $files.Output -RedirectStandardError $files.Errors
        # reading Handle keeps the exit code available after the process ends (PowerShell 5.1)
        $null = $process.Handle
        $process.WaitForExit()
        $code = $process.ExitCode
    } catch {
        Add-Content -Path $files.Errors -Value $_.ToString()
    } finally {
        # renamed into place so the caller never reads a half-written file
        Set-Content -Path "$($files.ExitCode).tmp" -Value $code
        Move-Item "$($files.ExitCode).tmp" $files.ExitCode
    }
}

function Invoke-Unelevated {
    <#
    .SYNOPSIS
        Runs winget through a temporary scheduled task with the user's normal token.
    .PARAMETER Arguments
        Arguments for winget.
    .OUTPUTS
        System.Int32. winget's exit code, or nothing when the task did not start.
    #>
    param([Parameter(Mandatory)][string[]]$Arguments)

    $name = "dotfiles-winget-$([guid]::NewGuid().ToString('N'))"
    $directory = Join-Path $env:LOCALAPPDATA "Temp\$name"
    $files = Get-RunFile $directory
    $null = New-Item -ItemType Directory -Path $directory
    ConvertTo-Json @{ args = $Arguments } | Set-Content -Path $files.Request -Encoding UTF8

    # conhost --headless keeps the task from opening a terminal window
    $action = New-ScheduledTaskAction -Execute 'conhost.exe' -Argument (
        "--headless powershell.exe -NoProfile -ExecutionPolicy Bypass -File `"$PSCommandPath`" -WorkerDir `"$directory`""
    )
    $principal = New-ScheduledTaskPrincipal -UserId "$env:USERDOMAIN\$env:USERNAME" -LogonType Interactive -RunLevel Limited
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries

    $reader = $null
    try {
        $null = Register-ScheduledTask -TaskName $name -Action $action -Principal $principal -Settings $settings
        Start-ScheduledTask -TaskName $name
        $started = Get-Date
        do {
            Start-Sleep -Milliseconds 200
            $done = Test-Path $files.ExitCode
            if (-not $reader -and (Test-Path $files.Output)) {
                $reader = New-Object IO.StreamReader ([IO.File]::Open($files.Output, 'Open', 'Read', 'ReadWrite, Delete'))
            }
            if ($reader) { [Console]::Out.Write($reader.ReadToEnd()) }
            if (-not $done -and ((Get-Date) - $started).TotalSeconds -gt $StartTimeout -and
                (Get-ScheduledTask -TaskName $name).State -ne 'Running' -and -not (Test-Path $files.ExitCode)) {
                if ($reader) { throw 'the scheduled task ended without reporting an exit code' }
                return
            }
        } until ($done)

        if (Test-Path $files.Errors) { [Console]::Error.Write((Get-Content $files.Errors -Raw)) }
        [int](Get-Content $files.ExitCode -Raw).Trim()
    } finally {
        if ($reader) { $reader.Dispose() }
        Stop-ScheduledTask -TaskName $name -ErrorAction SilentlyContinue
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
        Remove-Item $directory -Recurse -Force -ErrorAction SilentlyContinue
    }
}

if ($WorkerDir) {
    Invoke-Worker $WorkerDir
    exit
}

if (Test-Elevated) {
    $code = Invoke-Unelevated $WingetArgs
    if ($null -ne $code) { exit $code }
    Write-Warning 'no desktop session to run winget without elevation; user-scope packages will be refused'
}
$winget = (Get-Command winget -CommandType Application | Select-Object -First 1).Source
& $winget @WingetArgs
exit $LASTEXITCODE
