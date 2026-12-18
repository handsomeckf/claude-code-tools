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

if (Test-Hwnd $hwnd) {
    # 点击通知的瞬间，前台窗口是通知弹窗本身（ShellExperienceHost），此时抢前台可能被拒；
    # 弹窗收起后才会放行。所以重试几次，直到前台确实切到目标窗口。
    for ($i = 0; $i -lt 15; $i++) {
        if ([TermUtil]::GetForegroundWindow() -eq $hwnd) { break }
        Focus-Hwnd $hwnd | Out-Null
        Start-Sleep -Milliseconds 150
        if ([TermUtil]::GetForegroundWindow() -eq $hwnd) { break }
    }
}
