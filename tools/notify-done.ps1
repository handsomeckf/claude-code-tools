param(
    [string]$Title = "Claude Code",
    [string]$Message = "任务完成了，点这条通知回到终端"
)

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'terminal-util.ps1')

# 1) Locate the terminal tab running this Claude session.
$tab = [IntPtr]::Zero
$shellPid = 0
$shell = Get-ClaudeShellProcess
if ($shell) {
    $shellPid = $shell.Id
    $tab = Get-TabHwnd $shell.Id
}
if (-not (Test-Hwnd $tab)) {
    $wt = Get-Process WindowsTerminal -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wt -and $wt.MainWindowHandle -ne 0) { $tab = [IntPtr]$wt.MainWindowHandle }
}
$tabHex = '0x{0:X}' -f $tab.ToInt64()

# 2) Build the launch arguments. 点击通知后，Windows 会用 powershell.exe 直接运行
#    focus-terminal.ps1（BurntToast 的默认 AppId 就指向 powershell.exe，Foreground
#    激活会把 Launch 字符串作为 powershell.exe 的参数）。不经过 vbs 中转，因此
#    直接启动的 powershell 进程拥有前台权限，SetForegroundWindow 不会被前台锁拦下。
$focusScript = Join-Path $PSScriptRoot 'focus-terminal.ps1'
$launch = '-WindowStyle Hidden -NoProfile -ExecutionPolicy Bypass -File "{0}" -Tab {1} -ShellPid {2}' -f $focusScript, $tabHex, $shellPid

# 3) 清理旧版（vbs 方案）遗留的跳转器
Get-ChildItem (Join-Path $PSScriptRoot 'focus-terminal-*.vbs') -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue

# 4) Show the toast. Clicking runs the focus script above.
Import-Module BurntToast -ErrorAction SilentlyContinue
$textTitle = New-BTText -Text $Title
$textMsg   = New-BTText -Text $Message
$binding   = New-BTBinding -Children $textTitle, $textMsg
$visual    = New-BTVisual -BindingGeneric $binding
$content   = New-BTContent -Visual $visual -Launch $launch -ActivationType Foreground
Submit-BTNotification -Content $content
