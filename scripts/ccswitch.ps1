#Requires -Version 5.1
<#
.SYNOPSIS
    Multi-Account Switcher for Claude Code
.DESCRIPTION
    Simple tool to manage and switch between multiple Claude Code accounts.
    Supports Windows (Credential Manager), macOS (Keychain), Linux, and WSL.
#>

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Configuration
$script:BACKUP_DIR    = Join-Path $HOME '.claude-switch-backup'
$script:SEQUENCE_FILE = Join-Path $script:BACKUP_DIR 'sequence.json'
$script:CLAUDE_SETTINGS = Join-Path $HOME '.claude' 'settings.json'

# GitHub Copilot provider (copilot-proxy-api, github.com/voidsteed/copilot-proxy-api)
$script:COPILOT_PORT       = if ($env:CC3_PORT) { $env:CC3_PORT } else { '4141' }
$script:COPILOT_URL        = "http://127.0.0.1:$($script:COPILOT_PORT)"
$script:COPILOT_OPUS_MODEL = if ($env:CC3_MODEL) { $env:CC3_MODEL } else { 'claude-opus-5.5' }
$script:COPILOT_TOKEN_FILE = Join-Path $HOME '.local' 'share' 'copilot-proxy-api' 'github_token'
$script:COPILOT_LOG        = Join-Path $HOME '.cache' 'copilot-proxy-api.log'
$script:ANTHROPIC_DEFAULT_URL = 'https://api.anthropic.com'

# ─────────────────────────────────────────────
# Platform detection
# ─────────────────────────────────────────────
function Get-Platform {
    if ($IsWindows -or $env:OS -eq 'Windows_NT') {
        if ($env:WSL_DISTRO_NAME) { return 'wsl' }
        return 'windows'
    }
    if ($IsMacOS) { return 'macos' }
    if ($IsLinux) {
        if ($env:WSL_DISTRO_NAME) { return 'wsl' }
        return 'linux'
    }
    return 'unknown'
}

function Test-RunningInContainer {
    if (Test-Path '/.dockerenv') { return $true }
    if (Test-Path '/proc/1/cgroup') {
        $cg = Get-Content '/proc/1/cgroup' -ErrorAction SilentlyContinue
        if ($cg -match 'docker|lxc|containerd|kubepods') { return $true }
    }
    if (Test-Path '/proc/self/mountinfo') {
        $mi = Get-Content '/proc/self/mountinfo' -ErrorAction SilentlyContinue
        if ($mi -match 'docker|overlay') { return $true }
    }
    if ($env:CONTAINER -or $env:container) { return $true }
    return $false
}

# ─────────────────────────────────────────────
# Dependencies
# ─────────────────────────────────────────────
function Test-Dependencies {
    # jq only needed on Unix platforms; Windows uses built-in ConvertFrom/To-Json
    $platform = Get-Platform
    if ($platform -in 'linux', 'wsl', 'macos') {
        if (-not (Get-Command jq -ErrorAction SilentlyContinue)) {
            Write-Error "Required command 'jq' not found. Install with: apt install jq (Linux) or brew install jq (macOS)"
            exit 1
        }
    }
}

# ─────────────────────────────────────────────
# JSON helpers
# ─────────────────────────────────────────────
function Read-JsonFile {
    param([string]$Path)
    if (-not (Test-Path $Path)) { return $null }
    $raw = Get-Content -Raw -Path $Path -ErrorAction Stop
    # -AsHashtable is required because Claude's own config (.claude.json) can
    # contain properties with empty-string names (e.g. nested cache slots), which
    # ConvertFrom-Json refuses to materialize as a PSCustomObject. The returned
    # OrderedHashtable preserves key order and round-trips cleanly via ConvertTo-Json.
    return $raw | ConvertFrom-Json -AsHashtable
}

