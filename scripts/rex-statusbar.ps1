#Requires -Version 7.0
<#
.SYNOPSIS
    A status bar at the bottom of a Rex pane for PowerShell on Windows, the
    counterpart of statusbar (.config/statusbar/default.stbt) on macOS.
.DESCRIPTION
    statusbar (github.com/vrypan/statusbar) proxies the shell through a Unix
    pseudo-terminal and has no Windows build, so on Windows the shell draws the
    bar itself. It reserves the bottom two rows with a scroll region (DECSTBM):
    a blank padding row and the bar. Output scrolls above them and still reaches
    the scrollback, since the region starts at the top row.

    The bar looks like the macOS one: user (green), current directory, then
    memory free and CPU usage on the right, in catppuccin-style rounded segments
    on the Gruvbox Dark palette. It needs a Nerd Font for the glyphs.

    It is redrawn at every prompt and, while the shell waits at the prompt,
    every five seconds. Full-screen programs (nvim, less, ...) draw over it and
    reset the scroll region; the next prompt puts both back. Programs still see
    the pane's full height, as the bar isn't taken out of the terminal's size.

    Dot-source this file, then call Start-RexStatusBar (profile.ps1 does both
    in Rex panes). Set REX_NO_STATUSBAR=1 to open a pane without it.
#>

# No Set-StrictMode here: dot-sourced, it would apply to the whole shell.

<#
.SYNOPSIS
    State shared by the bar's functions, its timer and its stats thread.
.DESCRIPTION
    Height: the pane height the scroll region was last set for.
    AtPrompt: true while the shell waits for input at the prompt; the timer
              only redraws then.
    Stats:  a synchronized table the stats thread fills with Cpu and Mem text.
    ReadLineHooked: whether PSReadLine's input loop is wrapped yet.
    Timer, Stats runspace and PowerShell: kept so they live as long as the shell.
#>
$global:RexStatusBar = @{
    Height     = 0
    AtPrompt   = $false
    ReadLineHooked = $false
    Stats      = [hashtable]::Synchronized(@{ Cpu = '?'; Mem = '?' })
    Timer      = $null
    Runspace   = $null
    PowerShell = $null
    Started    = $false
}

<#
.SYNOPSIS
    The bar's colours (Gruvbox Dark, as in .config/statusbar/default.stbt), as
    'r;g;b' strings for 24-bit SGR sequences.
#>
$global:RexStatusBarColors = @{
    Fg       = '235;219;178'  # #ebdbb2
    Crust    = '29;32;33'     # #1d2021
    Surface0 = '60;56;54'     # #3c3836
    Green    = '184;187;38'   # #b8bb26
    Orange   = '254;128;25'   # #fe8019
    Yellow   = '250;189;47'   # #fabd2f
    Blue     = '69;133;136'   # #458588
}

<#
.SYNOPSIS
    The glyphs the bar draws: rounded segment caps and Nerd Font icons.
#>
$global:RexStatusBarGlyphs = @{
    Left  = [char]0xE0B6
    Right = [char]0xE0B4
    User  = [char]0xF007
    Dir   = [char]0xF07B
    Mem   = [char]::ConvertFromUtf32(0xF035B)
    Cpu   = [char]0xF4BC
}

function Write-RexStatusBarOutput {
    <#
    .SYNOPSIS
        Writes text to the terminal as UTF-8, whatever the console's code page.
    .DESCRIPTION
        The console decodes what a program writes with its output code page,
        which in a Rex pane is the legacy 437 except while PSReadLine reads a
        line. Written under 437, the bar's Nerd Font glyphs come out as "?" or
        as mojibake until the next redraw. So the code page is switched to
        UTF-8 for the write and switched back, leaving what other programs see
        unchanged.
    .PARAMETER Text
        The text, escape sequences included.
    #>
    param([Parameter(Mandatory)] [string]$Text)
    $previous = [Console]::OutputEncoding
    $switch = $previous.CodePage -ne 65001
    try {
        if ($switch) { [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false) }
        $stdout = [Console]::OpenStandardOutput()
        $bytes = [System.Text.Encoding]::UTF8.GetBytes($Text)
        $stdout.Write($bytes, 0, $bytes.Length)
        $stdout.Flush()
    } finally {
        if ($switch) { [Console]::OutputEncoding = $previous }
    }
}

