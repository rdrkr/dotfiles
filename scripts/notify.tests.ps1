<#
.SYNOPSIS
    Tests for notify.ps1.
.DESCRIPTION
    Dot-sources the script and replaces psmux, rex and the window functions with
    fakes, so it runs on any platform and touches nothing. Runs without Pester;
    prints PASS/FAIL per check and exits non-zero on any failure.
.EXAMPLE
    pwsh -NoProfile -File scripts/notify.tests.ps1
#>
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot 'notify.ps1')

## Calls the fakes received, in order.
$script:Calls = [Collections.Generic.List[string]]::new()
## Windows Get-AppWindow returns, by process name.
$script:Windows = @{}
## What the fake psmux and rex print, by the start of their command line.
$script:Replies = @{}
## Whether windows can be brought to the front.
$script:CanActivate = $true
## Names of the failed checks.
$script:Failed = [Collections.Generic.List[string]]::new()

function Invoke-Fake {
    <#
    .SYNOPSIS
        Records a command line and returns the reply set for it.
    .PARAMETER Line
        The command line.
    #>
    param([string]$Line)
    $script:Calls.Add($Line)
    $script:Replies.GetEnumerator() | Where-Object { $Line.StartsWith($_.Key) } | ForEach-Object { $_.Value }
}
function psmux { <# .SYNOPSIS Fake psmux. #> Invoke-Fake "psmux $args" }
function rex { <# .SYNOPSIS Fake rex. #> Invoke-Fake "rex $args" }
function Get-AppWindow { <# .SYNOPSIS Fake window list. #> param($ProcessName) $script:Windows[$ProcessName] }
function Select-WindowTab {
    <# .SYNOPSIS Fake tab switch: a window's tabs are its Tabs. #>
    param($Window, $TitlePrefix)
    [bool]($Window.Tabs | Where-Object { $_.StartsWith($TitlePrefix) })
}
function Show-AppWindow { <# .SYNOPSIS Fake activation. #> param($Window) $script:Calls.Add("show $($Window.Title)"); $script:CanActivate }
function Register-PaneUri { <# .SYNOPSIS Fake registration. #> $script:Calls.Add('register') }
function Show-Toast { <# .SYNOPSIS Fake toast. #> param($Xml, $Key, $TimeoutSeconds) $script:Calls.Add("toast $Xml") }

function Assert-That {
    <#
    .SYNOPSIS
        Prints and records a check's result.
    .PARAMETER Name
        What is checked.
    .PARAMETER Ok
        Whether it holds.
    #>
    param([string]$Name, [bool]$Ok)
    if ($Ok) { "PASS $Name" } else { "FAIL $Name"; $script:Failed.Add($Name); $script:Calls | ForEach-Object { "     $_" } }
}

function Set-Scene {
    <#
    .SYNOPSIS
        Starts a check from a clean state.
    .PARAMETER Environment
        Environment variables of the pane; the others that matter are cleared.
    .PARAMETER Replies
        See $script:Replies.
    .PARAMETER Windows
        See $script:Windows.
    #>
    param([hashtable]$Environment = @{}, [hashtable]$Replies = @{}, [hashtable]$Windows = @{})
    foreach ($name in 'TMUX', 'TMUX_PANE', 'REX_BLOCK', 'TERM_PROGRAM') {
        [Environment]::SetEnvironmentVariable($name, $Environment[$name])
    }
    $script:Calls.Clear()
    $script:Replies = $Replies
    $script:Windows = $Windows
    $script:CanActivate = $true
}

$block = 'block:01a29f06-d89b-72bb-8c42-8b96890e1e2f'
$psmuxPane = @{ TMUX = '/tmp/psmux-12/default,5000,0'; TMUX_PANE = '%4' }
$rexPane = @{ TMUX = "/tmp/psmux-12/rex-$($block.Substring(6)),5000,0"; TMUX_PANE = '%0'; REX_BLOCK = $block }
$psmuxReplies = @{
    'psmux display-message -t %4 -p #{session_name}' = 'calm-otter'
    'psmux list-windows' = '1', '2'
    'psmux list-panes -t calm-otter:1' = '1|%1'
    'psmux list-panes -t calm-otter:2' = '1|%3', '2|%4'
}
$rexSession = @{
    session_id = 'session:s'; label = 'my work'
    windows = @(
        @{ window_id = 'window:a'; layers = @(@{ blocks = @(@{ block_id = 'block:other' }) }) }
        @{ window_id = 'window:b'; layers = @(@{ blocks = @(@{ block_id = 'block:x' }, @{ block_id = $block }) }) }
    )
} | ConvertTo-Json -Depth 6
$rexReplies = @{
    'rex session inspect' = $rexSession
    'rex client ls' = '{"clients":[{"client_id":"client:cli"},{"client_id":"client:ios","info":{"kind":"app","platform":"ios"}},{"client_id":"client:win","info":{"kind":"app","platform":"windows"}}]}'
}

# finding the pane
Set-Scene $psmuxPane $psmuxReplies
$found = Find-Pane
Assert-That 'finds a psmux pane' ($found.Kind -eq 'psmux' -and $found.Fields.session -eq 'calm-otter' -and $found.Fields.pane -eq '%4')
Set-Scene $rexPane
Assert-That 'finds a Rex pane under its status bar' ((Find-Pane).Kind -eq 'rex')
Set-Scene @{ REX_BLOCK = $block; TERM_PROGRAM = 'rex' }
Assert-That 'finds a Rex pane without a status bar' ((Find-Pane).Kind -eq 'rex')
Set-Scene ($psmuxPane + @{ REX_BLOCK = $block }) $psmuxReplies
Assert-That 'ignores a REX_BLOCK inherited by a regular psmux' ((Find-Pane).Kind -eq 'psmux')
Set-Scene
Assert-That 'finds no pane elsewhere' ($null -eq (Find-Pane))

# URIs
foreach ($pane in @(
        [pscustomobject]@{ Kind = 'psmux'; Fields = @{ session = 'my work-1'; pane = '%12' } }
        [pscustomobject]@{ Kind = 'rex'; Fields = @{ block = $block } })) {
    $back = ConvertFrom-PaneUri (ConvertTo-PaneUri $pane)
    $same = $back -and $back.Kind -eq $pane.Kind -and -not ($pane.Fields.Keys | Where-Object { $back.Fields[$_] -ne $pane.Fields[$_] })
    Assert-That "reads back a $($pane.Kind) URI" $same
}
foreach ($uri in 'http://x', 'dotfiles-notify:calc?a=b', 'dotfiles-notify:rex?block=block:1', 'dotfiles-notify:psmux?session=a',
    'dotfiles-notify:psmux?session=a%22%3Bcalc&pane=%251', 'dotfiles-notify:psmux?session=-x&pane=%251', "dotfiles-notify:psmux?session=a%0Ab&pane=%251") {
    Assert-That "rejects $uri" ($null -eq (ConvertFrom-PaneUri $uri))
}

# clicking, psmux
$uri = 'dotfiles-notify:psmux?pane=%254&session=calm-otter'
$other = [pscustomobject]@{ Title = 'other: pwsh'; Tabs = @('other: pwsh') }
$mine = [pscustomobject]@{ Title = 'calm-otter: Claude'; Tabs = @('calm-otter: Claude') }
$tabbed = [pscustomobject]@{ Title = 'busy: pwsh'; Tabs = @('busy: pwsh', 'calm-otter: Claude') }
Set-Scene @{} $psmuxReplies @{ WindowsTerminal = @($other, $mine) }
Invoke-Activate $uri
Assert-That 'selects the psmux window and pane' ($script:Calls.Contains('psmux select-window -t calm-otter:2') -and $script:Calls.Contains('psmux select-pane -t calm-otter:2.2'))
Assert-That 'leaves the other psmux windows alone' (-not $script:Calls.Contains('psmux select-window -t calm-otter:1'))
Assert-That 'shows the window with the session' ($script:Calls[-1] -eq 'show calm-otter: Claude')
Set-Scene @{} $psmuxReplies @{ WindowsTerminal = @($other, $tabbed) }
Invoke-Activate $uri
Assert-That 'finds the session in a background tab' ($script:Calls[-1] -eq 'show busy: pwsh')

# clicking, Rex
$uri = ConvertTo-PaneUri ([pscustomobject]@{ Kind = 'rex'; Fields = @{ block = $block } })
$rexOther = [pscustomobject]@{ Title = 'tab - elsewhere' }
$rexMine = [pscustomobject]@{ Title = 'Claude - my work' }
$select = 'rex -C client:win do session.select session_id=session:s window_id=window:b'
Set-Scene @{} $rexReplies @{ Rex = @($rexOther, $rexMine) }
Invoke-Activate $uri
Assert-That 'shows the Rex window, tab and pane' ($script:Calls.Contains("rex focus -s session:s $block") -and $script:Calls.Contains('show Claude - my work') -and $script:Calls[-1] -eq $select)
Set-Scene @{} $rexReplies @{ Rex = @($rexOther, $rexMine) }
$script:CanActivate = $false
Invoke-Activate $uri
Assert-That 'keeps other Rex windows as they are when activation fails' (-not $script:Calls.Contains($select))
Set-Scene @{} $rexReplies @{ Rex = @($rexOther) }
Invoke-Activate $uri
Assert-That 'opens a window for a session none shows' ($script:Calls[-1] -like 'rex do *rex-attach-window.lua client_id=client:win session_id=session:s')

# notifying
$Title = 'Claude Code'; $Message = "a <b> & `"c`" $([char]27)[0m"; $Subtitle = ''; $Project = 'proj'; $AppIcon = ''; $SkipFocusCheck = $false
foreach ($case in @(
        @{ Name = 'stays quiet when the pane is in view'; Active = '11'; Flags = 'attached,focused,UTF-8'; Toast = $false }
        @{ Name = 'notifies when the terminal lost focus'; Active = '11'; Flags = 'attached,UTF-8'; Toast = $true }
        @{ Name = 'notifies from a background window'; Active = '01'; Flags = 'attached,focused,UTF-8'; Toast = $true }
        @{ Name = 'notifies when psmux cannot tell'; Active = ''; Flags = ''; Toast = $true })) {
    Set-Scene $psmuxPane ($psmuxReplies + @{ 'psmux display-message -t %4 -p #{window_active}' = $case.Active; 'psmux list-clients' = $case.Flags })
    Invoke-Notify
    Assert-That $case.Name ([bool]($script:Calls -match '^toast ') -eq $case.Toast)
}
$xml = [xml]($script:Calls[-1].Substring(6))
Assert-That 'writes valid XML with the text intact' ($xml.toast.visual.binding.text[2] -eq 'a <b> & "c" [0m')
Assert-That 'names the session and project' ($xml.toast.visual.binding.text[1] -eq "calm-otter $([char]0xB7) proj")
Assert-That 'opens the pane when clicked' ($xml.toast.activationType -eq 'protocol' -and (ConvertFrom-PaneUri $xml.toast.launch).Fields.pane -eq '%4')
$Message = "one`r`n  two " + 'x' * 5000
Set-Scene
Invoke-Notify
$text = ([xml]($script:Calls[-1].Substring(6))).toast.visual.binding.text[-1]
Assert-That 'shortens a long text to one line' ($text.Length -le 200 -and $text.StartsWith('one two x') -and $text.EndsWith('...'))
Set-Scene
Invoke-Notify
Assert-That 'notifies without a link outside a pane' ($script:Calls.Count -eq 1 -and $script:Calls[0] -notmatch 'launch=')

"$($script:Failed.Count) failed"
exit [Math]::Min($script:Failed.Count, 1)
