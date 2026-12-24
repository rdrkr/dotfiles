<#
.SYNOPSIS
    Shows a Windows notification that leads back to the terminal pane it was sent
    from when clicked. The Windows counterpart of notify.sh.
.DESCRIPTION
    Run from a pane, it shows a toast, unless that pane is in view. Clicking the
    toast focuses the pane:

      psmux  the Windows Terminal window or tab showing the session, then the
             psmux window and pane
      rex    the Rex window showing the pane's session, then its tab and pane

    A clicked toast opens a "dotfiles-notify:" URI, which this script registers
    for the current user and which runs it again with -Activate. No process has to
    stay around waiting for the click.

    Called by notify.sh (Claude Code and Gemini hooks, in Git Bash) and by
    profile.ps1 ("Command Finished"). Both pass the text in _NOTIFY_* environment
    variables, as it can hold anything a command line would need quoting for.

    Runs in Windows PowerShell 5.1: PowerShell 7 can't use the toast API. Keep this
    file ASCII, as 5.1 reads it in the system's code page.
.PARAMETER Title
    Notification title.
.PARAMETER Subtitle
    Text shown before the pane's session on the second line.
.PARAMETER Message
    Notification text.
.PARAMETER AppIcon
    Path of an image to show in the notification.
.PARAMETER TimeoutSeconds
    How long the notification stays in the notification center; 0 for the default.
.PARAMETER Project
    Project name, shown after the pane's session.
.PARAMETER SkipFocusCheck
    Notify even when the pane is in view.
.PARAMETER Activate
    URI of a clicked notification. Focuses its pane instead of notifying.
.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File notify.ps1 -Title Build -Message Done
#>
param(
    [string]$Title = $env:_NOTIFY_TITLE,
    [string]$Subtitle = $env:_NOTIFY_SUBTITLE,
    [string]$Message = $env:_NOTIFY_MESSAGE,
    [string]$AppIcon = $env:_NOTIFY_APP_ICON,
    [int]$TimeoutSeconds = $(if ($env:_NOTIFY_TIMEOUT) { $env:_NOTIFY_TIMEOUT } else { 300 }),
    [string]$Project = $env:_NOTIFY_PROJECT,
    [switch]$SkipFocusCheck = ($env:_NOTIFY_SKIP_TMUX_CHECK -eq '1'),
    [string]$Activate
)

Set-StrictMode -Version Latest

## URI scheme that a clicked notification opens.
$script:SCHEME = 'dotfiles-notify'

## Longest text a toast is given; Windows shows about four lines.
$script:MAX_TEXT = 200

## App the notifications are shown as: Windows PowerShell, which is always
## registered. An unregistered id shows nothing.
$script:APP_ID = '{1AC14E77-02E7-4E5D-B744-2EB1AE5198B7}\WindowsPowerShell\v1.0\powershell.exe'

## The kinds of pane a notification can lead back to, first match first.
##   Find    returns the pane this runs in as a hashtable of the fields, or $null
##   Label   names the pane's session in the notification
##   Focus   shows the pane, given the fields
##   Fields  the pattern each field has to match. Any program can open the URI, and
##           the fields end up on command lines.
$script:PANE_KINDS = [ordered]@{
    rex   = @{
        Find   = { Find-RexPane }
        Label  = { param($Pane) Get-RexField (Get-RexSession $Pane.block) 'label' }
        Focus  = { param($Pane) Show-RexPane -Block $Pane.block }
        Fields = @{ block = '^block:[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}\z' }
    }
    psmux = @{
        Find   = { Find-PsmuxPane }
        Label  = { param($Pane) $Pane.session }
        Focus  = { param($Pane) Show-PsmuxPane -Session $Pane.session -PaneId $Pane.pane }
        Fields = @{ session = '^[\w][\w .@+-]*\z'; pane = '^%\d+\z' }
    }
}

# --- windows ----------------------------------------------------------------

