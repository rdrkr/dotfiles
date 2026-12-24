<#
.SYNOPSIS
    Cross-platform dotfiles installer for native Windows.

.DESCRIPTION
    Manages dotfiles restore, backup, and scheduled backups using winget
    and PowerShell symlinks. This is the Windows-native counterpart to
    install.sh (which covers macOS, Linux, and WSL).

.PARAMETER Command
    The action to perform: restore, backup, or schedule.

.PARAMETER DryRun
    Run in dry-run mode without making any changes.

.PARAMETER Skip
    Package managers restore leaves alone, comma-separated (winget, scoop,
    npm, pipx, bun, pacman). Also forwarded to install.sh inside WSL, so
    Linux-side names (apt, brew, nix) are accepted too.

.EXAMPLE
    .\install.ps1 restore
    .\install.ps1 backup -DryRun
    .\install.ps1 restore -Skip npm,bun
    .\install.ps1 schedule
#>

param(
    [Parameter(Position = 0)]
    [string]$Command,

    [Alias("d")]
    [switch]$DryRun,

    [Alias("s")]
    [string[]]$Skip = @(),

    [Alias("h")]
    [switch]$Help
)

# --- Configuration ---
$ESC = [char]27
$NC = "$($ESC)[0m"
$C_LAVENDER = "$($ESC)[38;2;180;190;254m"
$C_BLUE = "$($ESC)[38;2;137;180;250m"
$C_PEACH = "$($ESC)[38;2;250;179;135m"

# Enable ANSI colors for Windows PowerShell (5.1)
if ($PSVersionTable.PSVersion.Major -le 5) {
    try {
        $Signature = @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern IntPtr GetStdHandle(int nStdHandle);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetConsoleMode(IntPtr hConsoleHandle, out uint lpMode);
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool SetConsoleMode(IntPtr hConsoleHandle, uint dwMode);
'@
        $null = Add-Type -MemberDefinition $Signature -Name "Win32" -Namespace "Win32" -ErrorAction SilentlyContinue
        $handle = [Win32.Win32]::GetStdHandle(-11) # STDOUT
        $mode = 0
        if ([Win32.Win32]::GetConsoleMode($handle, [ref]$mode)) {
            $null = [Win32.Win32]::SetConsoleMode($handle, $mode -bor 4)
        }
    } catch { }
}

$ValidCommands = @("restore", "backup", "schedule", "help")

# -File invocations hand "-Skip a,b" over as a single string, so split here too.
$SkipManagers = @($Skip | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim().ToLower() } | Where-Object { $_ })
if ($Command -and $Command -notin $ValidCommands) {
    Write-Host "${C_PEACH}X Invalid command: $Command. Valid commands are: $($ValidCommands -join ', ')${NC}"
    exit 1
}

# --- Admin Gate ---
# Require elevation upfront for any command that changes system state.
# Developer Mode, wsl --install, and some winget packages all need admin;
# a single early check produces one clear message instead of per-step
# warnings mid-run. Skipped for help/dry-run since those don't mutate, and
# for backup, which the hourly task runs without elevation.
$needsAdmin = if ($Command) { $Command -in @("restore", "schedule") } else { $true }
if ($needsAdmin -and -not $Help -and -not $DryRun) {
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        Write-Host "${C_PEACH}X This script must be run from an Administrator PowerShell.${NC}"
        Write-Host "${C_YELLOW}! Right-click 'Windows Terminal' (or 'PowerShell') and pick 'Run as Administrator', then re-run:${NC}"
        return
    }
}

$DotfilesDir = Join-Path $env:USERPROFILE "dotfiles"
$DotfilesRepo = if ($env:DOTFILES_REPO) { $env:DOTFILES_REPO } else { 'https://github.com/rdrkr/dotfiles.git' }

# Force wsl.exe to emit UTF-8 instead of UTF-16 LE. Without this, commands
# like `wsl --list --quiet` return strings riddled with NUL bytes that break
# regex/string comparisons in PowerShell.
$env:WSL_UTF8 = "1"

# --- Bootstrap ---
# When invoked remotely (irm ... | iex), $MyInvocation.MyCommand.Definition
# will not point to a file inside the repo. Detect this and bootstrap.
function Test-IsLocal {
    $scriptPath = $MyInvocation.ScriptName
    if (-not $scriptPath) { return $false }
    $parentDir = Split-Path -Parent $scriptPath
    return (Test-Path (Join-Path $parentDir ".git"))
}

function Wait-ForExit {
    <#
    .SYNOPSIS
        Pauses so the user can read output before the window closes.
        Falls back to Read-Host when the host doesn't support RawUI.ReadKey
        (e.g., ISE, VS Code integrated terminal).
    #>
    param([string]$Message = "Press Enter to close...")
    Write-Host ""
    Write-Host $Message
    try {
        $null = $Host.UI.RawUI.ReadKey("NoEcho,IncludeKeyDown")
    }
    catch {
        $null = Read-Host
    }
}

function Invoke-Bootstrap {
    <#
    .SYNOPSIS
        Installs git via winget, clones the repo, and re-executes locally.

    .NOTES
        Uses `return` instead of `exit` throughout. When this script is run
        via `irm ... | iex`, calling `exit` terminates the user's interactive
        PowerShell session (closing the terminal window). Returning instead
        just stops the bootstrap scriptblock and leaves the session alive.
    #>
    Write-Host "${C_BLUE}=== Bootstrapping dotfiles ===${NC}"

    # Ensure winget is available
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Write-Host "${C_PEACH}X winget not found. Please install App Installer from the Microsoft Store.${NC}"
        return
    }

    # Install git if missing
    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Write-Host "Installing git..."
        winget install --id Git.Git --accept-package-agreements --accept-source-agreements --silent
        # Refresh PATH so git is available in this session
        $env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
    }

    # Clone or pull
    if (Test-Path (Join-Path $DotfilesDir ".git")) {
        Write-Host "Dotfiles repo already exists. Pulling latest changes..."
        git -C $DotfilesDir pull origin main
        if ($LASTEXITCODE -ne 0) {
            Write-Host "${C_PEACH}X Failed to pull latest changes.${NC}"
            return
        }
    }
    else {
        Write-Host "Cloning dotfiles repo..."
        git clone $DotfilesRepo $DotfilesDir
        if ($LASTEXITCODE -ne 0) {
            Write-Host "${C_PEACH}X Failed to clone dotfiles repo.${NC}"
            # Attempt to fix partial clone/checkout if it failed due to paths (e.g. symlinks)
            if (Test-Path $DotfilesDir) {
                 Write-Host "Attempting to restore checkout..."
                 git -C $DotfilesDir restore --source=HEAD :/
            }

            if (-not (Test-Path (Join-Path $DotfilesDir "install.ps1"))) {
                 Write-Host "${C_PEACH}X Bootstrap failed: Repo cloned but checkout is incomplete.${NC}"
                 return
            }
        }
    }

    # Re-execute from the cloned repo
    $localScript = Join-Path $DotfilesDir "install.ps1"
    if (-not (Test-Path $localScript)) {
        Write-Host "${C_PEACH}X Could not find local install.ps1 at $localScript. Bootstrap failed.${NC}"
        return
    }

    Write-Host "Handing off to local install.ps1..."
    $effectiveCommand = if ($Command) { $Command } else { "restore" }
    $forwardArgs = @($effectiveCommand)
    if ($SkipManagers.Count -gt 0) { $forwardArgs += @("-Skip", ($SkipManagers -join ',')) }

    # Try pwsh first, then powershell.exe
    $exe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { "pwsh" } else { "powershell.exe" }

    # Use -File to avoid ampersand parser issues. -ExecutionPolicy Bypass ensures it runs.
    if ($exe -eq "pwsh") {
        pwsh -NoProfile -ExecutionPolicy Bypass -File "$localScript" @forwardArgs
    }
    else {
        powershell.exe -NoProfile -ExecutionPolicy Bypass -File "$localScript" @forwardArgs
    }

    $childExit = $LASTEXITCODE
    if ($childExit -ne 0) {
        Write-Host "${C_PEACH}X Local execution failed with exit code $childExit.${NC}"
    }
    # Intentionally no `exit` here -- returning normally keeps the caller's
    # interactive session (and its terminal window) open.
}

