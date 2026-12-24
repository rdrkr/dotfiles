# profile.ps1 - PowerShell equivalent of .zshrc

# initialization
$env:XDG_CONFIG_HOME = "$env:USERPROFILE\.config"

# Claude Code limits itself to 256 colors inside tmux/psmux unless told otherwise
$env:CLAUDE_CODE_TMUX_TRUECOLOR = "1"

# platform detection
if ($null -ne $IsWindows -and $IsWindows) {
    $global:_OS = "windows"
} elseif ($null -ne $IsMacOS -and $IsMacOS) {
    $global:_OS = "macos"
} elseif ($null -ne $IsLinux -and $IsLinux) {
    $global:_OS = "linux"
} elseif ($PSVersionTable.PSVersion.Major -le 5) {
    $global:_OS = "windows"
} else {
    $global:_OS = "unknown"
}

# load .env
$envFile = "$env:USERPROFILE\.env"
if (Test-Path $envFile) {
    Get-Content $envFile | Where-Object { $_ -match '^\s*([^#][^=]+)=(.*)$' } | ForEach-Object {
        $name = $matches[1].Trim()
        $value = $matches[2].Trim() -replace '^["'']|["'']$', ''
        [Environment]::SetEnvironmentVariable($name, $value, "Process")
    }
}

# starship
$env:STARSHIP_CONFIG = "$env:USERPROFILE\.config\starship\starship.toml"
if (Test-Path $env:STARSHIP_CONFIG) {
    $configContent = Get-Content $env:STARSHIP_CONFIG -Raw
    if ($configContent -notmatch '\[.*\]' -and $configContent.Length -lt 256) {
        $resolved = Join-Path (Split-Path $env:STARSHIP_CONFIG) $configContent.Trim()
        if (Test-Path $resolved) {
            $env:STARSHIP_CONFIG = $resolved
        }
    }
}
# fzf
$env:FZF_DEFAULT_OPTS = '--color=bg:#282828,bg+:#3c3836 --color=fg:#ebdbb2,fg+:#fbf1c7 --color=hl:#83a598,hl+:#8ec07c --color=info:#fabd2f,prompt:#fabd2f,pointer:#fe8019 --color=marker:#b8bb26,spinner:#8ec07c,header:#83a598 --layout=reverse-list'

# editor
$env:EDITOR = "nvim"
$env:VISUAL = $env:EDITOR

# paths
$pathDirs = @(
    "$env:USERPROFILE\.local\bin",
    "$env:USERPROFILE\local\bin",
    "$env:USERPROFILE\.npm-global\bin",
    "$env:USERPROFILE\.antigravity\antigravity\bin",
    "$env:USERPROFILE\.bun\bin",
    "$env:USERPROFILE\.cargo\bin"
)

$currentPaths = $env:PATH -split ';'
foreach ($p in $pathDirs) {
    if (-not ($currentPaths -contains $p)) {
        $env:PATH = "$p;$env:PATH"
    }
}