function Format-RexStatusBarSegment {
    <#
    .SYNOPSIS
        Renders one rounded segment: an icon in a coloured cap, then text.
    .PARAMETER Color
        The cap's colour, a key of $RexStatusBarColors.
    .PARAMETER Icon
        The icon drawn in the cap.
    .PARAMETER Text
        The segment's text.
    .OUTPUTS
        PSCustomObject with Ansi (the escape-coded segment) and Width (the
        number of cells it takes).
    #>
    param(
        [Parameter(Mandatory)] [string]$Color,
        [Parameter(Mandatory)] [string]$Icon,
        [Parameter(Mandatory)] [AllowEmptyString()] [string]$Text
    )
    $e = [char]27
    $c = $global:RexStatusBarColors
    $g = $global:RexStatusBarGlyphs
    $cap = $c[$Color]
    $ansi = "$e[0;38;2;${cap}m$($g.Left)" +
        "$e[38;2;$($c.Crust);48;2;${cap}m$Icon " +
        "$e[38;2;$($c.Fg);48;2;$($c.Surface0)m $Text " +
        "$e[0;38;2;$($c.Surface0)m$($g.Right)$e[0m"
    # left cap + icon + space + space + text + space + right cap
    [pscustomobject]@{ Ansi = $ansi; Width = 6 + $Text.Length }
}

function Get-RexStatusBarDirectory {
    <#
    .SYNOPSIS
        The directory shown in the bar: "~" in the home directory, else the
        current directory's name, as on macOS.
    .OUTPUTS
        System.String.
    #>
    $path = $PWD.ProviderPath
    if ($path -eq $HOME) { return '~' }
    $leaf = Split-Path -Leaf $path
    if ([string]::IsNullOrEmpty($leaf)) { return $path }
    $leaf
}

function Get-RexStatusBarLine {
    <#
    .SYNOPSIS
        Renders the bar for a given width: left segments, a gap, right segments.
    .PARAMETER Width
        The pane's width in cells. The last column is left empty, so writing
        the bar never wraps.
    .OUTPUTS
        System.String. The escape-coded bar line.
    #>
    param([Parameter(Mandatory)] [int]$Width)
    $g = $global:RexStatusBarGlyphs
    $stats = $global:RexStatusBar.Stats
    $left = @(
        (Format-RexStatusBarSegment -Color Green -Icon $g.User -Text 'rdrkr'),
        (Format-RexStatusBarSegment -Color Orange -Icon $g.Dir -Text (Get-RexStatusBarDirectory))
    )
    $right = @(
        (Format-RexStatusBarSegment -Color Yellow -Icon $g.Mem -Text $stats.Mem),
        (Format-RexStatusBarSegment -Color Blue -Icon $g.Cpu -Text $stats.Cpu)
    )
    $leftWidth = ($left | Measure-Object -Property Width -Sum).Sum + ($left.Count - 1)
    $rightWidth = ($right | Measure-Object -Property Width -Sum).Sum + ($right.Count - 1)
    $gap = $Width - 1 - $leftWidth - $rightWidth
    if ($gap -lt 1) {
        # too narrow for both sides: keep the left side only
        return ($left.Ansi -join ' ')
    }
    ($left.Ansi -join ' ') + (' ' * $gap) + ($right.Ansi -join ' ')
}

function Update-RexStatusBar {
    <#
    .SYNOPSIS
        Redraws the padding row and the bar, leaving the cursor where it was.
    .DESCRIPTION
        Re-applies the scroll region first when the pane's height changed.
        Safe to call while the user is typing at the prompt.
    #>
    $size = $Host.UI.RawUI.WindowSize
    $height = $size.Height
    $width = $size.Width
    if ($height -lt 6 -or $width -lt 10) { return }
    if ($height -ne $global:RexStatusBar.Height) { Set-RexStatusBarRegion }
    $e = [char]27
    $line = Get-RexStatusBarLine -Width $width
    Write-RexStatusBarOutput "${e}7$e[$($height - 1);1H$e[2K$e[${height};1H$e[2K$line${e}8"
}

function Set-RexStatusBarRegion {
    <#
    .SYNOPSIS
        Reserves the bottom two rows: sets the scroll region above them, first
        scrolling the screen up when the cursor sits in those rows.
    .DESCRIPTION
        Run at every prompt, because full-screen programs and `clear` reset
        the scroll region. Leaves the cursor in place (DECSTBM moves it home,
        so it is saved and restored around it).
    #>
    $height = $Host.UI.RawUI.WindowSize.Height
    if ($height -lt 6) { return }
    $e = [char]27
    $lastRow = $height - 3   # last usable row, 0-based
    $row = [Console]::CursorTop - [Console]::WindowTop
    $out = ''
    if ($row -gt $lastRow) {
        # make room: scroll the whole screen up, keeping the cursor's column
        $n = $row - $lastRow
        $out += "${e}7$e[r${e}8" + ("`n" * $n) + "$e[${n}A"
    }
    $out += "${e}7$e[1;$($height - 2)r${e}8"
    Write-RexStatusBarOutput $out
    $global:RexStatusBar.Height = $height
}