if (-not (Test-IsLocal)) {
    try {
        Invoke-Bootstrap
    }
    catch {
        Write-Host "${C_PEACH}X A bootstrap error occurred: $($_.Exception.Message)${NC}"
    }
    # Stop here -- the rest of this file expects to run from a cloned repo
    # on disk, which is not the case when invoked via `irm | iex`.
    # `return` at script scope ends the iex scriptblock without closing
    # the user's PowerShell session.
    return
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition
$WingetPackagesFile = Join-Path $ScriptDir ".config\winget-packages.txt"
$ScoopBucketsFile = Join-Path $ScriptDir ".config\scoop-buckets.txt"
$ScoopPackagesFile = Join-Path $ScriptDir ".config\scoop-packages.txt"
# npm/pipx/bun lists are per OS: each machine's backup would otherwise
# overwrite the other's list whenever dotfiles-sync carries it across
$NpmGlobalFile = Join-Path $ScriptDir ".config\npm-global-packages-windows.txt"
$PipxPackagesFile = Join-Path $ScriptDir ".config\pipx-packages-windows.txt"
$BunPackagesFile = Join-Path $ScriptDir ".config\bun-packages-windows.txt"
$PowerShellModulesFile = Join-Path $ScriptDir ".config\powershell-modules.txt"
$PersonalizationRegFile = Join-Path $ScriptDir ".config\windows-personalization.reg"
$StartupRegFile = Join-Path $ScriptDir ".config\windows-startup.reg"
$StartupFolderDir = Join-Path $ScriptDir ".config\windows-startup"
$WindowsTerminalConfigDir = Join-Path $ScriptDir ".config\windows-terminal"
$WindowsTerminalLocalState = Join-Path $env:LOCALAPPDATA "Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState"
$WarpConfigDir = Join-Path $ScriptDir ".warp"
$WarpLocalState = Join-Path $env:LOCALAPPDATA "warp\Warp\config"
$WallpapersDir = Join-Path $ScriptDir ".wallpapers"
$DotfilesTarget = $env:USERPROFILE

# --- Colors (ANSI escape sequences) ---
$C_SAPPHIRE = "$($ESC)[38;2;116;199;236m"
$C_SKY = "$($ESC)[38;2;137;220;235m"
$C_TEAL = "$($ESC)[38;2;148;226;213m"
$C_GREEN = "$($ESC)[38;2;166;227;161m"
$C_YELLOW = "$($ESC)[38;2;249;226;175m"

# --- Logo ---
function Print-Logo {
    Write-Host "${C_LAVENDER} ____        _    __ _ _           ${NC}"
    Write-Host "${C_BLUE}|  _ \  ___ | |_ / _(_) | ___  ___ ${NC}"
    Write-Host "${C_SAPPHIRE}| | | |/ _ \| __| |_| | |/ _ \/ __|${NC}"
    Write-Host "${C_SKY}| |_| | (_) | |_|  _| | |  __/\__ \ ${NC}"
    Write-Host "${C_TEAL}|____/ \___/ \__|_| |_|_|\___||___/${NC}"
    Write-Host ""
}

# --- Utility Functions ---
function Print-Header {
    param([string]$Message)
    Write-Host "${C_BLUE}=================================================${NC}"
    Write-Host "${C_LAVENDER} $Message ${NC}"
    Write-Host "${C_BLUE}=================================================${NC}"
}

function Print-Success {
    param([string]$Message)
    Write-Host "${C_GREEN}+ $Message${NC}"
}

function Print-Warning {
    param([string]$Message)
    Write-Host "${C_YELLOW}! $Message${NC}"
}

function Print-Error {
    param([string]$Message)
    Write-Host "${C_PEACH}X $Message${NC}"
}

function Print-Help {
    Print-Logo
    Write-Host 'Usage: .\install.ps1 <command> [options]'
    Write-Host ""
    Write-Host "Commands:"
    Write-Host "  restore      Restore dotfiles and install dependencies"
    Write-Host "  backup       Update package lists with current setup"
    Write-Host "  schedule     Schedule hourly backups using Task Scheduler"
    Write-Host ""
    Write-Host "Options:"
    Write-Host "  -Help, -h       Show this help message and exit"
    Write-Host "  -DryRun, -d     Run in dry-run mode (no changes will be made)"
    Write-Host "  -Skip, -s LIST  Package managers restore skips, comma-separated:"
    Write-Host "                  winget, scoop, npm, pipx, bun, pwsh (modules), pacman (MSYS2);"
    Write-Host "                  forwarded to install.sh in WSL (apt, brew, nix, ...)"
}

function Run-Command {
    <#
    .SYNOPSIS
        Executes a command or prints it in dry-run mode.
    #>
    param([string]$Cmd)
    if ($DryRun) {
        Write-Host "${C_YELLOW}`[DRY RUN`] Would execute: $Cmd${NC}"
    }
    else {
        Invoke-Expression $Cmd
    }
}

function Invoke-RepoGit {
    <#
    .SYNOPSIS
        Runs a git command in the dotfiles repo, or prints it in dry-run mode.
        Throws when git fails.
    .PARAMETER Arguments
        The git command line, without "git".
    #>
    param([Parameter(Mandatory)][string]$Arguments)

    $global:LASTEXITCODE = 0
    Run-Command "git -C '$ScriptDir' $Arguments"
    if ($LASTEXITCODE -ne 0) { throw "git $Arguments failed (exit code $LASTEXITCODE)" }
}

# --- Symlink Creation (stow alternative) ---
function Get-StowIgnorePatterns {
    <#
    .SYNOPSIS
        Parses .stowrc at the repo root and returns user-supplied ignore
        regex patterns.

    .DESCRIPTION
        Each `--ignore=<regex>` line contributes one pattern. Blank lines and
        comments (`#`) are skipped. Matches GNU Stow's semantics: each pattern
        is a regex matched against a path's basename.
    #>
    $stowrc = Join-Path $ScriptDir ".stowrc"
    if (-not (Test-Path $stowrc)) { return @() }

    $patterns = @()
    foreach ($line in Get-Content $stowrc) {
        $trimmed = $line.Trim()
        if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
        if ($trimmed -match '^--ignore=(.+)$') {
            $patterns += $matches[1].Trim()
        }
    }
    return $patterns
}

function Test-RepoVersion {
    <#
    .SYNOPSIS
        Returns whether a file is the current or an earlier version of a file in
        the repo, so that replacing it loses nothing.
    .PARAMETER Path
        The file to test.
    .PARAMETER Name
        The repo file's path, relative to the repo.
    .OUTPUTS
        System.Boolean.
    #>
    param([string]$Path, [string]$Name)

    $blob = git -C $ScriptDir hash-object "--path=$Name" -- $Path
    if (-not $blob) { return $false }
    if ($blob -eq (git -C $ScriptDir hash-object "--path=$Name" -- (Join-Path $ScriptDir $Name))) { return $true }
    # raw lines: ":<old mode> <new mode> <old blob> <new blob> <status><tab><path>"
    $versions = git -C $ScriptDir log --format= --raw --no-abbrev -- $Name | ForEach-Object { ($_ -split ' ')[2, 3] }
    $blob -in $versions
}

function Test-LoadsRepoFile {
    <#
    .SYNOPSIS
        Returns whether a file in the home directory is a small one that loads the
        repo's version itself, such as a .psmux.conf with
        `source-file '~/dotfiles/.psmux.conf'`.
    .PARAMETER Path
        The file to test.
    .PARAMETER Name
        The repo file's name.
    .OUTPUTS
        System.Boolean.
    #>
    param([string]$Path, [string]$Name)

    $repo = [regex]::Escape((Split-Path $ScriptDir -Leaf))
    [bool]((Get-Content -LiteralPath $Path -Raw) -match "(?m)^\s*(source|source-file|\.)\s.*$repo[\\/]$([regex]::Escape($Name))")
}

function Create-Symlinks {
    <#
    .SYNOPSIS
        Creates symlinks from the dotfiles directory into the user's home,
        mirroring what GNU Stow does on Unix systems.
    #>
    Print-Header "Creating symlinks..."

    # Windows privilege strategy:
    #   - Directories -> Junction (no admin, no Developer Mode required)
    #   - Files       -> SymbolicLink as administrator, else HardLink (see New-FileLink)
    #
    # Layout strategy (mirrors stow on Unix):
    #   - .config/* is expanded per-child so ~/.config can coexist with non-repo tools
    #   - All other top-level directories are junctioned whole into $HOME
    #   - Top-level files are linked into $HOME
    # Ignore list has two layers, mirroring GNU Stow:
    #   1. Built-in defaults: VCS metadata + README/LICENSE (stow always
    #      ignores these regardless of .stowrc).
    #   2. User patterns from .stowrc (each `--ignore=<regex>` line). Stow
    #      treats each ignore entry as a regex matched against the basename.
    $builtinIgnoreRegex = @(
        '^\.git$', '^\.gitignore$', '^\.gitmodules$',
        '^RCS$', '^CVS$', '^\.svn$', '^_darcs$', '^\.hg$',
        '^README.*', '^LICENSE.*', '^COPYING$',
        '^\.DS_Store$'
    )
    $userIgnoreRegex = Get-StowIgnorePatterns
    $allIgnoreRegex = $builtinIgnoreRegex + $userIgnoreRegex

    function Test-IsIgnored([string]$name) {
        foreach ($pat in $allIgnoreRegex) {
            if ($name -match $pat) { return $true }
        }
        return $false
    }

    # Helper: create a junction at $dest pointing to $src.
    function New-JunctionLink($dest, $src, $label) {
        if (Test-Path -LiteralPath $dest) {
            Print-Warning "Already exists, skipping: $dest"
            $script:skipped++
            return
        }
        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would link: $dest -> $src"
            return
        }
        try {
            $escDest = [Management.Automation.WildcardPattern]::Escape($dest)
            $escSrc = [Management.Automation.WildcardPattern]::Escape($src)
            New-Item -ItemType Junction -Path $escDest -Target $escSrc -ErrorAction Stop | Out-Null
            Print-Success "Linked: $dest -> $src"
            $script:linked++
        }
        catch {
            Print-Error "Failed to link ${label}: $($_.Exception.Message)"
            $script:failed++
        }
    }

    # Helper: link the file $dest to $src. git replaces a file when it updates it,
    # which leaves a hard link at the old version, so run as administrator this makes
    # symlinks. Without, it makes hard links and renews them on every run: sshd's
    # sessions can't follow symlinks created without administrator rights.
    function New-FileLink($dest, $src, $label) {
        $existing = Get-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
        if ($existing.LinkType -eq 'SymbolicLink' -or ($existing -and (Test-LoadsRepoFile $dest $label))) {
            Print-Warning "Already exists, skipping: $dest"
            $script:skipped++
            return
        }
        if ($existing -and -not (Test-RepoVersion $dest $label)) {
            Print-Warning "Has content of its own, not linked: $dest (compare it with $src, then delete it to link it)"
            $script:skipped++
            return
        }
        $type = if (Test-IsAdmin) { 'SymbolicLink' } else { 'HardLink' }
        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would link: $dest -> $src ($type)"
            return
        }
        $new = "$dest.dotfiles-new"
        try {
            $escNew = [Management.Automation.WildcardPattern]::Escape($new)
            $escSrc = [Management.Automation.WildcardPattern]::Escape($src)
            New-Item -ItemType $type -Path $escNew -Target $escSrc -Force -ErrorAction Stop | Out-Null
            Move-Item -LiteralPath $new -Destination $dest -Force -ErrorAction Stop
            Print-Success "Linked: $dest -> $src"
            $script:linked++
        }
        catch {
            Remove-Item -LiteralPath $new -Force -ErrorAction SilentlyContinue
            Print-Error "Failed to link ${label}: $($_.Exception.Message)"
            $script:failed++
        }
    }

    $script:linked = 0
    $script:skipped = 0
    $script:failed = 0

    $topLevel = Get-ChildItem -Path $ScriptDir -Force | Where-Object { -not (Test-IsIgnored $_.Name) }

    $configTarget = Join-Path $DotfilesTarget ".config"
    if (Test-Path -LiteralPath $configTarget) {
        $configItem = Get-Item -LiteralPath $configTarget -Force -ErrorAction SilentlyContinue
        if ($configItem -and -not $configItem.LinkType) {
            if ($DryRun) {
                Print-Warning "`[DRY RUN`] Would remove existing directory to replace with symlink: $configTarget"
            }
            else {
                Print-Warning "Removing existing directory to replace with symlink: $configTarget"
                Remove-Item -Path $configTarget -Recurse -Force
            }
        }
    }

    foreach ($item in $topLevel) {
        if ($item.PSIsContainer) {
            # Top-level directory: junction whole thing into $HOME
            New-JunctionLink (Join-Path $DotfilesTarget $item.Name) $item.FullName $item.Name
        }
        else {
            # Top-level file: link into $HOME
            New-FileLink (Join-Path $DotfilesTarget $item.Name) $item.FullName $item.Name
        }
    }

    Print-Success "Symlinks: $($script:linked) linked, $($script:skipped) skipped, $($script:failed) failed."
    if ($script:failed -gt 0) {
        throw "Symlink creation had $($script:failed) failure(s)."
    }
}


function Test-IsAdmin {
    <#
    .SYNOPSIS
        Returns $true if the current session is elevated (Administrator).
    #>
    $principal = [Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()
    return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
}

function Enable-DeveloperMode {
    <#
    .SYNOPSIS
        Enables Windows Developer Mode by setting the AppModelUnlock flag in
        HKLM. Developer Mode lets non-admin users create SymbolicLinks and
        enables sideloading; it's a one-time, machine-scope flip.
    #>
    Print-Header "Enabling Windows Developer Mode..."
    $regPath = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock"
    $valueName = "AllowDevelopmentWithoutDevLicense"

    $current = Get-ItemProperty -Path $regPath -Name $valueName -ErrorAction SilentlyContinue
    if ($current -and $current.$valueName -eq 1) {
        Print-Success "Developer Mode is already enabled."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set $regPath\$valueName = 1 (enables Developer Mode)."
        return
    }

    try {
        if (-not (Test-Path $regPath)) {
            New-Item -Path $regPath -Force -ErrorAction Stop | Out-Null
        }
        New-ItemProperty -Path $regPath -Name $valueName -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
        Print-Success "Developer Mode enabled."
    }
    catch {
        Print-Error "Failed to enable Developer Mode: $($_.Exception.Message)"
    }
}

function Configure-GitDefaults {
    <#
    .SYNOPSIS
        Configures global git defaults: LF line endings and long path support.

    .DESCRIPTION
        Sets core.autocrlf=input so CRLF is converted to LF on commit but
        checkout leaves files as-is, core.eol=lf so new files use Unix
        line endings, and core.fileMode=false so permission differences
        between Unix (755) and Windows (644) are ignored. These are global
        (--global) settings so they apply to every repo on the machine.
    #>
    Print-Header "Configuring git defaults..."

    if (-not (Get-Command git -ErrorAction SilentlyContinue)) {
        Print-Warning "git not found. Skipping git configuration."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set git config --global core.autocrlf input"
        Print-Warning "`[DRY RUN`] Would set git config --global core.eol lf"
        Print-Warning "`[DRY RUN`] Would set git config --global core.fileMode false"
        return
    }

    try {
        git config --global core.autocrlf input
        git config --global core.eol lf
        git config --global core.fileMode false
        Print-Success "Git configured: core.autocrlf=input, core.eol=lf, core.fileMode=false."
    }
    catch {
        Print-Error "Failed to configure git defaults: $($_.Exception.Message)"
    }
}

function Enable-LongPaths {
    <#
    .SYNOPSIS
        Enables long path support in Windows by setting the LongPathsEnabled flag.
    #>
    Print-Header "Enabling Long Path Support..."
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Control\FileSystem"
    $valueName = "LongPathsEnabled"

    $current = Get-ItemProperty -Path $regPath -Name $valueName -ErrorAction SilentlyContinue
    if ($current -and $current.$valueName -eq 1) {
        Print-Success "Long Path support is already enabled."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set $regPath\$valueName = 1 (enables Long Paths)."
        return
    }

    try {
        if (-not (Test-Path $regPath)) {
            New-Item -Path $regPath -Force -ErrorAction Stop | Out-Null
        }
        New-ItemProperty -Path $regPath -Name $valueName -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
        Print-Success "Long Path support enabled."
    }
    catch {
        Print-Error "Failed to enable Long Path support: $($_.Exception.Message)"
    }
}

# --- Fonts ---
function Install-Fonts {
    <#
    .SYNOPSIS
        Installs all fonts from .config\fonts and applies the SF Pro Display registry tweak.
    #>
    Print-Header "Installing fonts..."

    $fontsDir = Join-Path $ScriptDir ".config\fonts"
    if (-not (Test-Path $fontsDir)) {
        Print-Warning "Fonts directory not found: $fontsDir. Skipping."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would install fonts from $fontsDir"
        Print-Warning "`[DRY RUN`] Would apply font registry tweaks."
        return
    }

    try {
        $fontFiles = Get-ChildItem -Path $fontsDir -Include *.ttf,*.otf -Recurse -File
        $systemFontsDir = [Environment]::GetFolderPath('Fonts')
        $regKey = "HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
        $installed = 0

        foreach ($font in $fontFiles) {
            $destPath = Join-Path $systemFontsDir $font.Name
            if (-not (Test-Path -LiteralPath $destPath)) {
                Copy-Item -LiteralPath $font.FullName -Destination $destPath -Force
                $fontName = $font.BaseName
                if ($font.Extension -match '\.ttf') { $fontName += " (TrueType)" }
                elseif ($font.Extension -match '\.otf') { $fontName += " (OpenType)" }
                New-ItemProperty -Path $regKey -Name $fontName -Value $font.Name -PropertyType String -Force -ErrorAction SilentlyContinue | Out-Null
                $installed++
            }
        }
        
        if ($installed -gt 0) {
            Print-Success "Installed $installed new font(s)."
        } else {
            Print-Success "All fonts already installed."
        }

        # Apply the registry file
        $regFile = Join-Path $fontsDir "SF Pro Display.reg"
        if (Test-Path $regFile) {
            & reg import $regFile *> $null
            if ($LASTEXITCODE -eq 0) {
                Print-Success "Applied font registry tweaks ($($regFile | Split-Path -Leaf))."
            } else {
                Print-Error "Failed to apply font registry tweaks (exit $LASTEXITCODE)."
            }
        }
    }
    catch {
        Print-Error "Failed to install fonts: $($_.Exception.Message)"
    }
}

# --- Windows Theme ---
function Apply-WindowsTheme {
    <#
    .SYNOPSIS
        Applies the gruvbox .deskthemepack and sets the desktop wallpaper.

    .DESCRIPTION
        `.deskthemepack` is a self-extracting theme bundle. Launching it with
        the default handler opens Settings and applies the theme silently on
        modern Windows. The wallpaper is also set explicitly via the Win32
        SystemParametersInfo SPI, so the desired background is used even if
        the theme doesn't bundle it.
    #>
    Print-Header "Applying Windows theme..."
    $themeFile = Join-Path $ScriptDir ".win-themes\gruvbox-win-theme.deskthemepack"
    $wallpaperFile = Join-Path $ScriptDir ".wallpapers\BFD78173-A38C-4F68-BA51-06ED0CFD1B24_1_105_c.jpeg"

    # 1. Apply the .deskthemepack
    if (Test-Path $themeFile) {
        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would apply theme: $themeFile"
        }
        else {
            try {
                Start-Process -FilePath $themeFile -ErrorAction Stop
                Print-Success "Theme applied: $themeFile"
                # Theme application is async via Settings; give it a beat so
                # our SystemParametersInfo call below isn't overwritten.
                Start-Sleep -Seconds 3
            }
            catch {
                Print-Error "Failed to apply theme: $($_.Exception.Message)"
            }
        }
    }
    else {
        Print-Warning "Theme file not found: $themeFile. Skipping theme."
    }

    # 2. Set the wallpaper directly via Win32 SPI_SETDESKWALLPAPER (20).
    #    SPIF_UPDATEINIFILE (0x01) | SPIF_SENDCHANGE (0x02) = 3.
    if (Test-Path $wallpaperFile) {
        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would set wallpaper: $wallpaperFile"
        }
        else {
            try {
                if (-not ([System.Management.Automation.PSTypeName]'_DotfilesWallpaper').Type) {
                    Add-Type -TypeDefinition @"
using System.Runtime.InteropServices;
public class _DotfilesWallpaper {
    [DllImport("user32.dll", CharSet=CharSet.Auto)]
    public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
}
"@
                }
                [_DotfilesWallpaper]::SystemParametersInfo(20, 0, $wallpaperFile, 3) | Out-Null
                Print-Success "Wallpaper set: $wallpaperFile"
            }
            catch {
                Print-Error "Failed to set wallpaper: $($_.Exception.Message)"
            }
        }
    }
    else {
        Print-Warning "Wallpaper not found: $wallpaperFile. Skipping wallpaper."
    }
}