function Write-JsonFile {
    param([string]$Path, [object]$Content)
    $json = $Content | ConvertTo-Json -Depth 20
    # Validate round-trip. -AsHashtable matches Read-JsonFile so configs with
    # empty-string property names don't fail validation and silently skip writing.
    try { $json | ConvertFrom-Json -AsHashtable | Out-Null }
    catch { Write-Error "Generated invalid JSON for ${Path}"; return }

    $tmp = "${Path}.tmp_$(Get-Random)"
    Set-Content -Path $tmp -Value $json -Encoding UTF8 -NoNewline
    Move-Item -Path $tmp -Destination $Path -Force

    $platform = Get-Platform
    if ($platform -eq 'windows') {
        try {
            $acl = Get-Acl $Path
            $acl.SetAccessRuleProtection($true, $false)
            $rule = New-Object System.Security.AccessControl.FileSystemAccessRule(
                [System.Security.Principal.WindowsIdentity]::GetCurrent().Name,
                'FullControl', 'Allow')
            $acl.SetAccessRule($rule)
            Set-Acl -Path $Path -AclObject $acl -ErrorAction SilentlyContinue
        } catch { <# non-fatal #> }
    } else {
        chmod 600 $Path
    }
}

# ─────────────────────────────────────────────
# Validation
# ─────────────────────────────────────────────
function Test-EmailValid {
    param([string]$Email)
    return $Email -match '^[a-zA-Z0-9._%+\-]+@[a-zA-Z0-9.\-]+\.[a-zA-Z]{2,}$'
}

# ─────────────────────────────────────────────
# Claude config path
# ─────────────────────────────────────────────
function Get-ClaudeConfigPath {
    $primary  = Join-Path $HOME '.claude' '.claude.json'
    $fallback = Join-Path $HOME '.claude.json'
    if (Test-Path $primary) {
        $obj = Read-JsonFile $primary
        if ($obj -and $obj.Contains('oauthAccount')) {
            return $primary
        }
    }
    return $fallback
}

# ─────────────────────────────────────────────
# Directory setup
# ─────────────────────────────────────────────
function Initialize-Directories {
    $platform = Get-Platform
    foreach ($sub in @('', 'configs', 'credentials', 'scripts')) {
        $dir = if ($sub) { Join-Path $script:BACKUP_DIR $sub } else { $script:BACKUP_DIR }
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
        if ($platform -ne 'windows') { chmod 700 $dir }
    }
}

# ─────────────────────────────────────────────
# Sequence file bootstrap
# ─────────────────────────────────────────────
function Initialize-SequenceFile {
    if (Test-Path $script:SEQUENCE_FILE) { return }
    # Write raw JSON so empty 'accounts' is {} not []
    $now = Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ' -AsUTC
    $raw = "{`n  `"activeAccountNumber`": null,`n  `"lastUpdated`": `"$now`",`n  `"sequence`": [],`n  `"accounts`": {}`n}"
    $tmp = "$($script:SEQUENCE_FILE).tmp_$(Get-Random)"
    Set-Content -Path $tmp -Value $raw -Encoding UTF8 -NoNewline
    Move-Item -Path $tmp -Destination $script:SEQUENCE_FILE -Force
    if ((Get-Platform) -ne 'windows') { chmod 600 $script:SEQUENCE_FILE }
}

# ─────────────────────────────────────────────
# Credential storage
# ─────────────────────────────────────────────
function Read-Credentials {
    $platform = Get-Platform
    switch ($platform) {
        'macos' {
            $r = & security find-generic-password -s 'Claude Code-credentials' -w 2>$null
            return $r
        }
        { $_ -in 'linux', 'wsl' } {
            $f = Join-Path $HOME '.claude' '.credentials.json'
            if (Test-Path $f) { return Get-Content -Raw $f }
            return ''
        }
        'windows' {
            try {
                $vault = New-Object Windows.Security.Credentials.PasswordVault
                $c = $vault.Retrieve('Claude Code-credentials', $env:USERNAME)
                $c.RetrievePassword()
                return $c.Password
            } catch {
                $f = Join-Path $HOME '.claude' '.credentials.json'
                if (Test-Path $f) { return Get-Content -Raw $f }
                return ''
            }
        }
    }
    return ''
}

function Write-Credentials {
    param([string]$Credentials)
    $platform = Get-Platform
    switch ($platform) {
        'macos' {
            & security add-generic-password -U -s 'Claude Code-credentials' -a $env:USER -w $Credentials 2>$null
        }
        { $_ -in 'linux', 'wsl' } {
            $dir = Join-Path $HOME '.claude'
            if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
            $f = Join-Path $dir '.credentials.json'
            Set-Content -Path $f -Value $Credentials -NoNewline
            chmod 600 $f
        }
        'windows' {
            try {
                $vault = New-Object Windows.Security.Credentials.PasswordVault
                $c = New-Object Windows.Security.Credentials.PasswordCredential(
                    'Claude Code-credentials', $env:USERNAME, $Credentials)
                $vault.Add($c)
            } catch {
                $dir = Join-Path $HOME '.claude'
                if (-not (Test-Path $dir)) { New-Item -ItemType Directory $dir -Force | Out-Null }
                $f = Join-Path $dir '.credentials.json'
                Set-Content -Path $f -Value $Credentials -NoNewline
            }
        }
    }
}

function Read-AccountCredentials {
    param([string]$AccountNum, [string]$Email)
    $platform = Get-Platform
    if ($platform -eq 'macos') {
        return & security find-generic-password -s "Claude Code-Account-${AccountNum}-${Email}" -w 2>$null
    }
    $f = Join-Path $script:BACKUP_DIR 'credentials' ".claude-credentials-${AccountNum}-${Email}.json"
    if (Test-Path $f) { return Get-Content -Raw $f }
    return ''
}

