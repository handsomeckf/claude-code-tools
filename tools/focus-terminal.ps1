param(
    [string]$Tab = '',
    [int]$ShellPid = 0
)

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'terminal-util.ps1')

$hwnd = [IntPtr]::Zero
if ($Tab -match '^0x[0-9A-Fa-f]+$') { $hwnd = [IntPtr][long]$Tab }

# re-resolve from the shell PID if the stored handle has gone stale
if (-not (Test-Hwnd $hwnd) -and $ShellPid -gt 0) {
    $hwnd = Get-TabHwnd $ShellPid
}

# last resort: bring Windows Terminal to the front (active tab)
if (-not (Test-Hwnd $hwnd)) {
    $wt = Get-Process WindowsTerminal -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wt -and $wt.MainWindowHandle -ne 0) { $hwnd = [IntPtr]$wt.MainWindowHandle }
}

if (Test-Hwnd $hwnd) { Focus-Hwnd $hwnd | Out-Null }
