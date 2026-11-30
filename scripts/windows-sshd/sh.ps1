<#
.SYNOPSIS
    `sh` for pwsh: forwards to MSYS2's POSIX shell.

.DESCRIPTION
    Rootshell starts its mosh session ("Roam") by running `sh -c '<script>'`
    through the ssh login shell, which is pwsh here and has no `sh`. That
    script prepends $HOME/.local/bin to PATH and runs `mosh-server`, which
    then resolves to the POSIX wrapper next to this file rather than to
    MSYS2's own mosh-server.

    SHELL is set because the script ends in `$SHELL -l`; the mosh-server shim
    replaces that command with pwsh anyway.

    Installed by install.ps1 to ~\.local\bin\sh.ps1.

.PARAMETER args
    Arguments for sh, e.g. `-c '<script>'`.

.EXAMPLE
    sh -c 'uname -s'
#>

$env:SHELL = 'pwsh'
& 'C:\msys64\usr\bin\sh.exe' @args
exit $LASTEXITCODE