# --- Windows Personalization (Registry) ---
# Registry subtrees captured for modern (Win10/11) Personalization state.
# `.deskthemepack` handles classic theme bits (wallpaper, named colors,
# cursors, sounds) but NOT accent/DWM colorization, light/dark mode,
# transparency, taskbar alignment, etc. Those live in HKCU and round-trip
# cleanly through reg export/import.
$PersonalizationKeys = @(
    "HKCU\Control Panel\Colors",
    "HKCU\Control Panel\Cursors",
    "HKCU\Control Panel\Desktop\WindowMetrics",
    "HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Themes\Personalize",
    "HKCU\SOFTWARE\Microsoft\Windows\DWM",
    "HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Accent",
    "HKCU\SOFTWARE\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
)

# Registry subtrees that define per-user sign-in programs. Mirrors what Task
# Manager's Startup tab reads:
#   - Run: the entries themselves (command lines Windows launches at sign-in).
#   - StartupApproved\Run: enabled/disabled flag for each Run entry.
#   - StartupApproved\StartupFolder: enabled/disabled flag for shortcuts in
#     the Startup folder, which are mirrored separately to $StartupFolderDir.
$StartupKeys = @(
    "HKCU\Software\Microsoft\Windows\CurrentVersion\Run",
    "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\Run",
    "HKCU\Software\Microsoft\Windows\CurrentVersion\Explorer\StartupApproved\StartupFolder"
)

function Set-ExplorerDefaultFolder {
    <#
    .SYNOPSIS
        Configures File Explorer to open to the current user's profile folder
        (e.g. C:\Users\<username>) instead of Quick Access / Home.

    .DESCRIPTION
        Overrides the "open new window" shell command for the Explorer CLSID
        {52205fd8-5dfb-447d-801a-d0b52f2e83e1} so that clicking the taskbar
        icon or pressing Win+E opens the user's home folder. Uses the
        shell:profile moniker which resolves generically to %USERPROFILE%
        regardless of the actual username.
    #>
    Print-Header "Setting File Explorer default folder to user profile..."

    $clsidKey = "HKCU:\Software\Classes\CLSID\{52205fd8-5dfb-447d-801a-d0b52f2e83e1}\shell\opennewwindow\command"

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set Explorer default folder to shell:profile via $clsidKey"
        return
    }

    try {
        if (-not (Test-Path $clsidKey)) {
            New-Item -Path $clsidKey -Force -ErrorAction Stop | Out-Null
        }
        Set-ItemProperty -Path $clsidKey -Name "(Default)" -Value "explorer.exe shell:profile" -Force -ErrorAction Stop
        Set-ItemProperty -Path $clsidKey -Name "DelegateExecute" -Value "" -Force -ErrorAction Stop
        Print-Success "File Explorer will now open to the user profile folder."
    }
    catch {
        Print-Error "Failed to set Explorer default folder: $($_.Exception.Message)"
    }
}

function Configure-Desktop {
    <#
    .SYNOPSIS
        Configures desktop settings (hides icons and auto-hides taskbar).
    #>
    Print-Header "Configuring Windows desktop..."

    $needsExplorerRestart = $false

    # 1. Hide All Desktop Icons
    $advancedKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced"
    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set HideIcons = 1 in $advancedKey"
    } else {
        try {
            if (-not (Test-Path $advancedKey)) {
                New-Item -Path $advancedKey -Force -ErrorAction Stop | Out-Null
            }
            $currentHideIcons = Get-ItemProperty -Path $advancedKey -Name "HideIcons" -ErrorAction SilentlyContinue
            if (-not $currentHideIcons -or $currentHideIcons.HideIcons -ne 1) {
                New-ItemProperty -Path $advancedKey -Name "HideIcons" -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
                Print-Success "Desktop icons hidden."
                $needsExplorerRestart = $true
            } else {
                Print-Success "Desktop icons already hidden."
            }
        } catch {
            Print-Error "Failed to hide desktop icons: $($_.Exception.Message)"
        }
    }

    # 1b. Hide Recycle Bin specifically (NewStartPanel & ClassicStartMenu)
    $hideDesktopIconsKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\NewStartPanel"
    $hideDesktopIconsKeyClassic = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\HideDesktopIcons\ClassicStartMenu"
    $recycleBinGuid = "{645FF040-5081-101B-9F08-00AA002F954E}"
    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would hide Recycle Bin in $hideDesktopIconsKey"
    } else {
        try {
            if (-not (Test-Path $hideDesktopIconsKey)) { New-Item -Path $hideDesktopIconsKey -Force -ErrorAction Stop | Out-Null }
            if (-not (Test-Path $hideDesktopIconsKeyClassic)) { New-Item -Path $hideDesktopIconsKeyClassic -Force -ErrorAction Stop | Out-Null }
            
            $currentRb = Get-ItemProperty -Path $hideDesktopIconsKey -Name $recycleBinGuid -ErrorAction SilentlyContinue
            $currentRbClassic = Get-ItemProperty -Path $hideDesktopIconsKeyClassic -Name $recycleBinGuid -ErrorAction SilentlyContinue
            
            if (-not $currentRb -or $currentRb.$recycleBinGuid -ne 1 -or -not $currentRbClassic -or $currentRbClassic.$recycleBinGuid -ne 1) {
                New-ItemProperty -Path $hideDesktopIconsKey -Name $recycleBinGuid -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
                New-ItemProperty -Path $hideDesktopIconsKeyClassic -Name $recycleBinGuid -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
                Print-Success "Recycle Bin icon hidden."
                $needsExplorerRestart = $true
            } else {
                Print-Success "Recycle Bin icon already hidden."
            }
        } catch {
            Print-Error "Failed to hide Recycle Bin: $($_.Exception.Message)"
        }
    }

    # 2. Auto-hide Taskbar
    $stuckRectsKey = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3"
    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set taskbar to auto-hide in $stuckRectsKey"
    } else {
        try {
            if (Test-Path $stuckRectsKey) {
                $settings = (Get-ItemProperty -Path $stuckRectsKey -Name "Settings" -ErrorAction Stop).Settings
                if ($settings.Length -ge 9 -and $settings[8] -ne 3) {
                    $settings[8] = 3
                    Set-ItemProperty -Path $stuckRectsKey -Name "Settings" -Value ([byte[]]$settings) -Force -ErrorAction Stop
                    Print-Success "Taskbar auto-hide enabled."
                    $needsExplorerRestart = $true
                } elseif ($settings.Length -ge 9 -and $settings[8] -eq 3) {
                    Print-Success "Taskbar auto-hide already enabled."
                } else {
                    Print-Warning "Taskbar settings data is invalid or missing."
                }
            } else {
                Print-Warning "Taskbar settings key not found: $stuckRectsKey"
            }
        } catch {
            Print-Error "Failed to enable taskbar auto-hide: $($_.Exception.Message)"
        }
    }

    # 3. Restart Explorer to apply changes (prevents Explorer from overwriting them on exit)
    if ($needsExplorerRestart -and -not $DryRun) {
        Print-Header "Restarting Windows Explorer to apply desktop/taskbar changes..."
        try {
            Stop-Process -Name explorer -Force -ErrorAction Stop
            Print-Success "Explorer restarted."
        } catch {
            Print-Warning "Failed to restart Explorer. Changes may require a manual sign out/in."
        }
    }
}

function Backup-WindowsPersonalization {
    <#
    .SYNOPSIS
        Exports HKCU subtrees that hold modern Personalization state (accent
        color, light/dark mode, transparency, cursors, classic colors,
        window metrics, Explorer UI tweaks) into a single .reg file.

    .DESCRIPTION
        `reg export` emits UTF-16 LE with a
        "Windows Registry Editor Version 5.00" header per file. We export
        each key to a temp file, then concatenate by keeping the header
        from the first file and stripping it from the rest so the combined
        file is still a valid single .reg document for `reg import`.
    #>
    Print-Header "Backing up Windows personalization (registry)..."

    if ($DryRun) {
        foreach ($k in $PersonalizationKeys) {
            Print-Warning "`[DRY RUN`] Would export: $k"
        }
        Print-Warning "`[DRY RUN`] Would write combined file: $PersonalizationRegFile"
        return
    }

    $tmpFiles = @()
    try {
        foreach ($k in $PersonalizationKeys) {
            $tmp = [System.IO.Path]::GetTempFileName()
            & reg export $k $tmp /y *> $null
            if ($LASTEXITCODE -eq 0 -and (Test-Path $tmp) -and (Get-Item $tmp).Length -gt 0) {
                $tmpFiles += $tmp
            }
            else {
                Print-Warning "Could not export (may not exist on this machine): $k"
                if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
            }
        }

        if ($tmpFiles.Count -eq 0) {
            Print-Warning "No registry subtrees exported. Skipping."
            return
        }

        # Keep the first file's header; drop the duplicate header from the rest.
        $combined = Get-Content -Path $tmpFiles[0] -Raw -Encoding Unicode
        for ($i = 1; $i -lt $tmpFiles.Count; $i++) {
            $body = Get-Content -Path $tmpFiles[$i] -Raw -Encoding Unicode
            $body = $body -replace '^Windows Registry Editor Version 5\.00\r?\n\r?\n', ''
            $combined += $body
        }

        $parent = Split-Path -Parent $PersonalizationRegFile
        if (-not (Test-Path $parent)) {
            New-Item -ItemType Directory -Path $parent -Force | Out-Null
        }
        # Unicode encoding = UTF-16 LE with BOM, which is what `reg import` expects.
        Set-Content -Path $PersonalizationRegFile -Value $combined -Encoding Unicode -NoNewline
        Print-Success "Personalization registry backed up to $PersonalizationRegFile."
    }
    finally {
        foreach ($tmp in $tmpFiles) {
            if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
        }
    }
}