function Write-AccountCredentials {
    param([string]$AccountNum, [string]$Email, [string]$Credentials)
    $platform = Get-Platform
    if ($platform -eq 'macos') {
        & security add-generic-password -U -s "Claude Code-Account-${AccountNum}-${Email}" -a $env:USER -w $Credentials 2>$null
        return
    }
    $f = Join-Path $script:BACKUP_DIR 'credentials' ".claude-credentials-${AccountNum}-${Email}.json"
    Set-Content -Path $f -Value $Credentials -NoNewline
    if ($platform -ne 'windows') { chmod 600 $f }
}

# ─────────────────────────────────────────────
# Config backup/restore
# ─────────────────────────────────────────────
function Read-AccountConfig {
    param([string]$AccountNum, [string]$Email)
    $f = Join-Path $script:BACKUP_DIR 'configs' ".claude-config-${AccountNum}-${Email}.json"
    if (Test-Path $f) { return Get-Content -Raw $f }
    return ''
}

function Write-AccountConfig {
    param([string]$AccountNum, [string]$Email, [string]$Config)
    $f = Join-Path $script:BACKUP_DIR 'configs' ".claude-config-${AccountNum}-${Email}.json"
    Set-Content -Path $f -Value $Config -NoNewline
    if ((Get-Platform) -ne 'windows') { chmod 600 $f }
}

function Backup-AccountScript {
    param([string]$AccountNum, [string]$Email)
    $src = Join-Path $HOME '.claude' 'fetch-claude-usage.js'
    $dst = Join-Path $script:BACKUP_DIR 'scripts' ".fetch-claude-usage-${AccountNum}-${Email}.js"
    if (Test-Path $src) { Copy-Item $src $dst -Force }
}

function Restore-AccountScript {
    param([string]$AccountNum, [string]$Email)
    $src = Join-Path $script:BACKUP_DIR 'scripts' ".fetch-claude-usage-${AccountNum}-${Email}.js"
    $dst = Join-Path $HOME '.claude' 'fetch-claude-usage.js'
    Remove-Item $dst -Force -ErrorAction SilentlyContinue
    if (Test-Path $src) {
        Copy-Item $src $dst -Force
        if ((Get-Platform) -ne 'windows') { chmod 755 $dst }
    }
}

function Deploy-UsageScripts {
    <#
    .SYNOPSIS
        Deploys the universal usage-fetch script to the active location and a
        per-account backup copy for every managed account.
    .DESCRIPTION
        Every copy is byte-identical; the script self-identifies by its own filename
        (per-account backup copies) or by the active account in sequence.json (the
        active copy). Running this keeps the status line able to show usage for all
        accounts and guarantees a switch never leaves the active script missing.
        Credentials live separately in ~/.claude/usage-secrets.json, so no secrets
        are written here.
    #>
    $template = Join-Path $HOME '.claude' 'fetch-claude-usage-template.js'
    if (-not (Test-Path $template)) { return }

    $activeDst = Join-Path $HOME '.claude' 'fetch-claude-usage.js'
    Copy-Item $template $activeDst -Force
    if ((Get-Platform) -ne 'windows') { chmod 755 $activeDst }

    if (-not (Test-Path $script:SEQUENCE_FILE)) { return }
    $seq = Read-JsonFile $script:SEQUENCE_FILE
    $scriptsDir = Join-Path $script:BACKUP_DIR 'scripts'
    if (-not (Test-Path $scriptsDir)) { New-Item -ItemType Directory -Path $scriptsDir -Force | Out-Null }
    foreach ($num in @($seq.accounts.Keys)) {
        $dst = Join-Path $scriptsDir ".fetch-claude-usage-$num-$($seq.accounts[$num].email).js"
        Copy-Item $template $dst -Force
        if ((Get-Platform) -ne 'windows') { chmod 755 $dst }
    }
}

# ─────────────────────────────────────────────
# Current account
# ─────────────────────────────────────────────
function Get-CurrentAccount {
    $cfgPath = Get-ClaudeConfigPath
    if (-not (Test-Path $cfgPath)) { return 'none' }
    $obj = Read-JsonFile $cfgPath
    if (-not $obj) { return 'none' }
    if (-not $obj.Contains('oauthAccount')) { return 'none' }
    $email = $obj.oauthAccount.emailAddress
    if ($email) { return $email }
    return 'none'
}