function Test-SymlinkBlocked {
    <#
    .SYNOPSIS
        Returns whether Windows refuses to let this process follow a symlink.
    .DESCRIPTION
        sshd runs with RedirectionGuard, which its child processes inherit, mosh
        sessions and psmux servers started from them included. Following a
        symlink created without administrator rights then fails with
        ERROR_UNTRUSTED_MOUNT_POINT (448). The link is opened to find out because
        SSH_CONNECTION is not set in every psmux pane.
    .PARAMETER Path
        Full path of the symlink to try.
    .OUTPUTS
        System.Boolean.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    try {
        [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete').Dispose()
        $false
    } catch {
        # keep the expected failure out of the user's $Error
        $global:Error.RemoveAt(0)
        ($_.Exception.GetBaseException().HResult -band 0xFFFF) -eq 448
    }
}

function Expand-WinGetLinksPath {
    <#
    .SYNOPSIS
        Returns PATH, with the real folders of WinGet's portable packages listed
        ahead of WinGet's Links folder when its symlinks cannot be followed.
    .DESCRIPTION
        Where Test-SymlinkBlocked holds, no executable in the Links folder
        starts. Reading where a link points is still allowed, so the target
        folders are put on PATH instead.
    .OUTPUTS
        System.String. The PATH value to use.
    #>
    $links = Join-Path $env:LOCALAPPDATA 'Microsoft\WinGet\Links'
    $files = @(Get-ChildItem -LiteralPath $links -Filter '*.exe' -ErrorAction SilentlyContinue |
        Where-Object { $_.Target })
    if (-not $files -or -not (Test-SymlinkBlocked $files[0].FullName)) { return $env:PATH }

    $entries = $env:PATH -split ';'
    $targets = $files.Target | Split-Path | Select-Object -Unique |
        Where-Object { $_ -notin $entries }

    $expanded = foreach ($entry in $entries) {
        if ($entry.TrimEnd('\') -eq $links) { $targets }
        $entry
    }
    $expanded -join ';'
}

if ($global:_OS -eq 'windows') { $env:PATH = Expand-WinGetLinksPath }

# colors for file listings (nu, eza, fd), as in .zshrc; inherited by nested shells
if (-not $env:LS_COLORS -and (Get-Command vivid -ErrorAction SilentlyContinue)) {
    $env:LS_COLORS = & vivid generate ansi
}

# psmux
# The PowerShell counterpart of the tmux block in .zshrc: docker-style random
# session names, auto-attach to a detached session on a new terminal, and the
# working directory carried back out to the parent shell on exit.

## generate fun docker-style names
function Get-PsmuxRandomName {
    <#
    .SYNOPSIS
        Returns an unused "<adjective>-<animal>" psmux session name.
    .DESCRIPTION
        The PowerShell twin of _tmux_random_name in .zshrc. The word lists are
        deliberately identical so sessions are named from the same pool whether
        they were started from zsh under WSL or from pwsh on Windows. Retries
        until has-session reports the candidate free.
    .OUTPUTS
        System.String. A session name not currently in use.
    #>
    $adjectives = @('brave', 'calm', 'clever', 'cool', 'daring', 'eager', 'fancy', 'gentle', 'happy', 'jolly', 'angry')
    $animals    = @('otter', 'fox', 'panda', 'koala', 'falcon', 'badger', 'lynx', 'wolf', 'raven', 'hawk', 'hamster')

    while ($true) {
        $name = "$(Get-Random -InputObject $adjectives)-$(Get-Random -InputObject $animals)"
        & psmux has-session -t $name 2>$null | Out-Null
        if ($LASTEXITCODE -ne 0) { return $name }
    }
}

function Get-PsmuxDetachedSession {
    <#
    .SYNOPSIS
        Lists the psmux sessions that currently have no client attached.
    .DESCRIPTION
        .zshrc lets tmux do the filtering server-side with `list-sessions -f`.
        psmux accepts that flag but ignores it and returns nothing, so the same
        predicate is applied here against `ls -F` output instead.
    .OUTPUTS
        System.String. Zero or more session names, oldest first, written to the
        pipeline one at a time.
    .NOTES
        Names are emitted individually rather than returned as an array on
        purpose. PowerShell unrolls a one-element array on the way out of a
        function, so `return @($name)` hands back a bare string whose [0] is its
        first character - but the usual `return ,@(...)` guard against that then
        double-wraps once the caller adds its own @(). Emitting plainly and
        letting the caller wrap exactly once is the only shape that behaves for
        zero, one, and many sessions alike.
    #>
    $rows = & psmux ls -F '#{session_name}|#{session_attached}' 2>$null
    if ($LASTEXITCODE -ne 0 -or -not $rows) { return }

    $rows |
        Where-Object { $_ -match '\|0\s*$' } |
        ForEach-Object { ($_ -split '\|')[0] }
}

function Select-PsmuxSession {
    <#
    .SYNOPSIS
        Asks which psmux session to attach to, or whether to start a new one.
    .DESCRIPTION
        The PowerShell twin of _tmux_pick_session in .zshrc: gum filter when
        available, fzf otherwise, with "+ new session" listed first.
    .OUTPUTS
        System.String. A session name, "+ new session", or an empty string when
        the picker was cancelled.
    #>
    $new = '+ new session'
    if (Get-Command gum -ErrorAction SilentlyContinue) {
        $names = @(& psmux ls -F '#{session_name}' 2>$null)
        return [string](@($new) + $names | & gum filter --placeholder 'Pick session...')
    }
    if (Get-Command fzf -ErrorAction SilentlyContinue) {
        $rows = @(& psmux ls -F '#{session_name}: #{session_windows} windows' 2>$null)
        $picked = [string](@($new) + $rows | & fzf --height 40% --reverse --prompt='psmux session> ')
        if ($picked -eq $new) { return $new }
        return ($picked -split ':')[0]
    }
    $new
}

function Test-PsmuxPickerLaunch {
    <#
    .SYNOPSIS
        Returns whether this pwsh was started as an interactive login shell.
    .DESCRIPTION
        The profile also loads for commands run over ssh (sshd runs
        `pwsh -c <command>`, which is how Rootshell starts mosh-server), and a
        picker there would hang the command. sshd starts an interactive login
        with no arguments and the mosh-server shim with -NoLogo, so any
        argument beyond those means a command, script or non-interactive host.
    .OUTPUTS
        System.Boolean.
    #>
    $allowed = @('-nologo', '-login', '-l')
    $extra = [Environment]::GetCommandLineArgs() | Select-Object -Skip 1 |
        Where-Object { $_.ToLowerInvariant() -notin $allowed }
    -not $extra -and -not [Console]::IsInputRedirected
}

function Get-PsmuxPwdFile {
    <#
    .SYNOPSIS
        Returns the path of the file a psmux session records its cwd in.
    .DESCRIPTION
        .zshrc hands tmux a mktemp path through `new-session -e TMUX_PWD_FILE`.
        psmux has no -e, so the path is derived from the session name on both
        sides instead: the shell inside the session knows the name from
        PSMUX_SESSION, and the shell that launched it knows what it attached to.
    .PARAMETER Session
        The psmux session name.
    .OUTPUTS
        System.String. Full path to the session's cwd file.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Session
    )

    Join-Path ([System.IO.Path]::GetTempPath()) "psmux-pwd-$Session.txt"
}

function Start-PsmuxStatsDaemon {
    <#
    .SYNOPSIS
        Ensures this pane's psmux server has a CPU/RAM poller running.
    .DESCRIPTION
        The psmux-cpu plugin polls by hanging `run-shell "pwsh -File
        system_stats.ps1"` off the status-interval hook, which makes the psmux
        *server* start a process on every status-bar tick. A server spawned into
        the background has no console, so CreateProcess refuses to inherit its
        standard handles and every tick fails with

            run-shell: pwsh -NoProfile -File "...\system_stats.ps1":
            The handle is invalid. (os error 6)

        - a repeating error on the message line and a status bar frozen at
        whatever the last successful poll returned. ~/.psmux.conf unsets those
        hooks; this starts the replacement.

        It has to be launched from here rather than from ~/.psmux.conf: a
        run-shell in the config is still a server spawn, so it would fail on the
        very servers that need it. A pane shell is an ordinary process with a
        console and spawns fine.

        The daemon holds a mutex named for its server's pid for as long as it
        runs, so the check below is an in-process handle open - no spawn - and
        only the first pane of a server actually starts anything.
    .EXAMPLE
        Start-PsmuxStatsDaemon
    #>
    if ($env:TMUX -notmatch 'psmux-(\d+)') { return }
    $serverPid = $Matches[1]

    $mutexName = "Local\psmux-stats-daemon-$serverPid"
    $existing  = $null
    if ([System.Threading.Mutex]::TryOpenExisting($mutexName, [ref]$existing)) {
        $existing.Dispose()
        return
    }

    $daemon = Join-Path $env:USERPROFILE 'dotfiles\scripts\psmux-stats-daemon.ps1'
    if (-not (Test-Path -LiteralPath $daemon)) { return }

    Start-Process -FilePath 'pwsh' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile'
        '-NonInteractive'
        '-File', $daemon
        '-Worker'
        '-ServerPid', $serverPid
    )
}

function Start-PsmuxAutosave {
    <#
    .SYNOPSIS
        Ensures the periodic psmux-resurrect save loop is running.
    .DESCRIPTION
        The psmux counterpart of tmux-continuum's periodic save; see
        scripts/psmux-autosave.ps1 for why it is started from a pane shell
        rather than from ~/.psmux.conf. The loop holds a machine-wide mutex, so
        the check below is an in-process handle open - no spawn - and only a
        pane with no loop running starts one.
    .EXAMPLE
        Start-PsmuxAutosave
    #>
    $existing = $null
    if ([System.Threading.Mutex]::TryOpenExisting('Local\psmux-autosave', [ref]$existing)) {
        $existing.Dispose()
        return
    }

    $autosave = Join-Path $env:USERPROFILE 'dotfiles\scripts\psmux-autosave.ps1'
    if (-not (Test-Path -LiteralPath $autosave)) { return }

    Start-Process -FilePath 'pwsh' -WindowStyle Hidden -ArgumentList @(
        '-NoProfile'
        '-NonInteractive'
        '-File', $autosave
        '-Worker'
    )
}

function Restore-PsmuxAfterBoot {
    <#
    .SYNOPSIS
        Brings back, once per boot, the psmux sessions psmux-resurrect saved
        last, before a new tab picks a session to attach to.
    .DESCRIPTION
        The counterpart of _tmux_restore_after_boot in .zshrc. Acts only on the
        first call after a reboot, and only when psmux has no sessions yet, so
        sessions closed during a boot are not brought back by the next tab.
        The restore runs in a child process: restore.ps1 sets environment
        variables and calls `exit`, and neither should reach this shell (or the
        psmux server it is about to start).
    .EXAMPLE
        Restore-PsmuxAfterBoot
    #>
    # boot time in epoch seconds; recomputed values jitter by a few ms, so two
    # values within a couple of minutes are the same boot
    try {
        $uptimeMs = [Environment]::TickCount64
    } catch {
        $uptimeMs = ((Get-Date) - (Get-CimInstance Win32_OperatingSystem).LastBootUpTime).TotalMilliseconds
    }
    $bootTime = [long]([DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - [math]::Floor($uptimeMs / 1000))

    $marker   = Join-Path $env:USERPROFILE '.psmux\restored-boot'
    $restored = [long]0
    if (Test-Path -LiteralPath $marker) {
        [void][long]::TryParse((Get-Content -LiteralPath $marker -Raw).Trim(), [ref]$restored)
    }
    if ([math]::Abs($bootTime - $restored) -le 120) { return }

    # record the boot first, so a failed restore is not retried in every tab
    New-Item -ItemType Directory -Path (Split-Path $marker) -Force | Out-Null
    Set-Content -LiteralPath $marker -Value $bootTime

    # sessions already running: nothing was lost
    $running = & psmux ls 2>$null
    if ($LASTEXITCODE -eq 0 -and $running) { return }

    $restore = Join-Path $env:USERPROFILE '.psmux\plugins\psmux-resurrect\scripts\restore.ps1'
    $last    = Join-Path $env:USERPROFILE '.psmux\resurrect\last'
    if (-not (Test-Path -LiteralPath $restore) -or -not (Test-Path -LiteralPath $last)) { return }

    Write-Host 'psmux: restoring saved sessions...'
    # panes running Claude Code reopen their conversation; see the script
    $resume = Join-Path $env:USERPROFILE 'dotfiles\scripts\psmux-agent-resume.ps1'
    if (Test-Path -LiteralPath $resume) {
        & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $resume -Apply *> $null
    }
    & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File $restore *> $null
}

function Test-RexAppLaunch {
    <#
    .SYNOPSIS
        Returns whether the Rex app started this pwsh as a pane's shell.
    .DESCRIPTION
        The app passes a -Command that only wraps the prompt ($global:__rex_prompt).
    .OUTPUTS
        System.Boolean.
    #>
    $arguments = [Environment]::GetCommandLineArgs()
    $env:TERM_PROGRAM -eq 'rex' -and $arguments[-1].StartsWith('$global:__rex_prompt = ')
}

function Set-RexStartDirectory {
    <#
    .SYNOPSIS
        Moves the first shell of a new Rex session to the last used directory.
    .DESCRIPTION
        Rex for Windows opens tabs and splits in the directory of the pane they come
        from, but new sessions in the home directory. The last used directory is the
        one in $global:_RexLastDirectoryFile, written at every prompt and, for the
        pane in use, by window_attach_or_new in .config/rex/init.lua.
    #>
    if (-not $env:REX_BLOCK -or -not (Test-RexAppLaunch) -or (Get-Location).Path -ne $HOME) { return }
    if (-not (Test-Path -LiteralPath $global:_RexLastDirectoryFile)) { return }
    $last = [IO.File]::ReadAllText($global:_RexLastDirectoryFile).Trim()
    if (-not $last -or -not (Test-Path -LiteralPath $last -PathType Container)) { return }

    # a tab or split opened from a pane in the home directory stays there
    $view = & rex api call session.view -s $env:REX_BLOCK 2>$null | ConvertFrom-Json
    if (@($view.windows.layers.blocks).Count -eq 1) { Set-Location -LiteralPath $last }
}

## File with the directory a new Rex session starts in (see Set-RexStartDirectory).
$global:_RexLastDirectoryFile = Join-Path $env:LOCALAPPDATA 'rex-last-directory.txt'

function Test-RexBarLaunch {
    <#
    .SYNOPSIS
        Returns whether this pwsh is the interactive shell of a new Rex pane that
        should get the psmux status bar.
    .DESCRIPTION
        False inside psmux, for `pwsh -Command`/`-File` runs (such as Rex
        resuming a program), and when REX_NO_STATUSBAR is set. The -Command of the
        Rex app's own interactive shells is let through (see Test-RexAppLaunch).
    .OUTPUTS
        System.Boolean.
    #>
    if ($env:TERM_PROGRAM -ne 'rex' -or $env:TMUX -or $env:REX_NO_STATUSBAR) { return $false }
    if ($Host.Name -ne 'ConsoleHost' -or [Console]::IsInputRedirected) { return $false }
    if (Test-RexAppLaunch) { return $true }
    $command = [Environment]::GetCommandLineArgs() | Select-Object -Skip 1 |
        Where-Object { $_ -match '^-(c|command|f|file|noni|noninteractive|encodedcommand|e|ec)$' }
    -not $command
}

function Test-RexBarPane {
    <#
    .SYNOPSIS
        Returns whether this shell runs in the psmux that only draws a Rex pane's
        status bar, rather than in a regular psmux session.
    .DESCRIPTION
        psmux puts the -L name in TMUX: "/tmp/psmux-<pid>/<name>,<port>,0".
    .OUTPUTS
        System.Boolean.
    #>
    $env:TMUX -match '^[^,]*/rex-[^/,]+,'
}

function Stop-RexEmptySession {
    <#
    .SYNOPSIS
        Ends the Rex session when its last shell exits.
    .DESCRIPTION
        The counterpart of _rex_close_window_on_last_exit in .zshrc. Rex for
        Windows ends the session itself, but only one shown in its own window:
        otherwise, such as on a phone, Rex keeps the session, empty. The session
        is ended in the background, as this pane still exists while its shell runs,
        and through WMI, as Rex ends all processes the pane started along with it.
    #>
    if (-not $env:REX_BLOCK -or -not (Get-Command rex -ErrorAction SilentlyContinue)) { return }

    # not $env:REX_SESSION: the pane may have moved to another session since
    $view = & rex api call session.view -s $env:REX_BLOCK 2>$null | ConvertFrom-Json
    $blocks = @($view.windows.layers.blocks)
    if ($blocks.Count -ne 1 -or $blocks[0].block_id -ne $env:REX_BLOCK) { return }

    $script = Join-Path $env:USERPROFILE 'dotfiles\scripts\rex-end-session.lua'
    # not Invoke-CimMethod: its module can't be loaded while PowerShell exits
    $cim = [Microsoft.Management.Infrastructure.CimSession]::Create([NullString]::Value)
    $hidden = [CimInstance]::new($cim.GetClass('root/cimv2', 'Win32_ProcessStartup'))
    $hidden.CimInstanceProperties['ShowWindow'].Value = [uint16]0
    $arguments = [Microsoft.Management.Infrastructure.CimMethodParametersCollection]::new()
    $arguments.Add([Microsoft.Management.Infrastructure.CimMethodParameter]::Create(
        'CommandLine', "`"$((Get-Command rex).Source)`" do `"$script`" session_id=$($view.session_id)", 'In'))
    $arguments.Add([Microsoft.Management.Infrastructure.CimMethodParameter]::Create(
        'ProcessStartupInformation', $hidden, 'In'))
    $null = $cim.InvokeMethod('root/cimv2', 'Win32_Process', 'Create', $arguments)
}

function Start-RexTabIcon {
    <#
    .SYNOPSIS
        Makes Rex's tab icon, and the directory of new tabs, splits and windows,
        follow the shell inside the status bar's psmux (see scripts/RexTabIcon.cs).
    .DESCRIPTION
        The class is compiled once per version of its source, as compiling takes
        about a second and much memory.
    .PARAMETER Role
        Show in the shell outside psmux, Publish in the one inside.
    #>
    param([Parameter(Mandatory)][ValidateSet('Show', 'Publish')][string]$Role)

    if (-not $env:REX_BLOCK) { return }
    $source = Get-Item -LiteralPath (Join-Path $env:USERPROFILE 'dotfiles\scripts\RexTabIcon.cs') -ErrorAction Stop
    $folder = Join-Path $env:LOCALAPPDATA 'rex-tab-icon'
    $library = Join-Path $folder "RexTabIcon-$($source.LastWriteTimeUtc.Ticks).dll"
    if (-not (Test-Path -LiteralPath $library)) {
        $null = New-Item -ItemType Directory -Path $folder -Force
        # moved into place, so that another new shell never loads half a file
        $partial = Join-Path $folder "$PID.dll"
        Add-Type -Path $source.FullName -OutputAssembly $partial -ErrorAction Stop
        Move-Item -LiteralPath $partial -Destination $library -Force
    }
    Add-Type -LiteralPath $library -ErrorAction Stop
    [RexTabIcon]::$Role($env:REX_BLOCK)
    if ($Role -eq 'Publish') { [RexTabIcon]::SetDirectory((Get-Location -PSProvider FileSystem).ProviderPath) }
}

## `psmux -f` hands its config on through this variable, which the pane's shell
## inherits; left set, any psmux started from here would load the bar's config.
if (Test-RexBarPane) {
    Remove-Item Env:PSMUX_CONFIG_FILE -ErrorAction SilentlyContinue
    # for .zshrc: a wsl started here needs no status bar of its own
    $env:REX_NO_STATUSBAR = '1'
    $env:WSLENV = (@($env:WSLENV -split ':' | Where-Object { $_ }) + 'REX_NO_STATUSBAR' | Select-Object -Unique) -join ':'
    try { Start-RexTabIcon Publish } catch { }
}

## auto-start psmux in new Rex panes, only as a status bar: Rex manages windows,
## panes and sessions itself (see .config/psmux/rex.conf). The counterpart of the
## Rex block in .zshrc.
##
## Every pane gets its own psmux name (-L), after its Rex block, so these never
## mix with the sessions other terminals attach to or with what autosave saves.
## Leaving psmux ends the pane. If psmux fails or is gone within two seconds, it
## did not start properly, and this carries on as a plain shell instead.
$rexBarConfig = Join-Path $env:USERPROFILE 'dotfiles\.config\psmux\rex.conf'
if ((Test-RexBarLaunch) -and
    (Get-Command psmux -ErrorAction SilentlyContinue) -and
    (Test-Path -LiteralPath $rexBarConfig)) {

    try {
        $rexBarId = if ($env:REX_BLOCK) { $env:REX_BLOCK -replace '^block:' } else { $PID }
        try { Start-RexTabIcon Show } catch { }
        try { Set-RexStartDirectory } catch { }
        $rexBarStart = Get-Date
        & psmux -L "rex-$rexBarId" -f $rexBarConfig new-session -s rex
        if ($LASTEXITCODE -eq 0 -and ((Get-Date) - $rexBarStart).TotalSeconds -gt 2) {
            try { Stop-RexEmptySession } catch { }
            [Environment]::Exit(0)
        }
        Write-Warning "rex status bar skipped: psmux ended early (exit code $LASTEXITCODE)"
    }
    catch {
        Write-Warning "rex status bar skipped: $($_.Exception.Message)"
    }
}
Remove-Variable rexBarConfig, rexBarId, rexBarStart -ErrorAction SilentlyContinue

## a Rex pane without the status bar, such as one that resumed a program
if ($env:TERM_PROGRAM -eq 'rex' -and -not $env:TMUX -and $Host.Name -eq 'ConsoleHost' -and
    -not [Console]::IsInputRedirected) {
    $null = Register-EngineEvent -SourceIdentifier PowerShell.Exiting -SupportEvent -Action {
        try { Stop-RexEmptySession } catch { }
    }
}

## over ssh or mosh, ask which psmux session to attach to (or start a new one),
## as .zshrc does for tmux on macOS. Leaving psmux ends the connection, like
## `exec tmux` there; cancelling the picker leaves a plain shell. `exit` in a
## profile only ends the profile script, hence [Environment]::Exit.
if ($env:SSH_CONNECTION -and
    -not $env:TMUX -and
    $Host.Name -eq 'ConsoleHost' -and
    (Get-Command psmux -ErrorAction SilentlyContinue) -and
    (Test-PsmuxPickerLaunch)) {

    if (Get-Command carapace -ErrorAction SilentlyContinue) {
        $env:CARAPACE_BRIDGES = 'zsh,fish,bash,inshellisense' # optional
    }

    try {
        try { Restore-PsmuxAfterBoot } catch { }

        $psmuxPick = Select-PsmuxSession
        if ($psmuxPick -eq '+ new session') {
            & psmux new-session -s (Get-PsmuxRandomName)
            [Environment]::Exit(0)
        }
        elseif ($psmuxPick) {
            & psmux attach-session -t $psmuxPick
            [Environment]::Exit(0)
        }
    }
    catch {
        Write-Warning "psmux session picker skipped: $($_.Exception.Message)"
    }
}

## auto-start psmux when opening a new Windows Terminal tab, mirroring the WSL
## auto-launch block in .zshrc. Skipped inside an existing session (psmux sets
## TMUX in its panes), outside Windows Terminal, and in non-interactive hosts.
##
## This runs before starship and the shell integrations are initialised: the
## shell that starts psmux only waits for it, so initialising all of that first
## made every new tab pay the profile's startup cost twice (once here, once in
## the pane). If this shell carries on after psmux exits, the rest loads then.
if ($env:WT_SESSION -and
    -not $env:TMUX -and
    $Host.Name -eq 'ConsoleHost' -and
    (Get-Command psmux -ErrorAction SilentlyContinue)) {

    # the psmux server inherits this shell's environment, so give it the
    # carapace bridges the integration below sets for every other shell
    if (Get-Command carapace -ErrorAction SilentlyContinue) {
        $env:CARAPACE_BRIDGES = 'zsh,fish,bash,inshellisense' # optional
    }

    try {
        try { Restore-PsmuxAfterBoot } catch { }

        $detached     = @(Get-PsmuxDetachedSession)
        $psmuxSession = ''

        if ($detached.Count -gt 0) {
            $psmuxSession = [string]$detached[0]

            # More than one session waiting: open another window to pick up the
            # next one, the same way .zshrc spawns a second Ghostty/wt window.
            # Windows Terminal has no `new-window` subcommand - a new window is
            # the global `-w -1` flag, and passing `new-window` instead makes wt
            # try to *execute* it (0x80070002, file not found).
            if ($detached.Count -gt 1) {
                Start-Process -FilePath 'wt.exe' -ArgumentList '-w', '-1', 'new-tab' -ErrorAction SilentlyContinue
            }

            & psmux attach-session -t $psmuxSession
        }

        # Either there was nothing to attach to, or the attach failed - psmux
        # can list a session that has already gone away, and refusing to open a
        # shell over that would be worse than just starting fresh.
        if (-not $psmuxSession -or $LASTEXITCODE -ne 0) {
            $psmuxSession = Get-PsmuxRandomName
            & psmux new-session -s $psmuxSession
        }

        # On exit, follow the session into whatever directory it ended up in.
        $psmuxPwdFile = Get-PsmuxPwdFile $psmuxSession
        if (Test-Path $psmuxPwdFile) {
            $psmuxLastPwd = (Get-Content -LiteralPath $psmuxPwdFile -Raw).Trim()
            if ($psmuxLastPwd -and (Test-Path $psmuxLastPwd)) { Set-Location -LiteralPath $psmuxLastPwd }
            Remove-Item -LiteralPath $psmuxPwdFile -Force -ErrorAction SilentlyContinue
        }
    }
    catch {
        # A broken auto-launch must never cost the user their shell.
        Write-Warning "psmux auto-launch skipped: $($_.Exception.Message)"
    }
}

## Commands shorter than this don't notify: nobody has looked away yet, and a
## notification costs starting a process.
$global:_NotifyMinSeconds = 1
## History id of the last command seen at a prompt; null before the first prompt.
$global:_NotifyLastId = $null

function Send-PaneNotification {
    <#
    .SYNOPSIS
        Shows a desktop notification that focuses this pane when clicked, unless
        the pane is in view.
    .DESCRIPTION
        The counterpart of notify in .zshrc, through scripts/notify.ps1. Runs in the
        background, in Windows PowerShell; the text goes through the environment, so
        it needs no quoting.
    .PARAMETER Title
        Notification title.
    .PARAMETER Message
        Notification text.
    .EXAMPLE
        Send-PaneNotification 'Build' 'Done'
    #>
    param([Parameter(Mandatory)][string]$Title, [string]$Message)

    $script = Join-Path $env:USERPROFILE 'dotfiles\scripts\notify.ps1'
    if (-not (Test-Path -LiteralPath $script)) { return }

    $start = [System.Diagnostics.ProcessStartInfo]::new('powershell.exe',
        "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$script`"")
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.EnvironmentVariables['_NOTIFY_TITLE'] = $Title
    $start.EnvironmentVariables['_NOTIFY_MESSAGE'] = $Message
    # PowerShell 7's module path would make Windows PowerShell load modules it can't use
    $start.EnvironmentVariables.Remove('PSModulePath')
    [System.Diagnostics.Process]::Start($start).Dispose()
}

Set-Alias -Name notify -Value Send-PaneNotification

function Invoke-Starship-PreCommand {
    <#
    .SYNOPSIS
        Notifies when a command has finished, and records the directory in a Rex pane
        (see Set-RexStartDirectory). starship calls this before each prompt; the
        counterpart of _notify_precmd in .zshrc.
    #>
    if (Test-RexBarPane) {
        try {
            [IO.File]::WriteAllText($global:_RexLastDirectoryFile, (Get-Location -PSProvider FileSystem).ProviderPath)
        } catch { }
    }
    $last = Get-History -Count 1
    $lastId = if ($last) { $last.Id } else { 0 }
    $seenId = $global:_NotifyLastId
    $global:_NotifyLastId = $lastId
    # What is in the history at the first prompt wasn't typed: psmux starts its
    # panes with pwsh -NoExit -Command <setup script>, which PowerShell records.
    if ($null -eq $seenId -or $lastId -eq $seenId) { return }
    if (($last.EndExecutionTime - $last.StartExecutionTime).TotalSeconds -lt $global:_NotifyMinSeconds) { return }
    try { Send-PaneNotification 'Command Finished' $last.CommandLine } catch { }
}

# starship prompt
if (Get-Command starship -ErrorAction SilentlyContinue) {
    & starship init powershell | Out-String | Invoke-Expression
}

# yazi
function yazi {
    <#
    .SYNOPSIS
        Runs the yazi executable, hiding WT_SESSION from it inside psmux.
    .DESCRIPTION
        yazi reads WT_SESSION as "Windows Terminal" and sends sixel, but every
        psmux pane is hosted by the inbox conhost, which strips sixel before
        psmux sees it (psmux#431), so image previews come out blank. Without
        WT_SESSION yazi falls back to chafa and draws previews as Unicode block
        art instead. The variable is restored once yazi exits. The nvim twin of
        this lives in .config/nvim/lua/plugins/yazi.nvim.lua.
    #>
    $exe = Get-Command yazi -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $wtSession = $env:WT_SESSION
    try {
        if ($env:TMUX) { Remove-Item Env:WT_SESSION -ErrorAction SilentlyContinue }
        & $exe @args
    } finally {
        $env:WT_SESSION = $wtSession
    }
}

function y {
    <#
    .SYNOPSIS
        Runs yazi and changes to the directory it was in when it quit.
    #>
    $tmp = New-TemporaryFile
    try {
        yazi @args --cwd-file="$tmp"
        $cwd = Get-Content $tmp -Raw
        if (-not [string]::IsNullOrWhiteSpace($cwd) -and $cwd.Trim() -ne (Get-Location).Path) {
            Set-Location $cwd.Trim()
        }
    } finally {
        Remove-Item $tmp -Force -ErrorAction SilentlyContinue
    }
}

# aliases
if (Test-Path Alias:ls) { Remove-Item Alias:ls -Force -ErrorAction SilentlyContinue }
if (Get-Command nu -ErrorAction SilentlyContinue) {
    function l { nu -c "ls -a $($args -join ' ')" }
    function which { nu -c "which $($args -join ' ')" }
}

if (Get-Command eza -ErrorAction SilentlyContinue) {
    function ls { eza --color=always @args }
} else {
    function ls { Get-ChildItem @args }
}

function vim { nvim @args }
function v { nvim @args }
function lg { lazygit @args }
<#
.SYNOPSIS
    Launches superfile (spf), passing through all arguments.
#>
function s { spf @args }
function ld { lazydocker @args }
function open { start @args }
function c { Clear-Host }

function Test-UaElevated {
    <#
    .SYNOPSIS
        Returns whether this shell runs with an elevated (administrator) token.
    .OUTPUTS
        System.Boolean.
    #>
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    ([Security.Principal.WindowsPrincipal]$identity).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Get-ScoopJunction {
    <#
    .SYNOPSIS
        Lists the junctions of the installed Scoop apps.
    .DESCRIPTION
        Each app's "current" link, and the folders of the version it points to
        that Scoop keeps in its persist folder (listed in the app's manifest).
    .PARAMETER Root
        The Scoop folder.
    .OUTPUTS
        System.IO.DirectoryInfo. The junctions.
    #>
    param(
        [Parameter(Mandatory)]
        [string]$Root
    )

    $paths = foreach ($app in Get-ChildItem -LiteralPath (Join-Path $Root 'apps') -Directory -ErrorAction SilentlyContinue) {
        $current = Join-Path $app.FullName 'current'
        $current
        if (-not (Test-Path -LiteralPath (Join-Path $Root "persist\$($app.Name)"))) { continue }

        # read through the link's target: the link itself may be blocked
        $version = [string](Get-Item -LiteralPath $current -Force -ErrorAction SilentlyContinue).Target
        if (-not $version) { continue }
        $manifest = 'scoop-manifest.json', 'manifest.json' |
            ForEach-Object { Join-Path $version $_ } |
            Where-Object { Test-Path -LiteralPath $_ } |
            Select-Object -First 1
        if (-not $manifest) { continue }
        # an entry is a path, or a [path in the app, path in persist] pair
        (Get-Content -LiteralPath $manifest -Raw | ConvertFrom-Json).persist |
            Where-Object { $_ } |
            ForEach-Object { Join-Path $version @($_)[0] }
    }
    $paths |
        ForEach-Object { Get-Item -LiteralPath $_ -Force -ErrorAction SilentlyContinue } |
        Where-Object { $_.LinkType -eq 'Junction' }
}

function Repair-ScoopLink {
    <#
    .SYNOPSIS
        Recreates the Scoop links this process is not allowed to follow.
    .DESCRIPTION
        A scoop update run without administrator rights leaves links that fail
        over ssh and mosh (see Test-SymlinkBlocked), and with them the apps.
        Links created by an elevated process are trusted, and shells started by
        sshd are elevated here, so recreating a link repairs it for every shell.
        Only the link is deleted, never the folder it points to. Does nothing in
        a shell that is not elevated.
    .PARAMETER Root
        The Scoop folder.
    #>
    param(
        [string]$Root = $(if ($env:SCOOP) { $env:SCOOP } else { Join-Path $env:USERPROFILE 'scoop' })
    )

    if (-not (Test-UaElevated)) { return }

    # any path below a link will do for the test; it need not exist
    $blocked = @(Get-ScoopJunction -Root $Root |
        Where-Object { Test-SymlinkBlocked (Join-Path $_.FullName 'x') })
    foreach ($link in $blocked) {
        $path   = $link.FullName
        $target = [string]$link.Target
        try {
            # scoop marks the link read-only, which blocks deleting it
            & attrib.exe -R $path /L
            [IO.Directory]::Delete($path, $false)
            $null = New-Item -ItemType Junction -Path $path -Target $target -ErrorAction Stop
            & attrib.exe +R $path /L
        } catch {
            Write-Warning "could not repair ${path} -> ${target}: $($_.Exception.Message)"
        }
    }
}

if ($global:_OS -eq 'windows') { Repair-ScoopLink }

function Test-UaRemoteSession {
    <#
    .SYNOPSIS
        Returns whether this shell is being driven over SSH.
    .DESCRIPTION
        A psmux pane keeps the SSH_* variables it was opened with, so a pane opened at the
        desktop and later attached over SSH has none. Inside psmux the session's current
        SSH_CONNECTION (updated on attach) is asked for first; when psmux cannot answer, the
        shell's own SSH_CONNECTION / SSH_CLIENT decide.
    .OUTPUTS
        System.Boolean.
    #>
    if ($env:TMUX -and $env:PSMUX_SESSION) {
        $line = & psmux show-environment SSH_CONNECTION 2>$null
        if ($LASTEXITCODE -eq 0 -and $line) { return [bool]("$line" -like 'SSH_CONNECTION=*') }
    }
    [bool]($env:SSH_CONNECTION -or $env:SSH_CLIENT)
}

function ua-setup {
    <#
    .SYNOPSIS
        Registers the scheduled task that lets a remote ua run elevated without UAC.
    .DESCRIPTION
        Run once at the desktop: it asks for UAC a single time. See
        scripts/run-tasks/ua-elevated.ps1; remove the task with `ua-setup -Unregister`.
    .PARAMETER Unregister
        Remove the scheduled task instead.
    #>
    param([switch]$Unregister)

    $script = Join-Path $env:USERPROFILE 'dotfiles\scripts\run-tasks\ua-elevated.ps1'
    if ($Unregister) { & $script -Unregister } else { & $script -Register }
}

if ($global:_OS -eq 'windows') {
    function winget {
        <#
        .SYNOPSIS
            Runs winget; from an elevated shell, upgrades run without elevation.
        .DESCRIPTION
            winget refuses to upgrade user-scope packages from an elevated shell. See
            scripts/winget-unelevated.ps1. Everything but `upgrade` goes to winget unchanged.
        .EXAMPLE
            winget upgrade --all
        #>
        if ($args.Count -gt 1 -and $args[0] -in 'upgrade', 'update' -and (Test-UaElevated)) {
            & "$env:USERPROFILE\dotfiles\scripts\winget-unelevated.ps1" -WingetArgs $args
        } else {
            winget.exe @args
        }
    }
}

# update all: run the per-OS task list with the task runner's own tsx (installing its
# dependencies on first use); options such as --verbose or --help are passed through.
# winget installers elevate through UAC, whose dialog only appears on the desktop: in a remote
# session (SSH, psmux attached over SSH) that is not already elevated, the run goes through the
# elevated scheduled task registered by ua-setup instead, so it never waits on a dialog nobody
# can answer. --elevated forces that path locally too.
function ua {
    <#
    .SYNOPSIS
        Updates all system tools and packages (see scripts/run-tasks/update-<os>.yaml).
    .DESCRIPTION
        Runs the task runner on this OS's task list. On Windows, a remote shell without an
        elevated token runs it through the elevated scheduled task (see ua-setup).
    .EXAMPLE
        ua --verbose
    #>
    $runner = "$env:USERPROFILE\dotfiles\scripts\run-tasks"
    $tsx = "$runner\node_modules\tsx\dist\cli.mjs"
    # esbuild's binary is platform-specific; node_modules synced from another OS lacks it
    $esbuild = "$runner\node_modules\@esbuild\" + (node -p "process.platform + '-' + process.arch")
    if (-not (Test-Path $tsx) -or -not (Test-Path $esbuild)) {
        Write-Host "ua: installing task runner dependencies..."
        npm ci --prefix $runner --silent
        if ($LASTEXITCODE -ne 0) { return }
    }

    $isHelp = ($args -contains '--help') -or ($args -contains '-h')
    $forceElevated = $args -contains '--elevated'
    $runnerArgs = @($args | Where-Object { $_ -ne '--elevated' })
    if ($global:_OS -eq 'windows' -and -not $isHelp -and -not (Test-UaElevated) -and
        ($forceElevated -or (Test-UaRemoteSession))) {
        # passed by name as an array, so flags such as --verbose are not parsed as parameters
        & "$runner\ua-elevated.ps1" -Run -RunnerArgs $runnerArgs
        return
    }

    node $tsx "$runner\run-tasks.ts" "$runner\update-$($global:_OS).yaml" @runnerArgs
}

function adb-tunnel {
    <#
    .SYNOPSIS
        Opens the SSH tunnel to the adb server next to the USB Android devices on the remote device host.
    .DESCRIPTION
        Runs scripts/android-remote/adb-tunnel.ps1 in the foreground; Ctrl-C closes it. See
        scripts/android-remote/README.md.
    #>
    & "$env:USERPROFILE\dotfiles\scripts\android-remote\adb-tunnel.ps1" @args
}

function mirror-ms3a {
    <#
    .SYNOPSIS
        Mirrors and controls an Android device on the remote device host with scrcpy, over adb-tunnel.
    .DESCRIPTION
        Runs scripts/android-remote/mirror-ms3a.ps1: the MS3A by default, another device with -Serial.
    .EXAMPLE
        mirror-ms3a -Serial 40e2e4a3
    #>
    & "$env:USERPROFILE\dotfiles\scripts\android-remote\mirror-ms3a.ps1" @args
}

function adb-remote {
    <#
    .SYNOPSIS
        Points this shell's adb at the server behind adb-tunnel.
    .DESCRIPTION
        Sets ADB_SERVER_SOCKET for this shell only, never machine-wide (see
        scripts/android-remote/README.md).
    #>
    $env:ADB_SERVER_SOCKET = 'tcp:localhost:5038'
}

# claude code aliases
function cc { claude --dangerously-skip-permissions @args }
function ccs { & "$env:USERPROFILE\dotfiles\scripts\ccswitch.ps1" @args }
function ccl { ccs --list }
function Start-ClaudeAs {
    <#
    .SYNOPSIS
        Switches to an account and starts Claude Code, unless the switch failed.
    .PARAMETER Account
        The account, as `ccs --switch-to` takes it.
    .PARAMETER ClaudeArgs
        Arguments for Claude Code.
    #>
    param([Parameter(Mandatory)][string]$Account, [object[]]$ClaudeArgs = @())

    & "$env:USERPROFILE\dotfiles\scripts\ccswitch.ps1" --switch-to $Account
    if ($?) { cc @ClaudeArgs }
}
function cc1 { Start-ClaudeAs 1 $args }
function cc2 { Start-ClaudeAs 2 $args }

# cc3: GitHub Copilot (claude-opus-5.5) through a local copilot-proxy-api, switched like
# an account: running sessions follow it too (see scripts\ccswitch.ps1)
function cc3 { Start-ClaudeAs copilot $args }
# stop the background proxy started by cc3
function cc3-stop {
    Get-CimInstance Win32_Process -Filter "Name = 'node.exe'" |
        Where-Object CommandLine -Match 'copilot-proxy-api.*start' |
        ForEach-Object { Stop-Process -Id $_.ProcessId -Force; Write-Host "cc3: proxy stopped" }
}

<#
.SYNOPSIS
    Picks worktrees of a repo under development\repos and replaces their submodule junctions with empty folders.
.EXAMPLE
    unjunction mgnt.magnet
#>
function unjunction { & "$env:USERPROFILE\dotfiles\scripts\worktree-unjunction.ps1" @args }

# dotfiles-sync: keep this repo and the other one in sync (see scripts/dotfiles-sync.sh)
function dotfiles-sync {
    <#
    .SYNOPSIS
        Runs dotfiles-sync from PowerShell.
    .DESCRIPTION
        On Windows this is the native scripts/dotfiles-sync.ps1, run in its own
        pwsh process (it needs PowerShell 7 and exits with a status code);
        elsewhere it is scripts/dotfiles-sync.sh. The repo is
        $env:DOTFILES_SYNC_REPO when set - put it in profile.local.ps1 when the
        repo does not live at ~\dotfiles - and ~\dotfiles otherwise.
        Arguments are passed through: dotfiles-sync export, dotfiles-sync import...
    .EXAMPLE
        dotfiles-sync status
    #>
    $repo = if ($env:DOTFILES_SYNC_REPO) { $env:DOTFILES_SYNC_REPO } else { Join-Path $HOME 'dotfiles' }

    if ($global:_OS -eq 'windows') {
        $script = Join-Path $repo 'scripts\dotfiles-sync.ps1'
        if (-not (Test-Path -LiteralPath $script)) {
            Write-Error "dotfiles-sync: $script not found (set `$env:DOTFILES_SYNC_REPO)"
            return
        }
        $pwsh = if ($PSVersionTable.PSVersion.Major -ge 7) { (Get-Process -Id $PID).Path } else { 'pwsh' }
        & $pwsh -NoProfile -File $script -C $repo @args
        return
    }

    $script = Join-Path $repo 'scripts/dotfiles-sync.sh'
    if (-not (Test-Path -LiteralPath $script)) {
        Write-Error "dotfiles-sync: $script not found (set `$env:DOTFILES_SYNC_REPO)"
        return
    }
    & bash $script -C $repo @args
}

# shell integrations
if (Get-Command fzf -ErrorAction SilentlyContinue) {
    try { 
        $out = & fzf --powershell 2>$null | Out-String
        if (-not [string]::IsNullOrWhiteSpace($out)) { Invoke-Expression $out }
    } catch { }
}
if (Get-Command zoxide -ErrorAction SilentlyContinue) {
    try {
        $out = & zoxide init powershell 2>$null | Out-String
        if (-not [string]::IsNullOrWhiteSpace($out)) { Invoke-Expression $out }
    } catch { }
}
if (Get-Command mole -ErrorAction SilentlyContinue) {
    try { 
        $out = & mole completion powershell 2>$null | Out-String
        if (-not [string]::IsNullOrWhiteSpace($out)) { Invoke-Expression $out }
    } catch { }
}
if (Get-Command carapace -ErrorAction SilentlyContinue) {
    try {
        $env:CARAPACE_BRIDGES = 'zsh,fish,bash,inshellisense' # optional
        Set-PSReadLineOption -Colors @{ "Selection" = "`e[7m" }
        Set-PSReadlineKeyHandler -Key Tab -Function MenuComplete
        carapace _carapace powershell | Out-String | Invoke-Expression
    } catch { }
}

## inside a session: persist the cwd and refresh the status line on every
## directory change - the equivalent of the chpwd hook in .zshrc. The previous
## handler is captured and called first so this chains onto zoxide's hook rather
## than replacing it.
##
## A Rex pane's status bar psmux only needs the refresh. Autosave must not start
## there: psmux commands in such a pane reach only its own psmux, so the one
## machine-wide save loop would watch that pane instead of the regular sessions.
if ($env:TMUX -and $env:PSMUX_SESSION) {
    try { Start-PsmuxStatsDaemon } catch { }
    if (-not (Test-RexBarPane)) {
        try { Start-PsmuxAutosave } catch { }
        $global:_PsmuxPwdFile = Get-PsmuxPwdFile $env:PSMUX_SESSION
    }

    $global:_PsmuxPrevLocationHook = $ExecutionContext.SessionState.InvokeCommand.LocationChangedAction

    $ExecutionContext.SessionState.InvokeCommand.LocationChangedAction = {
        param($Source, $EventArgs)

        if ($global:_PsmuxPrevLocationHook) {
            try { & $global:_PsmuxPrevLocationHook $Source $EventArgs } catch { }
        }
        try {
            if ($global:_PsmuxPwdFile) {
                Set-Content -LiteralPath $global:_PsmuxPwdFile -Value $EventArgs.NewPath.Path -Encoding utf8
            }
            if ('RexTabIcon' -as [type]) {
                [RexTabIcon]::SetDirectory((Get-Location -PSProvider FileSystem).ProviderPath)
            }
            & psmux refresh-client -S 2>$null | Out-Null
        } catch { }
    }
}

function Import-FzfTab {
    <#
    .SYNOPSIS
        Loads PSFzf on first use, as loading it with the profile would slow down
        every new shell.
    .OUTPUTS
        System.Boolean. Whether PSFzf is loaded.
    #>
    if (Get-Module PSFzf) { return $true }
    try {
        Import-Module PSFzf -Global -ErrorAction Stop
        Set-PsFzfOption -TabContinuousTrigger '/'
        # carapace colors its descriptions, and ends completions with a space, which
        # PSFzf would quote and adds by itself
        $env:_PSFZF_FZF_DEFAULT_OPTS = "$env:FZF_DEFAULT_OPTS --ansi"
        $env:CARAPACE_NOSPACE = '*'
        $true
    } catch { $false }
}

# Configure PSReadLine for better interactive experience (similar to zsh-autosuggestions/syntax-highlighting)
Import-Module PSReadLine -ErrorAction SilentlyContinue
if (Get-Module PSReadLine) {
    # Inline suggestions (the zsh-autosuggestions equivalent).
    #
    # Setting this here alone is not enough: PSReadLine resets PredictionSource
    # to None somewhere between the profile finishing and the first interactive
    # prompt. Measured in a psmux pane - `pwsh -Command` reports History at the
    # end of the profile, while the live prompt in the same setup reports None,
    # and re-applying the option by hand at that prompt makes suggestions appear
    # immediately. So set it twice: once here, and once more on the first idle,
    # which happens after the reset. MaxTriggerCount makes that a one-shot.
    try {
        Set-PSReadLineOption -PredictionSource HistoryAndPlugin -PredictionViewStyle InlineView -ErrorAction Stop
    } catch { }

    $null = Register-EngineEvent -SourceIdentifier PowerShell.OnIdle -MaxTriggerCount 1 -Action {
        try {
            Set-PSReadLineOption -PredictionSource HistoryAndPlugin -PredictionViewStyle InlineView
        } catch { }
    }

    # No audible bell. PSReadLine beeps on its own for a failed or ambiguous
    # completion, independently of the terminal's bell setting, so silencing it
    # here is what actually stops the beeping on Tab.
    try { Set-PSReadLineOption -BellStyle None -ErrorAction Stop } catch { }

    # Completions in an fzf picker, the fzf-tab equivalent.
    Set-PSReadLineKeyHandler -Key Tab -BriefDescription FzfTabCompletion -ScriptBlock {
        if (Import-FzfTab) { Invoke-FzfTabCompletion } else { [Microsoft.PowerShell.PSConsoleReadLine]::MenuComplete() }
    }

    # Word motions.
    #
    # .config/komorebi/komorebic-hotkeys.ahk rewrites Alt+Arrow to Ctrl+Arrow
    # system-wide ("Option + Arrows -> Ctrl + Arrows"), so pressing Alt+Left in a
    # terminal delivers Ctrl+Left and the Alt+LeftArrow handler below is never
    # reached. Binding Ctrl+Arrow to line-start/end therefore made Alt+Arrow jump
    # to the start of the line instead of a word.
    #
    # .zshrc resolves this by binding both encodings - \e[1;3D (Alt) and \e[1;5D
    # (Ctrl) - to the same word motion, and leaving Home/End for line ends. Same
    # thing here, so the chord behaves identically whichever shell it lands in.
    # Forward is ForwardWord, not NextWord: when an inline suggestion is showing
    # it accepts the next word of it (zsh-autosuggestions' partial accept), and
    # with no suggestion it still moves a word. AcceptNextSuggestionWord does the
    # first half only and is inert the rest of the time, so it is the worse pick.
    Set-PSReadLineKeyHandler -Key 'Ctrl+d' -Function DeleteCharOrExit
    Set-PSReadLineKeyHandler -Key Alt+LeftArrow -Function BackwardWord
    Set-PSReadLineKeyHandler -Key Ctrl+LeftArrow -Function BackwardWord
    Set-PSReadLineKeyHandler -Key Alt+RightArrow -Function ForwardWord
    Set-PSReadLineKeyHandler -Key Ctrl+RightArrow -Function ForwardWord

    # Delete back one word, stopping on the delimiters set below - so
    # `foo bar_baz` loses only `baz`. Outside psmux, Alt+Backspace arrives as
    # ESC DEL, which this handler catches; inside psmux it arrives as Ctrl+W
    # (see .psmux.conf), which PSReadLine binds to the same function. AHK
    # remaps the chord to Ctrl+Backspace everywhere except terminal windows,
    # so it reaches the shell untouched.
    Set-PSReadLineKeyHandler -Key Alt+Backspace -Function BackwardKillWord
    Set-PSReadLineKeyHandler -Key Home -Function BeginningOfLine
    Set-PSReadLineKeyHandler -Key End -Function EndOfLine

    # Stop word motions on punctuation too. .zshrc sets WORDCHARS='' so every
    # non-alphanumeric character is a boundary; PSReadLine's default delimiter
    # set omits _ ~ @ # $ % < > and the backtick, which is why jumps overshot
    # through things like paths and variable names.
    try {
        Set-PSReadLineOption -WordDelimiters ';:,.[]{}()/\|!?^&*-=+_''"`~@#$%<>–—―' -ErrorAction Stop
    } catch { }

    # History, as in .zshrc: HISTSIZE, and hist_ignore_space.
    Set-PSReadLineOption -MaximumHistoryCount 10000 -AddToHistoryHandler {
        param([string]$line)
        if ($line.StartsWith(' ')) { return $false }
        [Microsoft.PowerShell.PSConsoleReadLine]::GetDefaultAddToHistoryOption($line)
    }

    # History search
    Set-PSReadLineKeyHandler -Key UpArrow -Function HistorySearchBackward
    Set-PSReadLineKeyHandler -Key DownArrow -Function HistorySearchForward
    Set-PSReadLineKeyHandler -Key 'Ctrl+r' -Function ReverseSearchHistory
    Set-PSReadLineKeyHandler -Key 'Ctrl+s' -Function ForwardSearchHistory
}

# machine-specific settings kept outside the repo (see .syncignore)
$localProfile = Join-Path $env:USERPROFILE 'profile.local.ps1'
if (Test-Path -LiteralPath $localProfile) { . $localProfile }