function Restore-WindowsPersonalization {
    <#
    .SYNOPSIS
        Imports the personalization .reg file so accent color, light/dark
        mode, transparency, cursors, and other modern Personalization
        settings match the backed-up state.

    .NOTES
        DWM accent and Explorer UI pick up some keys live; others (title
        bar tint, Start/taskbar accent) take effect on next sign-in.
    #>
    Print-Header "Restoring Windows personalization (registry)..."

    if (-not (Test-Path $PersonalizationRegFile)) {
        Print-Warning "$PersonalizationRegFile not found. Skipping."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would run: reg import $PersonalizationRegFile"
        return
    }

    & reg import $PersonalizationRegFile *> $null
    if ($LASTEXITCODE -eq 0) {
        Print-Success "Personalization registry imported."
        Print-Warning "Some settings (accent color, title bar tint) may need a sign-out to fully apply."
    }
    else {
        Print-Error "reg import exited with code $LASTEXITCODE."
    }
}

function Backup-WindowsLockScreen {
    <#
    .SYNOPSIS
        Copies the currently configured lock screen image into
        .wallpapers\lockscreen.<ext> so `restore` can pin the same image
        via PersonalizationCSP policy on another machine.

    .DESCRIPTION
        Source precedence:
          1. HKLM PersonalizationCSP\LockScreenImagePath (set by a prior
             `restore` or group policy).
          2. Newest image under the user's Microsoft.LockApp LocalState.
        If neither resolves, leaves the wallpapers dir alone and warns.
    #>
    Print-Header "Backing up lock screen image..."

    if (-not (Test-Path $WallpapersDir)) {
        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would create $WallpapersDir"
        }
        else {
            New-Item -ItemType Directory -Path $WallpapersDir -Force | Out-Null
        }
    }

    $source = $null

    # 1. PersonalizationCSP (policy-managed)
    $cspKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP"
    try {
        $cspPath = (Get-ItemProperty -Path $cspKey -Name "LockScreenImagePath" -ErrorAction Stop).LockScreenImagePath
        if ($cspPath -and (Test-Path $cspPath)) {
            $source = $cspPath
        }
    } catch { }

    # 2. Fallback: newest image in LockApp LocalState
    if (-not $source) {
        $lockAppDir = Join-Path $env:LOCALAPPDATA "Packages\Microsoft.LockApp_cw5n1h2txyewy\LocalState"
        if (Test-Path $lockAppDir) {
            $candidate = Get-ChildItem -Path $lockAppDir -Recurse -Include *.jpg, *.jpeg, *.png -ErrorAction SilentlyContinue |
                Sort-Object LastWriteTime -Descending | Select-Object -First 1
            if ($candidate) { $source = $candidate.FullName }
        }
    }

    if (-not $source) {
        Print-Warning "Could not detect a lock screen image. Drop one at .wallpapers\lockscreen.<ext> to set it on restore."
        return
    }

    $ext = [System.IO.Path]::GetExtension($source).ToLowerInvariant()
    if (-not $ext) { $ext = ".jpg" }
    $dest = Join-Path $WallpapersDir ("lockscreen" + $ext)

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would copy $source -> $dest"
        return
    }

    # Remove any stale lockscreen.* (different extension) before writing.
    Get-ChildItem -Path $WallpapersDir -Filter "lockscreen.*" -ErrorAction SilentlyContinue |
        Where-Object { $_.FullName -ne $dest } |
        Remove-Item -Force -ErrorAction SilentlyContinue

    if ($source -ne $dest) {
        Copy-Item -Path $source -Destination $dest -Force
        Print-Success "Lock screen image backed up to $dest."
    } else {
        Print-Success "Lock screen image already backed up."
    }
}

function Apply-WindowsLockScreen {
    <#
    .SYNOPSIS
        Sets the machine-wide lock screen image via PersonalizationCSP
        policy, pointing at .wallpapers\lockscreen.<ext> from this repo.
        Falls back to the desktop wallpaper when no dedicated lock-screen
        asset exists.

    .NOTES
        PersonalizationCSP requires admin (guaranteed by the admin gate at
        the top of this script). Setting these keys makes the Settings
        lock-screen picker read-only; that's the intended behavior for a
        repo-managed configuration.
    #>
    Print-Header "Applying lock screen image..."

    $lockImage = $null
    if (Test-Path $WallpapersDir) {
        $lockImage = Get-ChildItem -Path $WallpapersDir -Filter "lockscreen.*" -ErrorAction SilentlyContinue |
            Select-Object -First 1
    }

    if ($lockImage) {
        $imagePath = $lockImage.FullName
    }
    else {
        $fallback = Join-Path $WallpapersDir "BFD78173-A38C-4F68-BA51-06ED0CFD1B24_1_105_c.jpeg"
        if (Test-Path $fallback) {
            $imagePath = $fallback
            Print-Warning "No .wallpapers\lockscreen.* found; using desktop wallpaper as fallback."
        }
        else {
            Print-Warning "No lock screen or fallback wallpaper found. Skipping."
            return
        }
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set PersonalizationCSP\LockScreenImagePath = $imagePath"
        return
    }

    $cspKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\PersonalizationCSP"
    try {
        if (-not (Test-Path $cspKey)) {
            New-Item -Path $cspKey -Force -ErrorAction Stop | Out-Null
        }
        New-ItemProperty -Path $cspKey -Name "LockScreenImagePath"   -PropertyType String -Value $imagePath -Force -ErrorAction Stop | Out-Null
        New-ItemProperty -Path $cspKey -Name "LockScreenImageUrl"    -PropertyType String -Value $imagePath -Force -ErrorAction Stop | Out-Null
        New-ItemProperty -Path $cspKey -Name "LockScreenImageStatus" -PropertyType DWord  -Value 1          -Force -ErrorAction Stop | Out-Null
        Print-Success "Lock screen image set: $imagePath"
    }
    catch {
        Print-Error "Failed to set lock screen image: $($_.Exception.Message)"
    }
}

# --- Startup Applications ---
function Backup-WindowsStartup {
    <#
    .SYNOPSIS
        Exports HKCU Run keys and mirrors the user's Startup folder so
        sign-in-time programs are part of the dotfiles.

    .DESCRIPTION
        Two sources define what Windows runs at sign-in on a per-user basis:
          1. Registry Run entries (where modern apps register themselves).
          2. `.lnk` shortcuts under %APPDATA%\...\Startup (legacy, manual).
        StartupApproved subkeys ride along so restored entries keep their
        enabled/disabled state in Task Manager's Startup tab.

        The repo's Startup folder mirror is rebuilt from scratch on every
        backup so upstream deletions propagate.
    #>
    Print-Header "Backing up Windows startup applications..."

    # Part 1: registry. Same "export each key, stitch into one .reg" pattern
    # as Backup-WindowsPersonalization -- see its header for the rationale.
    if ($DryRun) {
        foreach ($k in $StartupKeys) {
            Print-Warning "`[DRY RUN`] Would export: $k"
        }
        Print-Warning "`[DRY RUN`] Would write combined file: $StartupRegFile"
    }
    else {
        $tmpFiles = @()
        try {
            foreach ($k in $StartupKeys) {
                $tmp = [System.IO.Path]::GetTempFileName()
                & reg export $k $tmp /y *> $null
                if ($LASTEXITCODE -eq 0 -and (Test-Path $tmp) -and (Get-Item $tmp).Length -gt 0) {
                    $tmpFiles += $tmp
                }
                else {
                    Print-Warning "Could not export (may not exist on this machine): $k"
                    if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
                }
            }

            if ($tmpFiles.Count -gt 0) {
                $combined = Get-Content -Path $tmpFiles[0] -Raw -Encoding Unicode
                for ($i = 1; $i -lt $tmpFiles.Count; $i++) {
                    $body = Get-Content -Path $tmpFiles[$i] -Raw -Encoding Unicode
                    $body = $body -replace '^Windows Registry Editor Version 5\.00\r?\n\r?\n', ''
                    $combined += $body
                }

                $parent = Split-Path -Parent $StartupRegFile
                if (-not (Test-Path $parent)) {
                    New-Item -ItemType Directory -Path $parent -Force | Out-Null
                }
                Set-Content -Path $StartupRegFile -Value $combined -Encoding Unicode -NoNewline
                Print-Success "Startup registry backed up to $StartupRegFile."
            }
            else {
                Print-Warning "No startup registry subtrees exported."
            }
        }
        finally {
            foreach ($tmp in $tmpFiles) {
                if (Test-Path $tmp) { Remove-Item $tmp -Force -ErrorAction SilentlyContinue }
            }
        }
    }

    # Part 2: Startup folder shortcuts.
    $startupFolder = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Startup"
    if (-not (Test-Path $startupFolder)) {
        Print-Warning "User Startup folder not found: $startupFolder."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would mirror $startupFolder -> $StartupFolderDir"
        return
    }

    if (-not (Test-Path $StartupFolderDir)) {
        New-Item -ItemType Directory -Path $StartupFolderDir -Force | Out-Null
    }

    # Rebuild the mirror so upstream deletions show up in git diff as removals.
    Get-ChildItem -Path $StartupFolderDir -Force -ErrorAction SilentlyContinue |
        Remove-Item -Recurse -Force -ErrorAction SilentlyContinue

    $items = Get-ChildItem -Path $startupFolder -Force -ErrorAction SilentlyContinue
    if ($items) {
        foreach ($item in $items) {
            if ($item.Name -eq "KeyboardLayout.lnk" -or $item.Name -eq "desktop.ini") { continue }
            Copy-Item -LiteralPath $item.FullName -Destination $StartupFolderDir -Force
        }
        Print-Success "Copied startup folder item(s) to $StartupFolderDir."
    }
    else {
        Print-Success "Startup folder is empty."
    }
}

function Restore-WindowsStartup {
    <#
    .SYNOPSIS
        Imports HKCU Run keys and copies saved Startup folder shortcuts back
        into the user's Startup folder so sign-in programs match backup.

    .NOTES
        New Run entries apply on the next sign-in. `.lnk` files are copied
        additively -- we don't clear the Startup folder, since Windows and
        some apps drop system items there that aren't ours to manage.
    #>
    Print-Header "Restoring Windows startup applications..."

    # Part 1: registry.
    if (-not (Test-Path $StartupRegFile)) {
        Print-Warning "$StartupRegFile not found. Skipping registry restore."
    }
    elseif ($DryRun) {
        Print-Warning "`[DRY RUN`] Would run: reg import $StartupRegFile"
    }
    else {
        & reg import $StartupRegFile *> $null
        if ($LASTEXITCODE -eq 0) {
            Print-Success "Startup registry imported."
        }
        else {
            Print-Error "reg import exited with code $LASTEXITCODE."
        }
    }

    # Part 2: Startup folder shortcuts.
    if (-not (Test-Path $StartupFolderDir)) {
        Print-Warning "$StartupFolderDir not found. Skipping startup folder restore."
        return
    }

    $startupFolder = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Startup"

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would copy shortcuts from $StartupFolderDir -> $startupFolder"
        return
    }

    if (-not (Test-Path $startupFolder)) {
        New-Item -ItemType Directory -Path $startupFolder -Force | Out-Null
    }

    $items = Get-ChildItem -Path $StartupFolderDir -Force -ErrorAction SilentlyContinue
    $count = 0
    foreach ($item in $items) {
        if ($item.Name -eq "desktop.ini") { continue }
        $dest = Join-Path $startupFolder $item.Name
        Copy-Item -LiteralPath $item.FullName -Destination $dest -Force
        $count++
    }
    if ($count -gt 0) {
        Print-Success "Copied $count startup folder item(s) to $startupFolder."
    }
    else {
        Print-Warning "No startup folder items to restore."
    }
}

# --- PowerShell Profile ---
function Link-PowerShellProfile {
    <#
    .SYNOPSIS
        Dot-sources the repo's profile.ps1 in the user's PowerShell profiles.
    #>
    Print-Header "Linking PowerShell profile..."

    $repoProfile = Join-Path $ScriptDir "profile.ps1"
    if (-not (Test-Path $repoProfile)) {
        Print-Warning "profile.ps1 not found at $repoProfile. Skipping profile link."
        return
    }

    # Support both Windows PowerShell 5.1 and PowerShell Core 7+
    $docsPath = [Environment]::GetFolderPath('MyDocuments')
    $profilePaths = @(
        (Join-Path $docsPath "WindowsPowerShell\Microsoft.PowerShell_profile.ps1"),
        (Join-Path $docsPath "PowerShell\Microsoft.PowerShell_profile.ps1")
    )

    foreach ($dest in $profilePaths) {
        $destDir = Split-Path -Parent $dest
        if (-not (Test-Path $destDir)) {
            if ($DryRun) {
                Print-Warning "`[DRY RUN`] Would create directory: $destDir"
            } else {
                New-Item -ItemType Directory -Path $destDir -Force | Out-Null
            }
        }

        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would dot-source $repoProfile in $dest"
            continue
        }

        try {
            $sourceLine = ". `"$repoProfile`""
            if (Test-Path $dest) {
                $content = Get-Content $dest -Raw
                if ($content -notmatch [regex]::Escape($sourceLine)) {
                    Add-Content -Path $dest -Value "`n$sourceLine"
                    Print-Success "Added dot-source to existing profile: $dest"
                } else {
                    Print-Success "Profile already dot-sources repo profile: $dest"
                }
            } else {
                Set-Content -Path $dest -Value $sourceLine
                Print-Success "Created new profile dot-sourcing repo profile: $dest"
            }
        }
        catch {
            Print-Error "Failed to set up profile at ${dest}: $($_.Exception.Message)"
        }
    }
}