# ─────────────────────────────────────────────
# Sequence helpers
# ─────────────────────────────────────────────
function Get-NextAccountNumber {
    if (-not (Test-Path $script:SEQUENCE_FILE)) { return '1' }
    $seq  = Read-JsonFile $script:SEQUENCE_FILE
    $keys = @($seq.accounts.Keys | ForEach-Object { [int]$_ })
    if ($keys.Count -eq 0) { return '1' }
    return [string](($keys | Measure-Object -Maximum).Maximum + 1)
}

function Test-AccountExists {
    param([string]$Email)
    if (-not (Test-Path $script:SEQUENCE_FILE)) { return $false }
    $seq = Read-JsonFile $script:SEQUENCE_FILE
    foreach ($num in @($seq.accounts.Keys)) {
        if ($seq.accounts[$num].email -eq $Email) { return $true }
    }
    return $false
}

function Resolve-AccountIdentifier {
    param([string]$Identifier)
    if ($Identifier -match '^\d+$') { return $Identifier }
    if (-not (Test-Path $script:SEQUENCE_FILE)) { return '' }
    $seq = Read-JsonFile $script:SEQUENCE_FILE
    foreach ($num in @($seq.accounts.Keys)) {
        if ($seq.accounts[$num].email -eq $Identifier) { return $num }
    }
    return ''
}

# ─────────────────────────────────────────────
# GitHub Copilot provider
# ─────────────────────────────────────────────
function Set-ProviderEnv {
    <#
    .SYNOPSIS
        Points every Claude Code session (running ones included) at a provider.
    .DESCRIPTION
        Claude Code hot-applies changed env values from ~/.claude/settings.json to
        running sessions, but a removed key keeps its old value in the process, so
        the Anthropic provider is restored by overwriting the keys with their
        first-party values, never by deleting them. node rewrites the file in place
        (keeping the dotfiles hardlink/symlink and its exact formatting) and only
        when something changed.
    #>
    param([ValidateSet('copilot', 'anthropic')][string]$Provider)
    if ($Provider -eq 'copilot') { $url = $script:COPILOT_URL; $token = 'copilot-proxy' }
    else { $url = $script:ANTHROPIC_DEFAULT_URL; $token = '' }
    if (-not (Test-Path $script:CLAUDE_SETTINGS)) { Set-Content -Path $script:CLAUDE_SETTINGS -Value '{}' }
    $js = @'
const fs = require("fs");
const [file, url, tokenArg] = process.argv.slice(1);
const token = tokenArg === "-" ? "" : tokenArg;
const text = fs.readFileSync(file, "utf8");
const json = JSON.parse(text);
json.env = { ...(json.env || {}), ANTHROPIC_BASE_URL: url, ANTHROPIC_AUTH_TOKEN: token };
const out = JSON.stringify(json, null, 2) + "\n";
if (out !== text) fs.writeFileSync(file, out);
'@
    # empty native arguments are dropped by older PowerShell versions; "-" stands for none
    & node -e $js $script:CLAUDE_SETTINGS $url $(if ($token) { $token } else { '-' })
    if ($LASTEXITCODE -ne 0) { Write-Error "Failed to update $($script:CLAUDE_SETTINGS)"; exit 1 }
}

function Set-ProviderState {
    param([ValidateSet('copilot', 'anthropic')][string]$Provider)
    $seq = Read-JsonFile $script:SEQUENCE_FILE
    $seq['provider']   = if ($Provider -eq 'copilot') { 'copilot' } else { $null }
    $seq.lastUpdated   = Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ' -AsUTC
    Write-JsonFile -Path $script:SEQUENCE_FILE -Content $seq
}

function Test-CopilotActive {
    if (-not (Test-Path $script:SEQUENCE_FILE)) { return $false }
    $seq = Read-JsonFile $script:SEQUENCE_FILE
    return ($seq.Contains('provider') -and $seq.provider -eq 'copilot')
}

function Get-CopilotSlot {
    <#
    .SYNOPSIS
        The Copilot slot number: one past the highest account number ("3" next to accounts 1 and 2).
    #>
    $seq  = Read-JsonFile $script:SEQUENCE_FILE
    $keys = @($seq.accounts.Keys | ForEach-Object { [int]$_ })
    if ($keys.Count -eq 0) { return '1' }
    return [string](($keys | Measure-Object -Maximum).Maximum + 1)
}

function Test-CopilotProxyUp {
    try { $null = Invoke-WebRequest "$($script:COPILOT_URL)/" -TimeoutSec 1 -UseBasicParsing; return $true }
    catch {
        # an HTTP error status still means the proxy is up; StrictMode forbids reading a missing .Response
        $ex = $_.Exception
        return [bool]($ex.PSObject.Properties['Response'] -and $ex.Response)
    }
}