function Start-RexStatusBarStats {
    <#
    .SYNOPSIS
        Starts the thread that samples CPU and memory every five seconds into
        $RexStatusBar.Stats, so the prompt never waits on a measurement.
    .DESCRIPTION
        CPU is total processor time; memory is the percentage of physical
        memory free, the figure the tmux and macOS bars show. Both come from
        performance counters, read on a runspace of its own.
    #>
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.Open()
    $runspace.SessionStateProxy.SetVariable('stats', $global:RexStatusBar.Stats)
    $ps = [powershell]::Create()
    $ps.Runspace = $runspace
    [void]$ps.AddScript({
        $ErrorActionPreference = 'SilentlyContinue'
        $cpu = [System.Diagnostics.PerformanceCounter]::new('Processor', '% Processor Time', '_Total')
        $available = [System.Diagnostics.PerformanceCounter]::new('Memory', 'Available Bytes')
        $total = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
        [void]$cpu.NextValue()
        while ($true) {
            Start-Sleep -Seconds 1
            $c = $cpu.NextValue()
            if ($null -ne $c) { $stats.Cpu = '{0:0}%' -f $c }
            if ($total) {
                $stats.Mem = '{0:0}%' -f (100 * $available.NextValue() / $total)
            }
            Start-Sleep -Seconds 4
        }
    })
    [void]$ps.BeginInvoke()
    $global:RexStatusBar.Runspace = $runspace
    $global:RexStatusBar.PowerShell = $ps
}

function Register-RexStatusBarReadLine {
    <#
    .SYNOPSIS
        Wraps PSReadLine's input loop (PSConsoleHostReadLine) once, so
        $RexStatusBar.AtPrompt is true exactly while the shell waits for input.
    .DESCRIPTION
        PowerShell also runs event handlers between the statements of a running
        command, and a timer redraw there would land in the middle of its
        output, so the timer checks AtPrompt. Called from the first prompt,
        after every profile has run: tools initialised later in the profile,
        such as atuin, replace PSConsoleHostReadLine with their own.
    #>
    if ($global:RexStatusBar.ReadLineHooked) { return }
    if (-not (Test-Path Function:\PSConsoleHostReadLine)) { return }
    $global:RexStatusBar.ReadLineHooked = $true
    $global:RexStatusBarInnerReadLine = $function:PSConsoleHostReadLine
    function global:PSConsoleHostReadLine {
        $global:RexStatusBar.AtPrompt = $true
        try { & $global:RexStatusBarInnerReadLine }
        finally { $global:RexStatusBar.AtPrompt = $false }
    }
}

function Start-RexStatusBar {
    <#
    .SYNOPSIS
        Turns the bar on for this shell: reserves the rows, hooks the prompt,
        starts the stats thread and the redraw timer. Does nothing twice.
    #>
    if ($global:RexStatusBar.Started) { return }
    $global:RexStatusBar.Started = $true

    # Wrap the current prompt (starship's). The inner prompt runs first, so it
    # still sees the last command's $? and $LASTEXITCODE.
    $global:RexStatusBarInnerPrompt = $function:prompt
    function global:prompt {
        $text = & $global:RexStatusBarInnerPrompt
        Register-RexStatusBarReadLine
        Set-RexStatusBarRegion
        Update-RexStatusBar
        $text
    }

    Start-RexStatusBarStats

    # Redraw every five seconds, only while the shell waits at the prompt.
    $timer = [System.Timers.Timer]::new(5000)
    $timer.AutoReset = $true
    [void](Register-ObjectEvent -InputObject $timer -EventName Elapsed `
        -SourceIdentifier RexStatusBarTimer -Action {
            if ($global:RexStatusBar.AtPrompt) { Update-RexStatusBar }
        })
    $timer.Start()
    $global:RexStatusBar.Timer = $timer

    # Give the rows back when the shell exits.
    [void](Register-EngineEvent -SourceIdentifier PowerShell.Exiting -Action {
        Write-RexStatusBarOutput "$([char]27)[r"
    })
}