# --- Windows Terminal ---
function Link-WindowsTerminalSettings {
    <#
    .SYNOPSIS
        Hardlinks each file in .config/windows-terminal/ into the Windows
        Terminal LocalState folder so edits to settings.json flow back to
        the repo automatically.

    .NOTES
        Same privilege strategy as Create-Symlinks for files: HardLink,
        which works on NTFS without admin or Developer Mode. Windows
        Terminal edits settings.json in place, so the two paths continue
        to share an inode across saves.

        If a file already exists at the target:
          - Identical content -> delete + relink (guarantees hardlink sharing).
          - Different content -> move aside as .bak, then link.
    #>
    Print-Header "Linking Windows Terminal settings..."

    if (-not (Test-Path $WindowsTerminalConfigDir)) {
        Print-Warning "$WindowsTerminalConfigDir not found. Skipping terminal settings link."
        return
    }

    $sources = Get-ChildItem -Path $WindowsTerminalConfigDir -File -Force -ErrorAction SilentlyContinue
    if (-not $sources) {
        Print-Warning "$WindowsTerminalConfigDir is empty. Skipping."
        return
    }

    if ($DryRun) {
        foreach ($src in $sources) {
            Print-Warning "`[DRY RUN`] Would hardlink $($src.FullName) -> $WindowsTerminalLocalState\$($src.Name)"
        }
        return
    }

    if (-not (Test-Path $WindowsTerminalLocalState)) {
        New-Item -ItemType Directory -Path $WindowsTerminalLocalState -Force | Out-Null
    }

    foreach ($src in $sources) {
        $dest = Join-Path $WindowsTerminalLocalState $src.Name
        try {
            if (Test-Path -LiteralPath $dest) {
                $srcHash = (Get-FileHash -LiteralPath $src.FullName).Hash
                $dstHash = (Get-FileHash -LiteralPath $dest).Hash
                if ($srcHash -eq $dstHash) {
                    Remove-Item -LiteralPath $dest -Force
                }
                else {
                    $bak = "$dest.bak"
                    Move-Item -LiteralPath $dest -Destination $bak -Force
                    Print-Warning "Existing $dest backed up to $bak."
                }
            }
            $escDest = [Management.Automation.WildcardPattern]::Escape($dest)
            $escSrc = [Management.Automation.WildcardPattern]::Escape($src.FullName)
            New-Item -ItemType HardLink -Path $escDest -Target $escSrc -ErrorAction Stop | Out-Null
            Print-Success "Linked: $dest -> $($src.FullName)"
        }
        catch {
            Print-Error "Failed to link $($src.Name): $($_.Exception.Message)"
        }
    }
}

function Link-RexConfig {
    <#
    .SYNOPSIS
        Junctions %AppData%\rex, where Rex looks for init.lua on Windows, to
        .config/rex, so macOS and Windows share one Rex configuration.

    .NOTES
        An existing folder is moved aside as rex.bak, unless it already is a link.
    #>
    Print-Header "Linking Rex config..."

    $src = Join-Path $ScriptDir ".config\rex"
    $dest = Join-Path $env:APPDATA "rex"
    $existing = Get-Item -LiteralPath $dest -Force -ErrorAction SilentlyContinue
    if ($existing.LinkType) {
        Print-Warning "Already exists, skipping: $dest"
        return
    }
    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would junction $src -> $dest"
        return
    }

    try {
        if ($existing) {
            Move-Item -LiteralPath $dest -Destination "$dest.bak" -ErrorAction Stop
            Print-Warning "Existing $dest backed up to $dest.bak."
        }
        New-Item -ItemType Junction -Path $dest -Target $src -ErrorAction Stop | Out-Null
        Print-Success "Linked: $dest -> $src"
    }
    catch {
        Print-Error "Failed to link ${dest}: $($_.Exception.Message)"
    }
}

function Backup-WindowsTerminalSettings {
    <#
    .SYNOPSIS
        Copies Windows Terminal settings.json from LocalState into
        .config/windows-terminal/ so the repo owns the source of truth.

    .DESCRIPTION
        After a restore, settings.json in LocalState is hardlinked to the
        repo copy -- edits propagate automatically and this is a no-op.
        Before the first restore (or if the link was ever broken by an
        atomic rename), the two files diverge; we copy LocalState -> repo
        only when hashes differ, which preserves the hardlink when intact.
    #>
    Print-Header "Backing up Windows Terminal settings..."

    $liveSettings = Join-Path $WindowsTerminalLocalState "settings.json"
    if (-not (Test-Path $liveSettings)) {
        Print-Warning "Windows Terminal settings.json not found at $liveSettings. Skipping."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would sync $liveSettings -> $WindowsTerminalConfigDir\settings.json (if changed)."
        return
    }

    if (-not (Test-Path $WindowsTerminalConfigDir)) {
        New-Item -ItemType Directory -Path $WindowsTerminalConfigDir -Force | Out-Null
    }

    $repoSettings = Join-Path $WindowsTerminalConfigDir "settings.json"
    $needCopy = $true
    if (Test-Path $repoSettings) {
        $liveHash = (Get-FileHash -LiteralPath $liveSettings).Hash
        $repoHash = (Get-FileHash -LiteralPath $repoSettings).Hash
        if ($liveHash -eq $repoHash) { $needCopy = $false }
    }

    if ($needCopy) {
        Copy-Item -LiteralPath $liveSettings -Destination $repoSettings -Force
        Print-Success "Windows Terminal settings.json synced to $repoSettings."
    }
    else {
        Print-Success "Windows Terminal settings.json already in sync."
    }
}

function Link-WarpSettings {
    <#
    .SYNOPSIS
        Hardlinks files and junctions directories from .warp/ into the Warp
        config folder so edits flow back to the repo automatically.
    #>
    Print-Header "Linking Warp settings..."

    if (-not (Test-Path $WarpConfigDir)) {
        Print-Warning "$WarpConfigDir not found. Skipping Warp settings link."
        return
    }

    $sources = Get-ChildItem -Path $WarpConfigDir -Force -ErrorAction SilentlyContinue
    if (-not $sources) {
        Print-Warning "$WarpConfigDir is empty. Skipping."
        return
    }

    if ($DryRun) {
        foreach ($src in $sources) {
            if ($src.PSIsContainer) {
                Print-Warning "`[DRY RUN`] Would junction $($src.FullName) -> $WarpLocalState\$($src.Name)"
            } else {
                Print-Warning "`[DRY RUN`] Would hardlink $($src.FullName) -> $WarpLocalState\$($src.Name)"
            }
        }
        return
    }

    if (-not (Test-Path $WarpLocalState)) {
        New-Item -ItemType Directory -Path $WarpLocalState -Force | Out-Null
    }

    foreach ($src in $sources) {
        $dest = Join-Path $WarpLocalState $src.Name
        if ($src.PSIsContainer) {
            if (Test-Path -LiteralPath $dest) {
                Print-Warning "Already exists, skipping: $dest"
                continue
            }
            try {
                $escDest = [Management.Automation.WildcardPattern]::Escape($dest)
                $escSrc = [Management.Automation.WildcardPattern]::Escape($src.FullName)
                New-Item -ItemType Junction -Path $escDest -Target $escSrc -ErrorAction Stop | Out-Null
                Print-Success "Linked: $dest -> $($src.FullName)"
            }
            catch {
                Print-Error "Failed to link $($src.Name): $($_.Exception.Message)"
            }
        }
        else {
            try {
                if (Test-Path -LiteralPath $dest) {
                    $srcHash = (Get-FileHash -LiteralPath $src.FullName).Hash
                    $dstHash = (Get-FileHash -LiteralPath $dest).Hash
                    if ($srcHash -eq $dstHash) {
                        Remove-Item -LiteralPath $dest -Force
                    }
                    else {
                        $bak = "$dest.bak"
                        Move-Item -LiteralPath $dest -Destination $bak -Force
                        Print-Warning "Existing $dest backed up to $bak."
                    }
                }
                $escDest = [Management.Automation.WildcardPattern]::Escape($dest)
                $escSrc = [Management.Automation.WildcardPattern]::Escape($src.FullName)
                New-Item -ItemType HardLink -Path $escDest -Target $escSrc -ErrorAction Stop | Out-Null
                Print-Success "Linked: $dest -> $($src.FullName)"
            }
            catch {
                Print-Error "Failed to link $($src.Name): $($_.Exception.Message)"
            }
        }
    }
}

function Backup-WarpSettings {
    <#
    .SYNOPSIS
        Copies Warp settings.toml from LocalAppData into
        .warp/ so the repo owns the source of truth.
    #>
    Print-Header "Backing up Warp settings..."

    $liveSettings = Join-Path $WarpLocalState "settings.toml"
    if (-not (Test-Path $liveSettings)) {
        Print-Warning "Warp settings.toml not found at $liveSettings. Skipping."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would sync $liveSettings -> $WarpConfigDir\settings.toml (if changed)."
        return
    }

    if (-not (Test-Path $WarpConfigDir)) {
        New-Item -ItemType Directory -Path $WarpConfigDir -Force | Out-Null
    }

    $repoSettings = Join-Path $WarpConfigDir "settings.toml"
    $needCopy = $true
    if (Test-Path $repoSettings) {
        $liveHash = (Get-FileHash -LiteralPath $liveSettings).Hash
        $repoHash = (Get-FileHash -LiteralPath $repoSettings).Hash
        if ($liveHash -eq $repoHash) { $needCopy = $false }
    }

    if ($needCopy) {
        Copy-Item -LiteralPath $liveSettings -Destination $repoSettings -Force
        Print-Success "Warp settings.toml synced to $repoSettings."
    }
    else {
        Print-Success "Warp settings.toml already in sync."
    }
}

function Set-XdgConfigHome {
    <#
    .SYNOPSIS
        Persists user-scope environment variables (XDG_CONFIG_HOME, STARSHIP_CONFIG,
        KOMOREBI_CONFIG_HOME, Android SDK/NDK paths, and BOOST). Ensures non-zsh
        sessions (PowerShell, GUI apps, Command Prompt) resolve lookups to the
        correct locations.
    #>
    Print-Header "Setting Environment Variables..."

    $targetXdg = Join-Path $env:USERPROFILE ".config"
    $targetStarship = Join-Path $targetXdg "starship\starship.toml"
    $targetKomorebi = Join-Path $targetXdg "komorebi"
    $targetAndroidSdkRoot = Join-Path $env:LOCALAPPDATA "Android\Sdk"
    $targetAndroidNdkRoot = Join-Path $targetAndroidSdkRoot "ndk\28.2.13676358"
    $targetAndroidUserHome = Join-Path $env:USERPROFILE ".android"
    $targetBoost = Join-Path $env:USERPROFILE "development\repos\boost"

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set user env XDG_CONFIG_HOME = $targetXdg"
        Print-Warning "`[DRY RUN`] Would set user env STARSHIP_CONFIG = $targetStarship"
        Print-Warning "`[DRY RUN`] Would set user env KOMOREBI_CONFIG_HOME = $targetKomorebi"
        Print-Warning "`[DRY RUN`] Would set user env ANDROID_SDK_ROOT = $targetAndroidSdkRoot"
        Print-Warning "`[DRY RUN`] Would set user env ANDROID_NDK_ROOT = $targetAndroidNdkRoot"
        Print-Warning "`[DRY RUN`] Would set user env ANDROID_USER_HOME = $targetAndroidUserHome"
        Print-Warning "`[DRY RUN`] Would set user env BOOST = $targetBoost"
        return
    }

    try {
        [Environment]::SetEnvironmentVariable("XDG_CONFIG_HOME", $targetXdg, "User")
        $env:XDG_CONFIG_HOME = $targetXdg
        Print-Success "XDG_CONFIG_HOME set to $targetXdg (user scope)."

        [Environment]::SetEnvironmentVariable("STARSHIP_CONFIG", $targetStarship, "User")
        $env:STARSHIP_CONFIG = $targetStarship
        Print-Success "STARSHIP_CONFIG set to $targetStarship (user scope)."

        [Environment]::SetEnvironmentVariable("KOMOREBI_CONFIG_HOME", $targetKomorebi, "User")
        $env:KOMOREBI_CONFIG_HOME = $targetKomorebi
        Print-Success "KOMOREBI_CONFIG_HOME set to $targetKomorebi (user scope)."

        [Environment]::SetEnvironmentVariable("ANDROID_SDK_ROOT", $targetAndroidSdkRoot, "User")
        $env:ANDROID_SDK_ROOT = $targetAndroidSdkRoot
        Print-Success "ANDROID_SDK_ROOT set to $targetAndroidSdkRoot (user scope)."

        [Environment]::SetEnvironmentVariable("ANDROID_NDK_ROOT", $targetAndroidNdkRoot, "User")
        $env:ANDROID_NDK_ROOT = $targetAndroidNdkRoot
        Print-Success "ANDROID_NDK_ROOT set to $targetAndroidNdkRoot (user scope)."

        [Environment]::SetEnvironmentVariable("ANDROID_USER_HOME", $targetAndroidUserHome, "User")
        $env:ANDROID_USER_HOME = $targetAndroidUserHome
        Print-Success "ANDROID_USER_HOME set to $targetAndroidUserHome (user scope)."

        [Environment]::SetEnvironmentVariable("BOOST", $targetBoost, "User")
        $env:BOOST = $targetBoost
        Print-Success "BOOST set to $targetBoost (user scope)."
    }
    catch {
        Print-Error "Failed to set environment variables: $($_.Exception.Message)"
    }
}