function Test-CopilotProxyProcess {
    <#
    .SYNOPSIS
        True when a copilot-proxy-api for our port is already running (possibly still starting up).
    #>
    $pattern = "copilot-proxy-api.* start --port $($script:COPILOT_PORT)\b"
    if ((Get-Platform) -eq 'windows') {
        return [bool](Get-CimInstance Win32_Process -Filter "CommandLine LIKE '%copilot-proxy-api%'" -ErrorAction SilentlyContinue |
            Where-Object { $_.CommandLine -match $pattern })
    }
    & pgrep -f "copilot-proxy-api.* start --port $($script:COPILOT_PORT)" *> $null
    return ($LASTEXITCODE -eq 0)
}

function Start-CopilotProxy {
    <#
    .SYNOPSIS
        Ensures exactly one copilot-proxy-api serves the port, starting it hidden in the
        background (signing in to GitHub first if needed) only when none is running.
    .DESCRIPTION
        Start-up is serialized across concurrent runs (several windows running cc3 at
        once) with a named mutex; it is released by the OS even if a run is killed.
    #>
    if (Test-CopilotProxyUp) { return }

    $mutex = [System.Threading.Mutex]::new($false, "ccswitch-copilot-proxy-$($script:COPILOT_PORT)")
    $acquired = $false
    try {
        try { $acquired = $mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }
        if (-not $acquired) {
            Write-Host 'Waiting for another cc3 to finish starting copilot-proxy-api...'
            try { $acquired = $mutex.WaitOne([TimeSpan]::FromMinutes(5)) } catch [System.Threading.AbandonedMutexException] { $acquired = $true }
            if (-not $acquired) { Write-Error 'Timed out waiting for the copilot-proxy-api start lock'; exit 1 }
        }

        # re-check under the lock: another run may have started it meanwhile
        if (Test-CopilotProxyUp) { return }

        if (Test-CopilotProxyProcess) {
            Write-Host 'Waiting for the running copilot-proxy-api to come up...'
        } else {
            if (-not (Get-Command npx -ErrorAction SilentlyContinue)) {
                Write-Error 'npx (Node.js) is required to run copilot-proxy-api'; exit 1
            }
            if (-not (Test-Path $script:COPILOT_TOKEN_FILE) -or (Get-Item $script:COPILOT_TOKEN_FILE).Length -eq 0) {
                Write-Host 'Signing in to GitHub for Copilot (one time)...'
                & npx -y copilot-proxy-api@latest auth
                if ($LASTEXITCODE -ne 0) { exit 1 }
            }
            Write-Host "Starting copilot-proxy-api on port $($script:COPILOT_PORT) (log: $($script:COPILOT_LOG))..."
            $null = New-Item -ItemType Directory -Force (Split-Path $script:COPILOT_LOG)
            if ((Get-Platform) -eq 'windows') {
                $cmd = "set COPILOT_OVERRIDE_OPUS=$($script:COPILOT_OPUS_MODEL)&& npx -y copilot-proxy-api@latest start --port $($script:COPILOT_PORT) > `"$($script:COPILOT_LOG)`" 2>&1"
                # one pre-built string: an array element with spaces would get re-quoted and break cmd's parsing
                Start-Process cmd.exe -WindowStyle Hidden -ArgumentList "/c $cmd"
            } else {
                & sh -c "COPILOT_OVERRIDE_OPUS='$($script:COPILOT_OPUS_MODEL)' nohup npx -y copilot-proxy-api@latest start --port $($script:COPILOT_PORT) > '$($script:COPILOT_LOG)' 2>&1 < /dev/null &"
            }
        }
        foreach ($i in 1..120) {
            if (Test-CopilotProxyUp) { return }
            Start-Sleep -Milliseconds 500
        }
        Write-Error "copilot-proxy-api did not start, see $($script:COPILOT_LOG)"; exit 1
    } finally {
        if ($acquired) { $mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Invoke-SwitchToCopilot {
    <#
    .SYNOPSIS
        Switches all sessions to GitHub Copilot.
    .DESCRIPTION
        The OAuth credentials of the active account stay in place untouched, so
        switching back is just a provider flip.
    #>
    Start-CopilotProxy
    Set-ProviderEnv copilot
    Set-ProviderState copilot
    Write-Host "Switched to Account-$(Get-CopilotSlot) (GitHub Copilot, $($script:COPILOT_OPUS_MODEL) via $($script:COPILOT_URL))"
    Invoke-List
    Write-Host ''
}

# ─────────────────────────────────────────────
# Claude process detection
# ─────────────────────────────────────────────
function Test-ClaudeRunning {
    $procs = Get-Process -Name 'claude' -ErrorAction SilentlyContinue
    return ($null -ne $procs -and $procs.Count -gt 0)
}

function Wait-ForClaudeClose {
    if (-not (Test-ClaudeRunning)) { return }
    Write-Host 'Claude Code is running. Please close it first.'
    Write-Host 'Waiting for Claude Code to close...'
    while (Test-ClaudeRunning) { Start-Sleep -Seconds 1 }
    Write-Host 'Claude Code closed. Continuing...'
}

# ─────────────────────────────────────────────
# Commands
# ─────────────────────────────────────────────
function Invoke-AddAccount {
    Initialize-Directories
    Initialize-SequenceFile

    $currentEmail = Get-CurrentAccount
    if ($currentEmail -eq 'none') {
        Write-Error 'No active Claude account found. Please log in first.'
        exit 1
    }
    if (Test-AccountExists $currentEmail) {
        Write-Host "Account $currentEmail is already managed."
        return
    }

    $accountNum    = Get-NextAccountNumber
    $cfgPath       = Get-ClaudeConfigPath
    $currentCreds  = Read-Credentials
    $currentConfig = Get-Content -Raw $cfgPath

    if (-not $currentCreds) {
        Write-Error 'No credentials found for current account'
        exit 1
    }

    $cfgObj      = Read-JsonFile $cfgPath
    $accountUuid = $cfgObj.oauthAccount.accountUuid

    Write-AccountCredentials -AccountNum $accountNum -Email $currentEmail -Credentials $currentCreds
    Write-AccountConfig      -AccountNum $accountNum -Email $currentEmail -Config $currentConfig
    Backup-AccountScript     -AccountNum $accountNum -Email $currentEmail

    # Update sequence.json
    $seq = Read-JsonFile $script:SEQUENCE_FILE
    $now = Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ' -AsUTC

    # accounts is an OrderedHashtable keyed by numeric-string account number.
    $newEntry = [ordered]@{ email = $currentEmail; uuid = $accountUuid; added = $now }
    $seq.accounts[$accountNum] = $newEntry

    $seq.sequence            = @($seq.sequence) + @([int]$accountNum)
    $seq.activeAccountNumber = [int]$accountNum
    $seq.lastUpdated         = $now

    Write-JsonFile -Path $script:SEQUENCE_FILE -Content $seq
    Deploy-UsageScripts
    Write-Host "Added Account ${accountNum}: $currentEmail"
}

function Invoke-RemoveAccount {
    param([string]$Identifier)
    if (-not $Identifier) {
        Write-Host 'Usage: ccswitch --remove-account <account_number|email>'
        exit 1
    }
    if (-not (Test-Path $script:SEQUENCE_FILE)) {
        Write-Error 'No accounts are managed yet'; exit 1
    }

    if ($Identifier -match '^\d+$') {
        $accountNum = $Identifier
    } else {
        if (-not (Test-EmailValid $Identifier)) {
            Write-Error "Invalid email format: $Identifier"; exit 1
        }
        $accountNum = Resolve-AccountIdentifier $Identifier
        if (-not $accountNum) {
            Write-Error "No account found with email: $Identifier"; exit 1
        }
    }

    $seq = Read-JsonFile $script:SEQUENCE_FILE
    if (-not $seq.accounts.Contains($accountNum)) {
        Write-Error "Account-$accountNum does not exist"; exit 1
    }

    $email         = $seq.accounts[$accountNum].email
    $activeAccount = [string]$seq.activeAccountNumber

    if ($activeAccount -eq $accountNum) {
        Write-Warning "Account-$accountNum ($email) is currently active"
    }

    $confirm = Read-Host "Are you sure you want to permanently remove Account-$accountNum ($email)? [y/N]"
    if ($confirm -notin @('y', 'Y')) {
        Write-Host 'Cancelled'; return
    }

    # Remove stored data
    $platform = Get-Platform
    if ($platform -eq 'macos') {
        & security delete-generic-password -s "Claude Code-Account-${accountNum}-${email}" 2>$null
    } else {
        Remove-Item (Join-Path $script:BACKUP_DIR 'credentials' ".claude-credentials-${accountNum}-${email}.json") `
            -Force -ErrorAction SilentlyContinue
    }
    Remove-Item (Join-Path $script:BACKUP_DIR 'configs'  ".claude-config-${accountNum}-${email}.json")            -Force -ErrorAction SilentlyContinue
    Remove-Item (Join-Path $script:BACKUP_DIR 'scripts' ".fetch-claude-usage-${accountNum}-${email}.js")        -Force -ErrorAction SilentlyContinue

    # Update sequence.json
    $seq.accounts.Remove($accountNum)
    $seq.sequence    = @($seq.sequence | Where-Object { $_ -ne [int]$accountNum })
    $seq.lastUpdated = Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ' -AsUTC

    Write-JsonFile -Path $script:SEQUENCE_FILE -Content $seq
    Write-Host "Account-$accountNum ($email) has been removed"
}

function Invoke-List {
    if (-not (Test-Path $script:SEQUENCE_FILE)) {
        Write-Host 'No accounts are managed yet.'
        Invoke-FirstRunSetup
        return
    }

    $currentEmail = Get-CurrentAccount
    $seq          = Read-JsonFile $script:SEQUENCE_FILE

    $activeAccountNum = ''
    if ($currentEmail -ne 'none') {
        foreach ($num in @($seq.accounts.Keys)) {
            if ($seq.accounts[$num].email -eq $currentEmail) {
                $activeAccountNum = $num
                break
            }
        }
    }

    Write-Host 'Accounts:'
    $copilotActive = Test-CopilotActive
    foreach ($num in $seq.sequence) {
        $numStr = [string]$num
        $info   = $seq.accounts[$numStr]
        if ($numStr -eq $activeAccountNum) {
            $mark = if ($copilotActive) { 'signed in' } else { 'active' }
            Write-Host "  ${numStr}: $($info.email) ($mark)"
        } else {
            Write-Host "  ${numStr}: $($info.email)"
        }
    }
    $suffix = if ($copilotActive) { ' (active)' } else { '' }
    Write-Host "  $(Get-CopilotSlot): GitHub Copilot ($($script:COPILOT_OPUS_MODEL))$suffix"
}

function Invoke-Switch {
    if (-not (Test-Path $script:SEQUENCE_FILE)) {
        Write-Error 'No accounts are managed yet'; exit 1
    }

    $currentEmail = Get-CurrentAccount
    if ($currentEmail -eq 'none') {
        Write-Error 'No active Claude account found'; exit 1
    }

    if (-not (Test-AccountExists $currentEmail)) {
        Write-Host "Notice: Active account '$currentEmail' was not managed."
        Invoke-AddAccount
        $seq        = Read-JsonFile $script:SEQUENCE_FILE
        $accountNum = $seq.activeAccountNumber
        Write-Host "It has been automatically added as Account-$accountNum."
        Write-Host "Please run 'ccswitch --switch' again to switch to the next account."
        return
    }

    $seq       = Read-JsonFile $script:SEQUENCE_FILE
    $activeNum = [string]$seq.activeAccountNumber
    $sequence  = @($seq.sequence | ForEach-Object { [string]$_ })

    $currentIndex = [Array]::IndexOf($sequence, $activeNum)

    # GitHub Copilot is the last stop of the rotation
    if (Test-CopilotActive) { Invoke-PerformSwitch $sequence[0]; return }
    if ($currentIndex + 1 -ge $sequence.Count) { Invoke-SwitchToCopilot; return }

    $nextAccount  = $sequence[$currentIndex + 1]

    Invoke-PerformSwitch $nextAccount
}

function Invoke-SwitchTo {
    param([string]$Identifier)
    if (-not $Identifier) {
        Write-Host 'Usage: ccswitch --switch-to <account_number|email>'
        exit 1
    }
    if (-not (Test-Path $script:SEQUENCE_FILE)) {
        Write-Error 'No accounts are managed yet'; exit 1
    }

    if ($Identifier -eq 'copilot' -or $Identifier -eq (Get-CopilotSlot)) {
        Invoke-SwitchToCopilot
        return
    }
    if ($Identifier -match '^\d+$') {
        $targetAccount = $Identifier
    } else {
        if (-not (Test-EmailValid $Identifier)) {
            Write-Error "Invalid email format: $Identifier"; exit 1
        }
        $targetAccount = Resolve-AccountIdentifier $Identifier
        if (-not $targetAccount) {
            Write-Error "No account found with email: $Identifier"; exit 1
        }
    }

    $seq = Read-JsonFile $script:SEQUENCE_FILE
    if (-not $seq.accounts.Contains($targetAccount)) {
        Write-Error "Account-$targetAccount does not exist"; exit 1
    }

    Invoke-PerformSwitch $targetAccount
}

function Invoke-PerformSwitch {
    param([string]$TargetAccount)

    $seq            = Read-JsonFile $script:SEQUENCE_FILE
    $currentAccount = [string]$seq.activeAccountNumber
    $targetEmail    = $seq.accounts[$TargetAccount].email
    $currentEmail   = Get-CurrentAccount
    $cfgPath        = Get-ClaudeConfigPath

    # Step 1 – backup current account state
    $currentCreds  = Read-Credentials
    $currentConfig = Get-Content -Raw $cfgPath

    Write-AccountCredentials -AccountNum $currentAccount -Email $currentEmail -Credentials $currentCreds
    Write-AccountConfig      -AccountNum $currentAccount -Email $currentEmail -Config $currentConfig
    Backup-AccountScript     -AccountNum $currentAccount -Email $currentEmail

    # Step 2 – retrieve target account backup
    $targetCreds  = Read-AccountCredentials -AccountNum $TargetAccount -Email $targetEmail
    $targetConfig = Read-AccountConfig      -AccountNum $TargetAccount -Email $targetEmail

    if (-not $targetCreds -or -not $targetConfig) {
        Write-Error "Missing backup data for Account-$TargetAccount"; exit 1
    }

    # Step 3 – activate target account
    Write-Credentials $targetCreds
    Restore-AccountScript -AccountNum $TargetAccount -Email $targetEmail

    $targetCfgObj = $targetConfig | ConvertFrom-Json -AsHashtable
    if (-not $targetCfgObj.Contains('oauthAccount')) {
        Write-Error 'Invalid oauthAccount in backup'; exit 1
    }
    $oauthSection = $targetCfgObj.oauthAccount

    $currentCfgObj = Read-JsonFile $cfgPath
    $currentCfgObj.oauthAccount = $oauthSection
    Write-JsonFile -Path $cfgPath -Content $currentCfgObj

    # Step 4 – update sequence state
    $seq.activeAccountNumber = [int]$TargetAccount
    $seq.lastUpdated         = Get-Date -Format 'yyyy-MM-ddTHH:mm:ssZ' -AsUTC
    Write-JsonFile -Path $script:SEQUENCE_FILE -Content $seq

    # Leave GitHub Copilot mode (no-op when already on the Anthropic provider)
    Set-ProviderEnv anthropic
    Set-ProviderState anthropic

    # Keep all usage-fetch scripts deployed (active + per-account backups)
    Deploy-UsageScripts

    Write-Host "Switched to Account-$TargetAccount ($targetEmail)"
    Invoke-List
    Write-Host ''
    Write-Host 'Please restart Claude Code to use the new authentication.'
    Write-Host ''
}

function Invoke-FirstRunSetup {
    $currentEmail = Get-CurrentAccount
    if ($currentEmail -eq 'none') {
        Write-Host 'No active Claude account found. Please log in first.'
        return
    }
    $response = Read-Host "No managed accounts found. Add current account ($currentEmail) to managed list? [Y/n]"
    if ($response -in @('n', 'N')) {
        Write-Host "Setup cancelled. You can run 'ccswitch --add-account' later."
        return
    }
    Invoke-AddAccount
}

# ─────────────────────────────────────────────
# Usage
# ─────────────────────────────────────────────
function Show-Usage {
    @"
Multi-Account Switcher for Claude Code
Usage: ccswitch [COMMAND]

Commands:
  --add-account                    Add current account to managed accounts
  --remove-account <num|email>     Remove account by number or email
  --list                           List all managed accounts
  --switch                         Rotate to next account in sequence (GitHub Copilot last)
  --switch-to <num|email|copilot>  Switch to specific account number or email, or GitHub Copilot
  --help                           Show this help message

GitHub Copilot runs through a local copilot-proxy-api (started on demand,
port `$env:CC3_PORT or 4141, opus model `$env:CC3_MODEL or claude-opus-5.5). Switching
updates the env of ~/.claude/settings.json, which running sessions pick up.

Examples:
  ccswitch --add-account
  ccswitch --list
  ccswitch --switch
  ccswitch --switch-to 2
  ccswitch --switch-to user@example.com
  ccswitch --remove-account user@example.com
"@
}

# ─────────────────────────────────────────────
# Entry point
# ─────────────────────────────────────────────
function Main {
    param([string[]]$Arguments)

    # Root check (Unix only – no direct equivalent on Windows)
    $platform = Get-Platform
    if ($platform -notin @('windows')) {
        $uid = & id -u 2>$null
        if ($uid -eq '0' -and -not (Test-RunningInContainer)) {
            Write-Error 'Do not run this script as root (unless running in a container)'
            exit 1
        }
    }

    Test-Dependencies

    $cmd = if ($Arguments.Count -gt 0) { $Arguments[0] } else { '' }

    switch ($cmd) {
        '--add-account'    { Invoke-AddAccount }
        '--remove-account' { Invoke-RemoveAccount -Identifier ($Arguments | Select-Object -Skip 1 -First 1) }
        '--list'           { Invoke-List }
        '--switch'         { Invoke-Switch }
        '--switch-to'      { Invoke-SwitchTo -Identifier ($Arguments | Select-Object -Skip 1 -First 1) }
        '--help'           { Show-Usage }
        ''                 { Show-Usage }
        default {
            Write-Host "Error: Unknown command '$cmd'"
            Show-Usage
            exit 1
        }
    }
}

Main -Arguments $args

