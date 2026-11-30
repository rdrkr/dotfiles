<#
.SYNOPSIS
    Keeps the OpenSSH server running as the signed-in user.

.DESCRIPTION
    Started at logon by the "sshd (user)" scheduled task (see
    Install-WindowsSshServer in install.ps1) under `conhost.exe --headless`,
    so no window shows. The SYSTEM sshd service cannot create a logon token
    for an Entra ID account that authenticates with a key, so sshd runs as the
    user instead, which only accepts logins as that same user.

    sshd is restarted whenever it exits: Task Scheduler's own restart-on-failure
    does not fire when the process is killed. -E is required: without a log
    file, sshd started without a usable stderr never accepts connections.

.EXAMPLE
    conhost.exe --headless pwsh -NoProfile -NonInteractive -File sshd-run.ps1
#>

$sshd = Join-Path $env:WINDIR 'System32\OpenSSH\sshd.exe'
$log = Join-Path $env:ProgramData 'ssh\logs\sshd.log'
New-Item -ItemType Directory -Path (Split-Path $log) -Force | Out-Null

while ($true) {
    & $sshd -E $log
    Start-Sleep -Seconds 5
}