# --- WSL Bridge ---
function Invoke-WslInstall {
    <#
    .SYNOPSIS
        Symlinks the Windows dotfiles repo into the WSL user's home directory
        and runs install.sh <subcommand> inside the Ubuntu WSL distro.

    .DESCRIPTION
        Creates a symbolic link at ~/dotfiles inside WSL pointing to the
        Windows-owned dotfiles repo (via /mnt/c/...). This means both
        Windows and WSL share the same repo -- no separate clone needed.
        After ensuring the symlink exists, runs install.sh with the given
        subcommand so Linux-side state (apt, Linuxbrew, stow, zsh) stays
        in sync.

    .PARAMETER Subcommand
        'restore' or 'backup' -- forwarded as-is to install.sh.
    #>
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet("restore", "backup")]
        [string]$Subcommand
    )

    Print-Header "Running install.sh $Subcommand inside WSL (Ubuntu)..."

    if (-not (Get-Command wsl -ErrorAction SilentlyContinue)) {
        Print-Warning "wsl command not found. Skipping WSL $Subcommand."
        return
    }

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would symlink ~/dotfiles in WSL to Windows dotfiles repo"
        Print-Warning "`[DRY RUN`] Would run inside WSL (Ubuntu): install.sh $Subcommand"
        return
    }

    # Single reliable probe: can we execute inside Ubuntu? This covers both
    # "distro not registered" and "registered but not ready after reboot"
    # in one signal, and avoids parsing `wsl --list` output (UTF-16 LE on
    # many systems even with WSL_UTF8=1).
    wsl -d Ubuntu -- bash -c ":" 2>$null
    if ($LASTEXITCODE -ne 0) {
        Print-Warning "Ubuntu is not reachable (not installed, or reboot pending). Skipping WSL $Subcommand."
        return
    }

    # Resolve the Windows dotfiles path as a WSL /mnt/c/... path.
    # $DotfilesDir is e.g. C:\Users\<user>\dotfiles -> /mnt/c/Users/<user>/dotfiles
    $winPath = $DotfilesDir -replace '\\', '/'
    $driveLetter = $winPath.Substring(0, 1).ToLower()
    $rest = $winPath.Substring(2)
    $wslMntPath = "/mnt/$driveLetter$rest"

    # Create symlink ~/dotfiles -> /mnt/c/.../dotfiles inside WSL.
    # `ln -sfn` atomically replaces any existing symlink/file at the target;
    # if a real directory exists there, we remove it first.
    try {
        # Get WSL home directory
        $wslHome = (wsl -d Ubuntu -- bash -c 'echo $HOME').Trim()
        $wslLink = "$wslHome/dotfiles"

        # Check if already a correct symlink (avoid unnecessary work)
        $currentTarget = $null
        $linkInfo = wsl -d Ubuntu -- readlink $wslLink 2>$null
        if ($LASTEXITCODE -eq 0) { $currentTarget = ($linkInfo | Out-String).Trim() }

        if ($currentTarget -eq $wslMntPath) {
            Print-Success "WSL ~/dotfiles already symlinked to $wslMntPath."
        }
        else {
            # Remove existing non-symlink directory if present
            wsl -d Ubuntu -- bash -c "[ -d '$wslLink' ] && [ ! -L '$wslLink' ] && rm -rf '$wslLink'" 2>$null
            # Create (or replace) the symlink
            wsl -d Ubuntu -- ln -sfn $wslMntPath $wslLink
            if ($LASTEXITCODE -eq 0) {
                Print-Success "Created symlink: ~/dotfiles -> $wslMntPath."
            }
            else {
                Print-Error "Failed to create symlink (ln exit code $LASTEXITCODE)."
                return
            }
        }
    }
    catch {
        Print-Error "Failed to create WSL dotfiles symlink: $($_.Exception.Message)"
        return
    }

    # Run install.sh from the symlinked repo inside WSL.
    # Use `cd ~/dotfiles` so SCRIPT_DIR resolves to the WSL home path and
    # stow targets /home/<user>/ (not /mnt/c/Users/<user>/).
    try {
        $skipArg = if ($SkipManagers.Count -gt 0) { " --skip '$($SkipManagers -join ',')'" } else { "" }
        wsl -d Ubuntu -- bash -lc "cd ~/dotfiles && ./install.sh $Subcommand$skipArg"
        if ($LASTEXITCODE -eq 0) {
            Print-Success "WSL $Subcommand completed."
        }
        else {
            Print-Warning "WSL $Subcommand exited with code $LASTEXITCODE."
        }
    }
    catch {
        Print-Error "WSL $Subcommand failed: $($_.Exception.Message)"
    }
}

function Disable-SmartAppControl {
    <#
    .SYNOPSIS
        Disables Smart App Control via registry.
    #>
    Print-Header "Disabling Smart App Control..."
    
    $regPath = "HKLM:\SYSTEM\CurrentControlSet\Control\CI\Policy"
    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would set VerifiedAndReputablePolicyState to 0 in $regPath"
        return
    }

    try {
        if (-not (Test-Path $regPath)) {
            New-Item -Path $regPath -Force -ErrorAction Stop | Out-Null
        }
        New-ItemProperty -Path $regPath -Name "VerifiedAndReputablePolicyState" -PropertyType DWord -Value 0 -Force -ErrorAction Stop | Out-Null
        Print-Success "Smart App Control disabled."
    }
    catch {
        Print-Error "Failed to disable Smart App Control: $($_.Exception.Message)"
    }
}

function Install-WindowsSshServer {
    <#
    .SYNOPSIS
        Sets up ssh and mosh access to this machine, landing in pwsh.
    .DESCRIPTION
        Mirrors the macOS setup used from the Rootshell phone app: key-only
        ssh into the normal shell (pwsh + psmux here), and mosh on top of it.

        The OpenSSH server runs as the signed-in user from the "sshd (user)"
        scheduled task rather than as the SYSTEM sshd service, which is
        disabled: the service cannot create a logon token for an Entra ID
        account that authenticates with a key (LsaLogonUser fails with
        ERROR_NO_SUCH_DOMAIN). As a consequence ssh is only available while
        the user is logged on, and only as that user.

        mosh-server comes from MSYS2. Clients run `mosh-server` through pwsh,
        which resolves it to the ~\.local\bin\mosh-server.ps1 shim; see that
        script for why the real server cannot be started directly. Rootshell
        instead runs `sh -c '...exec mosh-server...'`, so ~\.local\bin also
        gets sh.ps1 (forwards to MSYS2 sh) and a POSIX mosh-server wrapper
        that hands over to the same shim.

        The DefaultShell registry values are written with reg.exe: the
        PowerShell registry provider is refused access to
        HKLM:\SOFTWARE\OpenSSH when pwsh runs from its Store package.
    #>
    Print-Header "Setting up ssh + mosh server..."

    $src = Join-Path $DotfilesDir 'scripts\windows-sshd'
    $sshdExe = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
    $pwsh = Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe'
    $taskName = 'sshd (user)'

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would install OpenSSH.Server and MSYS2 mosh, install $src\sshd_config, set pwsh as the ssh shell, replace the sshd service with the '$taskName' logon task, open UDP 60000-61000 for mosh-server and install the mosh-server shim."
        return
    }

    try {
        if (-not (Test-Path -LiteralPath $sshdExe)) {
            Add-WindowsCapability -Online -Name 'OpenSSH.Server~~~~0.0.1.0' -ErrorAction Stop | Out-Null
        }

        $pacmanExe = 'C:\msys64\usr\bin\pacman.exe'
        if (Test-Path -LiteralPath $pacmanExe) {
            & $pacmanExe -S --noconfirm --needed mosh
        }
        else {
            Print-Warning "MSYS2 pacman not found; mosh will not work until 'pacman -S mosh' is run."
        }

        $sshDir = Join-Path $env:ProgramData 'ssh'
        New-Item -ItemType Directory -Path (Join-Path $sshDir 'logs') -Force | Out-Null
        Copy-Item -LiteralPath (Join-Path $src 'sshd_config') -Destination (Join-Path $sshDir 'sshd_config') -Force

        reg.exe add 'HKLM\SOFTWARE\OpenSSH' /v DefaultShell /t REG_SZ /d $pwsh /f | Out-Null
        reg.exe add 'HKLM\SOFTWARE\OpenSSH' /v DefaultShellCommandOption /t REG_SZ /d '-c' /f | Out-Null

        if (Get-Service sshd -ErrorAction SilentlyContinue) {
            Stop-Service sshd -ErrorAction SilentlyContinue
            Set-Service sshd -StartupType Disabled
        }

        $user = "$env:USERDOMAIN\$env:USERNAME"
        $action = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\conhost.exe') `
            -Argument "--headless `"$pwsh`" -NoProfile -NonInteractive -File `"$(Join-Path $src 'sshd-run.ps1')`""
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Highest
        $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries `
            -ExecutionTimeLimit ([TimeSpan]::Zero) -StartWhenAvailable -MultipleInstances IgnoreNew
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Principal $principal `
            -Settings $settings -Force `
            -Description 'OpenSSH server running as the signed-in user. Managed by dotfiles install.ps1.' | Out-Null

        if (-not (Get-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -Name 'OpenSSH-Server-In-TCP' -DisplayName 'OpenSSH SSH Server (sshd)' `
                -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -Profile Private, Domain | Out-Null
        }
        if (-not (Get-NetFirewallRule -Name 'mosh-server-udp' -ErrorAction SilentlyContinue)) {
            New-NetFirewallRule -Name 'mosh-server-udp' -DisplayName 'mosh-server (UDP 60000-61000)' `
                -Direction Inbound -Protocol UDP -LocalPort 60000-61000 -Program 'C:\msys64\usr\bin\mosh-server.exe' `
                -Action Allow -Profile Private, Domain | Out-Null
        }

        $binDir = Join-Path $env:USERPROFILE '.local\bin'
        New-Item -ItemType Directory -Path $binDir -Force | Out-Null
        foreach ($shim in 'mosh-server.ps1', 'sh.ps1') {
            Copy-Item -LiteralPath (Join-Path $src $shim) -Destination (Join-Path $binDir $shim) -Force
        }
        [IO.File]::WriteAllText((Join-Path $binDir 'mosh-server'),
            ([IO.File]::ReadAllText((Join-Path $src 'mosh-server')) -replace "`r`n", "`n"))

        if ((Get-ScheduledTask -TaskName $taskName).State -ne 'Running') {
            Start-ScheduledTask -TaskName $taskName
        }
        Print-Success "ssh + mosh server ready. Add client public keys to $env:USERPROFILE\.ssh\authorized_keys."
    }
    catch {
        Print-Error "Failed to set up ssh + mosh server: $($_.Exception.Message)"
    }
}

# --- Package managers (restore) ---
function Test-ManagerSkipped {
    <#
    .SYNOPSIS
        Tells whether a package manager was excluded with -Skip, and says so.

    .PARAMETER Manager
        The package manager's name as -Skip spells it, e.g. 'winget'.

    .OUTPUTS
        System.Boolean. $true when the manager is skipped.
    #>
    param([string]$Manager)
    if ($Manager -notin $SkipManagers) { return $false }
    Print-Warning "Skipping $Manager (-Skip)."
    return $true
}

function Install-WingetPackages {
    <#
    .SYNOPSIS
        Installs every package listed in winget-packages.txt; exits when winget is missing.
    #>
    Print-Header "Installing winget packages..."
    if (Test-ManagerSkipped 'winget') { return }

    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) {
        Print-Error "winget not found. Please install App Installer from the Microsoft Store."
        exit 1
    }
    if (-not (Test-Path $WingetPackagesFile)) {
        Print-Warning "$WingetPackagesFile not found. Skipping."
        Print-Warning "Create it with one winget package ID per line."
        return
    }

    $packages = Get-Content $WingetPackagesFile | Where-Object { $_ -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    foreach ($pkg in $packages) {
        Run-Command "winget install --id '$pkg' --accept-package-agreements --accept-source-agreements --silent"
    }
    Print-Success "Winget packages installed."
}