function Initialize-WindowApi {
    <#
    .SYNOPSIS
        Compiles the user32 calls the window functions below use.
    #>
    if ('DotfilesNotify.Windows' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;
using System.Text;

namespace DotfilesNotify
{
    /// <summary>Lists top-level windows and brings one to the front.</summary>
    public static class Windows
    {
        private delegate bool EnumProc(IntPtr window, IntPtr parameter);

        [DllImport("user32.dll")]
        private static extern bool EnumWindows(EnumProc callback, IntPtr parameter);
        [DllImport("user32.dll")]
        private static extern bool IsWindowVisible(IntPtr window);
        [DllImport("user32.dll")]
        private static extern bool IsIconic(IntPtr window);
        [DllImport("user32.dll")]
        private static extern bool ShowWindow(IntPtr window, int command);
        [DllImport("user32.dll")]
        private static extern bool SetForegroundWindow(IntPtr window);
        [DllImport("user32.dll")]
        private static extern IntPtr GetForegroundWindow();
        [DllImport("user32.dll")]
        private static extern uint GetWindowThreadProcessId(IntPtr window, out uint processId);
        [DllImport("user32.dll", CharSet = CharSet.Unicode)]
        private static extern int GetWindowText(IntPtr window, StringBuilder text, int length);
        [DllImport("user32.dll")]
        private static extern void mouse_event(uint flags, uint x, uint y, uint data, UIntPtr extra);

        /// <summary>ShowWindow command that restores a minimized window.</summary>
        private const int Restore = 9;

        /// <summary>Lists the visible windows of some processes, front to back.</summary>
        /// <param name="processIds">The processes to look at.</param>
        public static IntPtr[] Find(int[] processIds)
        {
            var wanted = new HashSet<int>(processIds);
            var found = new List<IntPtr>();
            EnumWindows((window, parameter) =>
            {
                uint processId;
                GetWindowThreadProcessId(window, out processId);
                if (wanted.Contains((int)processId) && IsWindowVisible(window)) found.Add(window);
                return true;
            }, IntPtr.Zero);
            return found.ToArray();
        }

        /// <summary>Returns a window's title.</summary>
        /// <param name="window">The window.</param>
        public static string Title(IntPtr window)
        {
            var text = new StringBuilder(1024);
            GetWindowText(window, text, text.Capacity);
            return text.ToString();
        }

        /// <summary>Brings a window to the front; false when Windows refused.</summary>
        /// <param name="window">The window.</param>
        public static bool Activate(IntPtr window)
        {
            if (IsIconic(window)) ShowWindow(window, Restore);
            // Windows only lets the process that received the last input take the
            // foreground. An empty mouse event makes that this one.
            mouse_event(0, 0, 0, 0, UIntPtr.Zero);
            SetForegroundWindow(window);
            return GetForegroundWindow() == window;
        }
    }
}
'@
}

function Get-AppWindow {
    <#
    .SYNOPSIS
        Lists an app's titled top-level windows, front to back.
    .PARAMETER ProcessName
        The app's process name.
    .OUTPUTS
        PSCustomObject. Handle and Title.
    #>
    param([Parameter(Mandatory)][string]$ProcessName)

    Initialize-WindowApi
    $ids = @(Get-Process -Name $ProcessName -ErrorAction SilentlyContinue | ForEach-Object { $_.Id })
    if ($ids.Count -eq 0) { return }
    foreach ($handle in [DotfilesNotify.Windows]::Find([int[]]$ids)) {
        $title = [DotfilesNotify.Windows]::Title($handle)
        if ($title) { [pscustomobject]@{ Handle = $handle; Title = $title } }
    }
}

function Show-AppWindow {
    <#
    .SYNOPSIS
        Brings a window to the front.
    .PARAMETER Window
        A window from Get-AppWindow.
    .OUTPUTS
        System.Boolean. Whether the window is in front now.
    #>
    param([Parameter(Mandatory)]$Window)

    # activation can take a moment, e.g. while a window manager switches workspace
    for ($try = 0; $try -lt 5; $try++) {
        if ([DotfilesNotify.Windows]::Activate($Window.Handle)) { return $true }
        Start-Sleep -Milliseconds 100
    }
    return $false
}

function Select-WindowTab {
    <#
    .SYNOPSIS
        Switches a Windows Terminal window to the tab with a matching title.
    .PARAMETER Window
        A window from Get-AppWindow.
    .PARAMETER TitlePrefix
        What the tab's title starts with.
    .OUTPUTS
        System.Boolean. Whether the window has such a tab.
    #>
    param([Parameter(Mandatory)]$Window, [Parameter(Mandatory)][string]$TitlePrefix)

    try {
        Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
        $isTab = [System.Windows.Automation.PropertyCondition]::new(
            [System.Windows.Automation.AutomationElement]::ControlTypeProperty,
            [System.Windows.Automation.ControlType]::TabItem)
        $tabs = [System.Windows.Automation.AutomationElement]::FromHandle($Window.Handle).FindAll(
            [System.Windows.Automation.TreeScope]::Descendants, $isTab)
        foreach ($tab in $tabs) {
            if (-not $tab.Current.Name.StartsWith($TitlePrefix)) { continue }
            $tab.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
            return $true
        }
    }
    catch { Write-Verbose "tabs not readable: $($_.Exception.Message)" }
    return $false
}

# --- psmux ------------------------------------------------------------------

function Find-PsmuxPane {
    <#
    .SYNOPSIS
        Returns the psmux pane this runs in.
    .OUTPUTS
        System.Collections.Hashtable, or $null outside psmux.
    #>
    if (-not $env:TMUX -or -not $env:TMUX_PANE) { return $null }
    $session = "$(& psmux display-message -t $env:TMUX_PANE -p '#{session_name}' 2>$null)".Trim()
    if (-not $session) { return $null }
    return @{ session = $session; pane = $env:TMUX_PANE }
}

function Test-PaneInView {
    <#
    .SYNOPSIS
        Returns whether the user is looking at the pane this runs in.
    .DESCRIPTION
        True when it is the active pane of the active window and a terminal showing
        the session has focus. Rex panes count too, through the psmux that draws
        their status bar. False whenever psmux can't tell.
    .OUTPUTS
        System.Boolean.
    #>
    if (-not $env:TMUX -or -not $env:TMUX_PANE) { return $false }
    $active = "$(& psmux display-message -t $env:TMUX_PANE -p '#{window_active}#{pane_active}' 2>$null)".Trim()
    if ($active -ne '11') { return $false }
    $flags = @(& psmux list-clients -F '#{client_flags}' 2>$null)
    return [bool]($flags -match '(^|,)focused(,|$)')
}

function Show-PsmuxPane {
    <#
    .SYNOPSIS
        Shows a psmux pane: its Windows Terminal window or tab, then the pane.
    .DESCRIPTION
        psmux titles its terminal "<session>: <window>" (set-titles-string in
        ~/.psmux.conf). A window's title is that of its current tab, so the other
        tabs are only searched when no window matches. When nothing shows the
        session, the last used Windows Terminal window comes to the front.
    .PARAMETER Session
        The psmux session's name.
    .PARAMETER PaneId
        The pane's id, such as %1.
    #>
    param([Parameter(Mandatory)][string]$Session, [Parameter(Mandatory)][string]$PaneId)

    foreach ($index in @(& psmux list-windows -t $Session -F '#{window_index}' 2>$null) -match '\d') {
        $target = "${Session}:$("$index".Trim())"
        foreach ($line in @(& psmux list-panes -t $target -F '#{pane_index}|#{pane_id}' 2>$null)) {
            $paneIndex, $id = "$line".Trim() -split '\|'
            if ($id -ne $PaneId) { continue }
            & psmux select-window -t $target 2>$null | Out-Null
            & psmux select-pane -t "$target.$paneIndex" 2>$null | Out-Null
        }
    }

    $prefix = "${Session}: "
    $windows = @(Get-AppWindow -ProcessName 'WindowsTerminal')
    $match = $windows | Where-Object { $_.Title.StartsWith($prefix) } | Select-Object -First 1
    if (-not $match) {
        $match = $windows | Where-Object { Select-WindowTab -Window $_ -TitlePrefix $prefix } | Select-Object -First 1
    }
    if (-not $match) { $match = $windows | Select-Object -First 1 }
    if ($match) { Show-AppWindow -Window $match | Out-Null }
}

# --- Rex --------------------------------------------------------------------

function Find-RexPane {
    <#
    .SYNOPSIS
        Returns the Rex block (pane) this runs in, directly or inside the psmux that
        draws its status bar (see .config/psmux/rex.conf).
    .DESCRIPTION
        REX_BLOCK alone isn't enough: a psmux server started from a Rex pane hands
        it on to sessions that other terminals attach to.
    .OUTPUTS
        System.Collections.Hashtable, or $null outside Rex.
    #>
    if (-not $env:REX_BLOCK) { return $null }
    $socket = "$env:TMUX".Split(',')[0].Split('/')[-1]
    if ($env:TERM_PROGRAM -ne 'rex' -and $socket -ne "rex-$($env:REX_BLOCK -replace '^block:')") { return $null }
    return @{ block = $env:REX_BLOCK }
}

function Get-RexField {
    <#
    .SYNOPSIS
        Reads a field that may be absent, which strict mode would reject.
    .PARAMETER Object
        Object parsed from Rex's JSON, or $null.
    .PARAMETER Name
        Field name.
    .OUTPUTS
        The value, or $null.
    #>
    param($Object, [Parameter(Mandatory)][string]$Name)

    if ($null -eq $Object) { return $null }
    $property = $Object.PSObject.Properties[$Name]
    if ($property) { return $property.Value }
    return $null
}

function Get-RexJson {
    <#
    .SYNOPSIS
        Runs a rex command with --json and parses what it prints.
    .PARAMETER Arguments
        The command and its arguments.
    .OUTPUTS
        PSCustomObject, or $null when the command failed or Rex isn't installed.
    #>
    param([Parameter(Mandatory)][string[]]$Arguments)

    if (-not (Get-Command rex -ErrorAction SilentlyContinue)) { return $null }
    $json = & rex @Arguments --json 2>$null | Out-String
    if (-not $json.Trim()) { return $null }
    return $json | ConvertFrom-Json
}

function Get-RexSession {
    <#
    .SYNOPSIS
        Returns the session holding a block, with its windows (tabs).
    .PARAMETER Block
        The block's id.
    .OUTPUTS
        PSCustomObject, or $null when the block is gone or Rex isn't there.
    #>
    param([Parameter(Mandatory)][string]$Block)

    return Get-RexJson session, inspect, $Block
}

function Show-RexPane {
    <#
    .SYNOPSIS
        Shows a Rex block (pane): its window, its tab, and the pane itself.
    .DESCRIPTION
        Rex titles its windows "<tab> - <session label>". Rex's own commands act on
        the window in use, so the right one comes to the front first. If that fails,
        the tab stays as it is, since switching would replace what another window
        shows. A session no window shows gets a new one.
    .PARAMETER Block
        The block's id.
    #>
    param([Parameter(Mandatory)][string]$Block)

    $windows = @(Get-AppWindow -ProcessName 'Rex')
    $session = Get-RexSession $Block
    if (-not $session) {
        if ($windows.Count) { Show-AppWindow -Window $windows[0] | Out-Null }
        return
    }

    & rex focus -s $session.session_id $Block 2>$null | Out-Null
    $app = Get-RexField (Get-RexJson client, ls) 'clients' | Where-Object {
        $info = Get-RexField $_ 'info'
        (Get-RexField $info 'kind') -eq 'app' -and (Get-RexField $info 'platform') -eq 'windows'
    } | Select-Object -First 1
    if (-not $app) { return }

    $match = $windows | Where-Object { $_.Title.EndsWith(" - $($session.label)") } | Select-Object -First 1
    if (-not $match) {
        & rex do (Join-Path $PSScriptRoot 'rex-attach-window.lua') "client_id=$($app.client_id)" "session_id=$($session.session_id)" 2>$null | Out-Null
        return
    }
    if (-not (Show-AppWindow -Window $match)) { return }

    $tab = $session.windows |
        Where-Object { $_.layers | ForEach-Object { $_.blocks } | Where-Object { $_.block_id -eq $Block } } |
        Select-Object -First 1
    if ($tab) {
        & rex -C $app.client_id do session.select "session_id=$($session.session_id)" "window_id=$($tab.window_id)" 2>$null | Out-Null
    }
}

# --- notification -----------------------------------------------------------

function Find-Pane {
    <#
    .SYNOPSIS
        Returns the pane this runs in, whichever kind it is.
    .OUTPUTS
        PSCustomObject. Kind (a key of PANE_KINDS) and Fields, or $null.
    #>
    foreach ($kind in $script:PANE_KINDS.Keys) {
        $fields = & $script:PANE_KINDS[$kind].Find
        if ($fields) { return [pscustomobject]@{ Kind = $kind; Fields = $fields } }
    }
    return $null
}

function ConvertTo-PaneUri {
    <#
    .SYNOPSIS
        Builds the URI a notification opens to lead back to a pane.
    .PARAMETER Pane
        A pane from Find-Pane.
    .OUTPUTS
        System.String.
    #>
    param([Parameter(Mandatory)]$Pane)

    $query = foreach ($name in ($Pane.Fields.Keys | Sort-Object)) {
        "$name=$([uri]::EscapeDataString($Pane.Fields[$name]))"
    }
    return "$($script:SCHEME):$($Pane.Kind)?$($query -join '&')"
}

function ConvertFrom-PaneUri {
    <#
    .SYNOPSIS
        Reads a URI built by ConvertTo-PaneUri.
    .PARAMETER Uri
        The URI.
    .OUTPUTS
        PSCustomObject like Find-Pane's, or $null for anything but a known kind with
        exactly its fields, each matching its pattern.
    #>
    param([Parameter(Mandatory)][string]$Uri)

    if ($Uri -notmatch "^$($script:SCHEME):(\w+)\?(.+)$") { return $null }
    $kind, $query = $Matches[1], $Matches[2]
    if (-not $script:PANE_KINDS.Contains($kind)) { return $null }

    $fields = @{}
    foreach ($pair in $query -split '&') {
        $name, $value = $pair -split '=', 2
        $fields[$name] = [uri]::UnescapeDataString("$value")
    }
    $patterns = $script:PANE_KINDS[$kind].Fields
    if ($fields.Count -ne $patterns.Count) { return $null }
    foreach ($name in $patterns.Keys) {
        if ("$($fields[$name])" -notmatch $patterns[$name]) { return $null }
    }
    return [pscustomobject]@{ Kind = $kind; Fields = $fields }
}

function Register-PaneUri {
    <#
    .SYNOPSIS
        Has Windows open this script's URIs with this script, for the current user.
    #>
    $root = "HKCU:\Software\Classes\$($script:SCHEME)"
    # conhost --headless keeps a terminal window from flashing up
    $command = "`"$env:SystemRoot\System32\conhost.exe`" --headless powershell.exe -NoProfile " +
        "-ExecutionPolicy Bypass -File `"$PSCommandPath`" -Activate `"%1`""
    $current = Get-ItemProperty -LiteralPath "$root\shell\open\command" -ErrorAction SilentlyContinue
    if ($current -and $current.'(default)' -eq $command) { return }

    New-Item -Path "$root\shell\open\command" -Force | Out-Null
    Set-ItemProperty -LiteralPath $root -Name '(default)' -Value 'URL:Dotfiles notification'
    Set-ItemProperty -LiteralPath $root -Name 'URL Protocol' -Value ''
    Set-ItemProperty -LiteralPath "$root\shell\open\command" -Name '(default)' -Value $command
}

function Get-ShortText {
    <#
    .SYNOPSIS
        Puts a text on one line and shortens it to what a toast can show.
    .PARAMETER Text
        The text.
    .OUTPUTS
        System.String.
    #>
    param([string]$Text)

    $line = ($Text -replace '\s+', ' ').Trim()
    if ($line.Length -le $script:MAX_TEXT) { return $line }
    return $line.Substring(0, $script:MAX_TEXT - 3).TrimEnd() + '...'
}

function Get-ToastXml {
    <#
    .SYNOPSIS
        Builds a toast's XML.
    .PARAMETER Line
        The text lines, the first one being the title. Empty ones are left out.
    .PARAMETER Icon
        Path of an image, or empty.
    .PARAMETER Uri
        URI to open when clicked, or empty.
    .OUTPUTS
        System.String.
    #>
    param([string[]]$Line, [string]$Icon, [string]$Uri)

    # control characters, such as those of a pasted command, aren't valid XML
    $escape = { param($Text) [Security.SecurityElement]::Escape(($Text -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', '')) }
    $texts = $Line | Where-Object { $_ } | ForEach-Object { "<text>$(& $escape $_)</text>" }
    $image = if ($Icon) { "<image placement=`"appLogoOverride`" src=`"$(& $escape ([uri]$Icon).AbsoluteUri)`"/>" }
    $launch = if ($Uri) { " activationType=`"protocol`" launch=`"$(& $escape $Uri)`"" }
    return "<toast$launch><visual><binding template=`"ToastGeneric`">$(-join $texts)$image</binding></visual></toast>"
}

function Show-Toast {
    <#
    .SYNOPSIS
        Shows a toast, replacing the previous one with the same key.
    .PARAMETER Xml
        The toast's XML.
    .PARAMETER Key
        What the toast belongs to; empty never replaces one.
    .PARAMETER TimeoutSeconds
        Seconds until it leaves the notification center; 0 for the default.
    #>
    param([Parameter(Mandatory)][string]$Xml, [string]$Key, [int]$TimeoutSeconds)

    [Windows.UI.Notifications.ToastNotificationManager, Windows.UI.Notifications, ContentType = WindowsRuntime] | Out-Null
    [Windows.Data.Xml.Dom.XmlDocument, Windows.Data.Xml.Dom.XmlDocument, ContentType = WindowsRuntime] | Out-Null
    $document = New-Object Windows.Data.Xml.Dom.XmlDocument
    $document.LoadXml($Xml)
    $toast = New-Object Windows.UI.Notifications.ToastNotification($document)
    if ($Key) {
        # tags can be as short as 16 characters, depending on the Windows version
        $hash = [Security.Cryptography.SHA256]::Create().ComputeHash([Text.Encoding]::UTF8.GetBytes($Key))
        $toast.Tag = [BitConverter]::ToString($hash, 0, 8) -replace '-'
        $toast.Group = $script:SCHEME
    }
    if ($TimeoutSeconds -gt 0) { $toast.ExpirationTime = [DateTimeOffset]::Now.AddSeconds($TimeoutSeconds) }
    [Windows.UI.Notifications.ToastNotificationManager]::CreateToastNotifier($script:APP_ID).Show($toast)
}

function Invoke-Notify {
    <#
    .SYNOPSIS
        Shows the notification the script's parameters describe.
    #>
    if (-not $SkipFocusCheck -and (Test-PaneInView)) { return }

    $pane = Find-Pane
    $uri = ''
    $label = ''
    if ($pane) {
        $label = & $script:PANE_KINDS[$pane.Kind].Label $pane.Fields
        $uri = ConvertTo-PaneUri $pane
        if (ConvertFrom-PaneUri $uri) { Register-PaneUri } else { $uri = '' }
    }
    $context = (@($Subtitle, $label, $Project) | Where-Object { $_ }) -join " $([char]0xB7) "
    $icon = if ($AppIcon -and (Test-Path -LiteralPath $AppIcon)) { (Resolve-Path -LiteralPath $AppIcon).ProviderPath }
    $heading = if ($Title) { $Title } else { 'Notification' }

    Show-Toast -Xml (Get-ToastXml -Line $heading, $context, (Get-ShortText $Message) -Icon $icon -Uri $uri) -Key $uri -TimeoutSeconds $TimeoutSeconds
}

function Invoke-Activate {
    <#
    .SYNOPSIS
        Focuses the pane a clicked notification belongs to.
    .PARAMETER Uri
        The notification's URI.
    #>
    param([Parameter(Mandatory)][string]$Uri)

    $pane = ConvertFrom-PaneUri $Uri
    if ($pane) { & $script:PANE_KINDS[$pane.Kind].Focus $pane.Fields }
}

# dot-sourced by notify.tests.ps1, which only wants the functions
if ($MyInvocation.InvocationName -eq '.') { return }

try { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) } catch { Write-Verbose 'no console' }
if ($Activate) { Invoke-Activate $Activate } else { Invoke-Notify }