function Install-ScoopPackages {
    <#
    .SYNOPSIS
        Installs scoop if missing, adds the buckets in scoop-buckets.txt and
        installs the packages in scoop-packages.txt (then sets up clink).
    #>
    Print-Header "Installing scoop packages..."
    if (Test-ManagerSkipped 'scoop') { return }

    if (Get-Command scoop -ErrorAction SilentlyContinue) {
        Print-Success "scoop is available."
    }
    elseif ($DryRun) {
        Print-Warning "`[DRY RUN`] Would install scoop via get.scoop.sh -RunAsAdmin"
    }
    else {
        Print-Warning "scoop not found. Installing from get.scoop.sh..."
        try {
            # scoop refuses an elevated shell by default, and this script runs
            # as admin; -RunAsAdmin overrides that, scoop still installs per-user.
            $scoopInstaller = Invoke-RestMethod -Uri "https://get.scoop.sh"
            Invoke-Expression "& { $scoopInstaller } -RunAsAdmin"
            $env:Path = [System.Environment]::GetEnvironmentVariable("Path", "Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path", "User")
            Print-Success "scoop installed."
        }
        catch {
            Print-Error "Failed to install scoop: $($_.Exception.Message)"
        }
    }

    if (-not (Get-Command scoop -ErrorAction SilentlyContinue)) {
        Print-Warning "scoop not found. Skipping bucket and package installation."
        return
    }

    $steps = @(
        @{ File = $ScoopBucketsFile; Command = 'scoop bucket add'; Done = 'Scoop buckets added.' }
        @{ File = $ScoopPackagesFile; Command = 'scoop install'; Done = 'Scoop packages installed.' }
    )
    foreach ($step in $steps) {
        if (-not (Test-Path $step.File)) {
            Print-Warning "$($step.File) not found. Skipping."
            continue
        }
        $entries = Get-Content $step.File | Where-Object { $_ -and $_ -notmatch '^\s*#' } | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        foreach ($entry in $entries) {
            Run-Command "$($step.Command) $entry"
        }
        Print-Success $step.Done
    }

    if (Get-Command clink -ErrorAction SilentlyContinue) {
        Run-Command "clink autorun install"
        Run-Command "clink installscripts $env:USERPROFILE\.config\clink"
    }
}

function Install-PackageList {
    <#
    .SYNOPSIS
        Installs every package in a list file with a package manager's install command.

    .PARAMETER Manager
        The manager's executable and -Skip name, e.g. 'npm'.

    .PARAMETER File
        The list file, one package per line.

    .PARAMETER InstallCommand
        The command each package name is appended to, e.g. 'npm install -g'.
    #>
    param(
        [string]$Manager,
        [string]$File,
        [string]$InstallCommand
    )
    Print-Header "Installing $Manager packages..."
    if (Test-ManagerSkipped $Manager) { return }
    if (-not (Test-Path $File)) {
        Print-Warning "$File not found. Skipping."
        return
    }
    if (-not (Get-Command $Manager -ErrorAction SilentlyContinue)) {
        Print-Warning "$Manager not found. Skipping $Manager package installation."
        return
    }
    foreach ($pkg in (Get-Content $File | Where-Object { $_ })) {
        Run-Command "$InstallCommand $pkg"
    }
    Print-Success "$Manager packages installed."
}

# --- Restore ---
function Invoke-Restore {
    <#
    .SYNOPSIS
        Restores dotfiles and installs all dependencies on Windows.
    #>
    Print-Header "Starting Restore... (platform: Windows, pkg managers: winget + scoop)"

    # 0. Enable Developer Mode, Long Paths, and Git defaults (best-effort)
    Enable-DeveloperMode
    Enable-LongPaths
    Configure-GitDefaults

    Disable-SmartAppControl
    Install-WingetPackages
    Install-ScoopPackages

    $globalPackageLists = @(
        @{ Manager = 'npm'; File = $NpmGlobalFile; Install = 'npm install -g' }
        @{ Manager = 'pipx'; File = $PipxPackagesFile; Install = 'pipx install' }
        @{ Manager = 'bun'; File = $BunPackagesFile; Install = 'bun add -g' }
        # through pwsh, as Windows PowerShell keeps its modules elsewhere
        @{ Manager = 'pwsh'; File = $PowerShellModulesFile
           Install = 'pwsh -NoProfile -NonInteractive -Command Install-PSResource -TrustRepository -Name' }
    )
    foreach ($list in $globalPackageLists) {
        Install-PackageList -Manager $list.Manager -File $list.File -InstallCommand $list.Install
    }

    # 8b. Configure MSYS2
    Print-Header "Configuring MSYS2..."
    $msysNsswitch = "C:\msys64\etc\nsswitch.conf"
    if (Test-Path $msysNsswitch) {
        if ($DryRun) {
            Print-Warning "`[DRY RUN`] Would set db_home: windows in $msysNsswitch"
        } else {
            try {
                $content = Get-Content $msysNsswitch -Raw
                if ($content -notmatch '(?m)^db_home:\s*windows\s*$') {
                    if ($content -match '(?m)^db_home:.*$') {
                        $content = $content -replace '(?m)^db_home:.*$', 'db_home: windows'
                    } else {
                        $content += "`ndb_home: windows`n"
                    }
                    Set-Content -Path $msysNsswitch -Value $content -NoNewline
                    Print-Success "Configured db_home: windows in $msysNsswitch."
                } else {
                    Print-Success "db_home is already configured to windows in $msysNsswitch."
                }
            } catch {
                Print-Error "Failed to configure MSYS2: $($_.Exception.Message)"
            }
        }
    } else {
        Print-Warning "MSYS2 nsswitch.conf not found at $msysNsswitch. Skipping."
    }

    $pacmanExe = "C:\msys64\usr\bin\pacman.exe"
    if (Test-ManagerSkipped 'pacman') { }
    elseif (Test-Path $pacmanExe) {
        Run-Command "C:\msys64\usr\bin\pacman.exe -S --noconfirm tmux zsh"
        Print-Success "tmux and zsh installed via MSYS2 pacman."
    } else {
        Print-Warning "MSYS2 pacman not found at $pacmanExe. Skipping tmux and zsh installation."
    }

    # 8c. ssh + mosh server (needs MSYS2 for mosh)
    Install-WindowsSshServer

    # 9. Install WSL with the latest Ubuntu.
    # Two-phase install. On a fresh Windows box, `wsl --install -d Ubuntu`
    # fails with HCS_E_HYPERV_NOT_INSTALLED because distro registration
    # requires Virtual Machine Platform to be already enabled -- the feature
    # install kicked off in the same command doesn't finalize until reboot.
    # So: if VM Platform or the WSL feature isn't already Enabled, run
    # `wsl --install --no-distribution` (enables features, no distro) and
    # stop; the user reboots and re-runs to land Ubuntu.
    #
    # Detect "Ubuntu is usable" via an execution probe (run `:` inside
    # Ubuntu) rather than parsing `wsl --list --quiet`. The list output is
    # UTF-16 LE on many systems even with $env:WSL_UTF8 set, which breaks
    # string matching; a successful exec proves both "registered" AND
    # "reachable" in one reliable signal.
    Print-Header "Installing WSL (with Ubuntu)..."
    $ubuntuReady = $false
    try {
        wsl -d Ubuntu -- bash -c ":" 2>$null
        if ($LASTEXITCODE -eq 0) { $ubuntuReady = $true }
    }
    catch { }

    $wslFreshInstall = $false
    if ($ubuntuReady) {
        Print-Success "WSL + Ubuntu already installed and ready."
    }
    elseif ($DryRun) {
        Print-Warning "`[DRY RUN`] Would ensure VM Platform + WSL features, then run: wsl --install -d Ubuntu --no-launch"
    }
    else {
        $vmPlatform = $null
        $wslFeature = $null
        try {
            $vmPlatform = Get-WindowsOptionalFeature -Online -FeatureName VirtualMachinePlatform -ErrorAction SilentlyContinue
            $wslFeature = Get-WindowsOptionalFeature -Online -FeatureName Microsoft-Windows-Subsystem-Linux -ErrorAction SilentlyContinue
        } catch { }
        $platformReady = $vmPlatform -and $vmPlatform.State -eq 'Enabled' -and $wslFeature -and $wslFeature.State -eq 'Enabled'

        if (-not $platformReady) {
            Print-Warning "Virtual Machine Platform / WSL feature not enabled. Enabling features (distro install deferred until after reboot)..."
            Run-Command "wsl --install --no-distribution"
            Print-Success "WSL platform features install initiated. Reboot, then re-run this script to finish Ubuntu setup."
            $wslFreshInstall = $true
        }
        else {
            Run-Command "wsl --install -d Ubuntu --no-launch"
            if ($LASTEXITCODE -eq 0) {
                Print-Success "WSL + Ubuntu install initiated."
            }
            else {
                Print-Error "wsl --install -d Ubuntu failed (exit $LASTEXITCODE). Reboot and re-run, or install Ubuntu manually."
            }
            $wslFreshInstall = $true
        }
    }

    # 10. Create symlinks
    Create-Symlinks

    # 10a. Now that %USERPROFILE%\.config exists as a junction, persist
    # XDG_CONFIG_HOME so non-zsh sessions resolve it too.
    Set-XdgConfigHome

    # 10b. Hardlink Windows Terminal settings from the repo into LocalState.
    # Runs after Create-Symlinks (and therefore after winget installs WT)
    # so the package's LocalState folder exists (or is creatable).
    Link-WindowsTerminalSettings
    Link-RexConfig

    Link-WarpSettings

    # 10c. Link PowerShell Profile.
    Link-PowerShellProfile

    # 10d. Install Fonts
    Install-Fonts

    # 11. Apply Windows theme + wallpaper
    Apply-WindowsTheme

    # 11b. Restore modern Personalization (accent, dark mode, cursors, etc.)
    # after the theme so its DWM accent overrides theme defaults. Then pin
    # the lock screen via PersonalizationCSP and reapply sign-in programs.
    Configure-Desktop
    Set-ExplorerDefaultFolder
    Restore-WindowsPersonalization
    Apply-WindowsLockScreen
    Restore-WindowsStartup

    # 12. Run install.sh restore inside WSL so Linux-side state (apt, Linuxbrew,
    # stow, zsh) is set up to match. Skip on a fresh install -- the VM Platform
    # feature reboot must complete before Ubuntu can execute commands.
    if ($wslFreshInstall) {
        Print-Header "Skipping WSL install.sh restore (reboot required)"
        Print-Warning "WSL + Ubuntu were just installed. Reboot, then re-run this script to finish the WSL-side setup."
    }
    else {
        Invoke-WslInstall -Subcommand 'restore'
    }

    # 13. Initialize pre-commit
    Print-Header "Setting up pre-commit..."
    if (Get-Command pre-commit -ErrorAction SilentlyContinue) {
        Run-Command "pre-commit install"
        Run-Command "pre-commit run --all-files"
        Print-Success "pre-commit installed and run."
    }
    else {
        Print-Warning "pre-commit not found. Skipping pre-commit setup."
    }

    # 14. Install Screen Saver
    Print-Header "Installing Screen Saver..."
    if (Get-Command MatrixRain.exe -ErrorAction SilentlyContinue) {
        Run-Command "MatrixRain.exe /install"
        Print-Success "MatrixRain screen saver installed."
    }
    else {
        Print-Warning "MatrixRain.exe not found in PATH. Skipping screen saver install."
    }

    # 15. Setup Komorebi Hotkeys Startup
    Print-Header "Setting up Komorebi Hotkeys on Startup..."
    $startupFolder = Join-Path $env:APPDATA "Microsoft\Windows\Start Menu\Programs\Startup"
    $ahkScript = Join-Path $DotfilesTarget ".config\komorebi\komorebic-hotkeys.ahk"
    $shortcutPath = Join-Path $startupFolder "komorebic-hotkeys.lnk"
    
    if (-not $DryRun) {
        try {
            $WshShell = New-Object -ComObject WScript.Shell
            $Shortcut = $WshShell.CreateShortcut($shortcutPath)
            $Shortcut.TargetPath = $ahkScript
            $Shortcut.WorkingDirectory = Split-Path $ahkScript
            $Shortcut.Save()

            Print-Success "Created startup shortcut for komorebic-hotkeys.ahk."
        } catch {
            Print-Error "Failed to create startup shortcut: $($_.Exception.Message)"
        }
    } else {
        Print-Warning "`[DRY RUN`] Would create startup shortcut for komorebic-hotkeys.ahk"
    }

    Write-Host ""
    Write-Host "${C_GREEN}All done! Your dotfiles are set up.${NC}"
    Write-Host ""
}

# --- Backup ---
function Invoke-Backup {
    <#
    .SYNOPSIS
        Backs up the current system state: winget packages, npm/pipx/bun globals,
        and commits changes to git.
    #>
    Print-Header "Starting Backup... (platform: Windows, pkg managers: winget + scoop)"

    # Backup winget packages.
    # Use `winget export --source winget` so the file only contains packages
    # the `winget` source can actually install. Plain `winget list` also shows
    # MSIX/ARP entries (Microsoft Store, classic installers), which break
    # `winget install --id` on restore.
    Print-Header "Backing up winget packages..."
    if (Get-Command winget -ErrorAction SilentlyContinue) {
        if (-not $DryRun) {
            $tempJson = [System.IO.Path]::GetTempFileName()
            try {
                winget export --output $tempJson --source winget --accept-source-agreements | Out-Null
                if (Test-Path $tempJson) {
                    $data = Get-Content $tempJson -Raw -Encoding UTF8 | ConvertFrom-Json
                    $ids = @()
                    foreach ($src in $data.Sources) {
                        foreach ($pkg in $src.Packages) { $ids += $pkg.PackageIdentifier }
                    }
                    $ids | Where-Object { $_ } | Sort-Object -Unique |
                        Out-File -FilePath $WingetPackagesFile -Encoding utf8
                    Print-Success "Winget packages backed up to $WingetPackagesFile."
                }
                else {
                    Print-Warning "winget export produced no output. Skipping."
                }
            }
            finally {
                if (Test-Path $tempJson) { Remove-Item $tempJson -Force -ErrorAction SilentlyContinue }
            }
        }
        else {
            Print-Warning "`[DRY RUN`] Would backup winget packages to $WingetPackagesFile"
        }
    }
    else {
        Print-Warning "winget not found. Skipping."
    }

    # Backup scoop buckets.
    Print-Header "Backing up scoop buckets..."
    if (Get-Command scoop -ErrorAction SilentlyContinue) {
        if (-not $DryRun) {
            scoop bucket list | ForEach-Object { $_.Name } |
                Where-Object { $_ } | Sort-Object -Unique |
                Out-File -FilePath $ScoopBucketsFile -Encoding utf8
            Print-Success "Scoop buckets backed up to $ScoopBucketsFile."
        }
        else {
            Print-Warning "`[DRY RUN`] Would backup scoop buckets to $ScoopBucketsFile"
        }
    }
    else {
        Print-Warning "scoop not found. Skipping scoop bucket backup."
    }

    # Backup scoop packages.
    # For packages from non-default buckets, prefix with `bucket/` so restore
    # can resolve them without relying on bucket resolution order.
    Print-Header "Backing up scoop packages..."
    if (Get-Command scoop -ErrorAction SilentlyContinue) {
        if (-not $DryRun) {
            scoop list | ForEach-Object {
                if (-not $_.Source -or $_.Source -eq 'main') { $_.Name }
                else { "$($_.Source)/$($_.Name)" }
            } | Where-Object { $_ } | Sort-Object -Unique |
                Out-File -FilePath $ScoopPackagesFile -Encoding utf8
            Print-Success "Scoop packages backed up to $ScoopPackagesFile."
        }
        else {
            Print-Warning "`[DRY RUN`] Would backup scoop packages to $ScoopPackagesFile"
        }
    }
    else {
        Print-Warning "scoop not found. Skipping scoop package backup."
    }

    # Backup Global NPM Packages
    Print-Header "Backing up Global NPM Packages..."
    if (Get-Command npm -ErrorAction SilentlyContinue) {
        if (-not $DryRun) {
            # Use --json to reliably distinguish real registry packages from
            # locally-linked directories (e.g. junctions created by dotfiles
            # setup). Real packages have a "version" field; file-linked entries
            # only have "resolved": "file:..." and no version.
            $jsonOutput = npm list -g --depth=0 --json 2>$null | Out-String
            $parsed = $jsonOutput | ConvertFrom-Json
            $npmPackages = @()
            if ($parsed.dependencies) {
                foreach ($prop in $parsed.dependencies.PSObject.Properties) {
                    if ($prop.Name -in @("npm", "corepack")) { continue }
                    if (-not $prop.Value.version) { continue }
                    $npmPackages += $prop.Name
                }
            }
            $npmPackages | Out-File -FilePath $NpmGlobalFile -Encoding utf8
            Print-Success "Global npm packages backed up to $NpmGlobalFile."
        }
        else {
            Print-Warning "`[DRY RUN`] Would backup global npm packages to $NpmGlobalFile"
        }
    }
    else {
        Print-Warning "npm not found. Skipping npm backup."
    }

    # Backup Pipx Packages
    Print-Header "Backing up Pipx Packages..."
    if (Get-Command pipx -ErrorAction SilentlyContinue) {
        if (-not $DryRun) {
            pipx list --short | ForEach-Object { ($_ -split ' ')[0] } | Out-File -FilePath $PipxPackagesFile -Encoding utf8
            Print-Success "Pipx packages backed up to $PipxPackagesFile."
        }
        else {
            Print-Warning "`[DRY RUN`] Would backup pipx packages to $PipxPackagesFile"
        }
    }
    else {
        Print-Warning "pipx not found. Skipping pipx backup."
    }

    # Backup Bun Packages
    Print-Header "Backing up Bun Packages..."
    if (Get-Command bun -ErrorAction SilentlyContinue) {
        if (-not $DryRun) {
            bun pm ls -g | Where-Object { $_ -notmatch 'node_modules' } |
            ForEach-Object { ($_ -split ' ')[1] -replace '@[^@]*$', '' } |
            Out-File -FilePath $BunPackagesFile -Encoding utf8
            Print-Success "Bun packages backed up to $BunPackagesFile."
        }
        else {
            Print-Warning "`[DRY RUN`] Would backup bun packages to $BunPackagesFile"
        }
    }
    else {
        Print-Warning "bun not found. Skipping bun backup."
    }

    # Backup modern Personalization settings, lock screen image, startup
    # programs, and Windows Terminal settings before any symlinks/commits
    # so the new files land in the working tree and are picked up by
    # Create-Symlinks + the final git commit.
    Backup-WindowsLockScreen
    Backup-WindowsPersonalization
    Backup-WindowsStartup
    Backup-WindowsTerminalSettings
    Backup-WarpSettings

    Create-Symlinks

    # Before the commit below, which includes what the WSL side changes: it works in
    # this same clone and leaves committing to Windows.
    Invoke-WslInstall -Subcommand 'backup'

    if (-not $DryRun) {
        # an automatic dotfiles-sync cycle must never run in the middle of this
        $lock = Enter-DotfilesSyncLock -WaitSeconds 300
        if (-not $lock) {
            Print-Warning "dotfiles-sync has held its lock for 5 minutes; skipping the commit this time."
            return
        }
        try {
            $status = git -C $ScriptDir status --porcelain
            # dotfiles-sync commits on its own, so there can be commits to push with a clean tree
            $unpushed = git -C $ScriptDir rev-list '@{u}..HEAD' 2>$null
            if ($status) {
                Print-Warning "Changes detected. Committing and pushing..."
                Invoke-RepoGit "add ."
                Invoke-RepoGit "commit -m 'chore(backup): automated backup of dotfiles changes'"
            }
            if ($status -or $unpushed) {
                if (-not $status) { Print-Warning "Unpushed commits found. Pushing..." }
                Invoke-RepoGit "pull origin main --rebase"
                Invoke-RepoGit "push origin main"
                Print-Success "Changes committed and pushed."
            }
            else {
                Print-Success "No changes detected. Nothing to commit."
            }
        }
        catch {
            Print-Error "Backup not committed and pushed: $($_.Exception.Message)"
        }
        finally {
            $lock.Dispose()
        }
    }
}

function Enter-DotfilesSyncLock {
    <#
    .SYNOPSIS
        Takes the dotfiles-sync lock (an exclusive handle on
        .git\dotfiles-sync\lock, the same one scripts\dotfiles-sync.ps1 uses),
        also waiting while the bash implementation holds lock.d - e.g. the
        WSL cron's install.sh backup, which runs on this same repo.
    .PARAMETER WaitSeconds
        How long to wait for a running sync cycle to finish.
    .OUTPUTS
        The open lock handle (dispose it to release), or $null on timeout.
    #>
    param([int]$WaitSeconds = 300)
    $gitDir = git -C $ScriptDir rev-parse --absolute-git-dir
    $dir = Join-Path $gitDir 'dotfiles-sync'
    $null = New-Item -ItemType Directory -Force -Path $dir
    $path = Join-Path $dir 'lock'
    $bashLock = Join-Path $dir 'lock.d'
    $deadline = (Get-Date).AddSeconds($WaitSeconds)
    while ($true) {
        try {
            $stream = [IO.File]::Open($path, 'OpenOrCreate', 'ReadWrite', 'None')
            # a lock.d older than 30 minutes was left behind; no bash run holds it that long
            if ((Test-Path -LiteralPath $bashLock) -and
                ((Get-Date) - (Get-Item -LiteralPath $bashLock).LastWriteTime).TotalMinutes -ge 30) {
                Remove-Item -LiteralPath $bashLock -Recurse -Force -ErrorAction SilentlyContinue
            }
            if (-not (Test-Path -LiteralPath $bashLock)) { return $stream }
            $stream.Dispose()
        }
        catch [IO.IOException] { }
        if ((Get-Date) -ge $deadline) { return $null }
        Start-Sleep -Seconds 1
    }
}

# --- Schedule ---
function Invoke-Schedule {
    <#
    .SYNOPSIS
        Registers a Windows Task Scheduler task that runs backup hourly, plus
        the dotfiles-sync tasks (continuous sync with the peer) when
        dotfiles-sync is set up in this clone.
    #>
    Print-Header "Scheduling Hourly Backups (Task Scheduler)..."

    $taskName = "DotfilesBackup"
    $scriptPath = Join-Path $ScriptDir "install.ps1"
    # Full path: Task Scheduler cannot find the Store's pwsh alias by name. The
    # alias comes first because the versioned path behind it changes on update.
    $exe = @(
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe')
        (Get-Command pwsh, powershell.exe -CommandType Application -ErrorAction SilentlyContinue).Source
    ) | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    $arguments = "--headless `"$exe`" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$scriptPath`" backup"

    if ($DryRun) {
        Print-Warning "`[DRY RUN`] Would create scheduled task '$taskName' running hourly."
        Print-Warning "`[DRY RUN`] Command: conhost.exe $arguments"
        return
    }

    $action = New-ScheduledTaskAction -Execute (Join-Path $env:WINDIR 'System32\conhost.exe') -Argument $arguments -WorkingDirectory $ScriptDir
    $trigger = New-ScheduledTaskTrigger -Once -At (Get-Date) -RepetitionInterval (New-TimeSpan -Hours 1)
    $settings = New-ScheduledTaskSettingsSet -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    try {
        Register-ScheduledTask -TaskName $taskName -Action $action -Trigger $trigger -Settings $settings -Description "Hourly dotfiles backup" -Force -ErrorAction Stop | Out-Null
        Print-Success "Backup scheduled to run hourly via Task Scheduler."
    }
    catch {
        Print-Error "Failed to create scheduled task: $($_.Exception.Message)"
        exit 1
    }

    # continuous dotfiles-sync with the peer machine (see scripts\dotfiles-sync.ps1)
    $syncScript = Join-Path $ScriptDir 'scripts\dotfiles-sync.ps1'
    if (-not (git -C $ScriptDir config --get dotfiles-sync.label)) {
        Print-Warning "dotfiles-sync is not set up here; skipping its tasks (run: dotfiles-sync setup --label NAME --peer DEVICE)"
    }
    elseif (-not (Get-Command pwsh -ErrorAction SilentlyContinue)) {
        Print-Warning "dotfiles-sync needs PowerShell 7 (pwsh); skipping its tasks"
    }
    else {
        pwsh -NoProfile -File $syncScript -C $ScriptDir schedule
        if ($LASTEXITCODE -eq 0) { Print-Success "dotfiles-sync scheduled (DotfilesSyncWatch, DotfilesSyncTick)." }
        else { Print-Error "Failed to schedule dotfiles-sync." }
    }
}

# --- Main ---
if ($Help -or $Command -eq "help") {
    Print-Help
    exit 0
}

if (-not $Command) {
    Print-Error "No command specified."
    Print-Help
    exit 1
}

if ($DryRun) {
    Print-Warning "Running in dry-run mode. No changes will be made."
}

# Only print logo if not bootstrapping (it will be printed by the local script)
if (Test-IsLocal) {
    Print-Logo
    Print-Success "Detected platform: Windows (winget + scoop)"
    Write-Host ""
}

try {
    switch ($Command) {
        "restore" { Invoke-Restore }
        "backup" { Invoke-Backup }
        "schedule" { Invoke-Schedule }
    }
}
catch {
    Print-Error "Unhandled error: $($_.Exception.Message)"
    if ($_.ScriptStackTrace) {
        Write-Host $_.ScriptStackTrace
    }
    exit 1
}
