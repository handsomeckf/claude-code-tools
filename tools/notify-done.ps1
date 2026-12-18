param(
    [string]$Title = "Claude Code",
    [string]$Message = "任务完成了，点这条通知回到终端"
)

# 必须用 PowerShell 7 (pwsh) 来弹通知：
# BurntToast 在 pwsh 7 下加载的是 net5.0 版 toolkit —— 点击通知时 Windows 会直接以
# Launch 参数启动 pwsh.exe，脚本能正常执行；
# 而在 Windows PowerShell 5.1 下加载的是 net461 版 toolkit，注册的是老式 COM 激活器
# (powershell.exe -ToastActivated)，点击时 Launch 参数不会被执行，只会闪一个黑框。
# 钩子命令用的是 powershell.exe，这里自动转交给 pwsh 7 重新执行本脚本。
if ($PSVersionTable.PSEdition -ne 'Core') {
    $pwshExe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
    if (-not $pwshExe) {
        $cands = @(
            (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'),
            (Join-Path ${env:ProgramFiles(x86)} 'PowerShell\7\pwsh.exe'),
            (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe')
        )
        $pwshExe = $cands | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    }
    if ($pwshExe) {
        & $pwshExe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath @args
        exit
    }
}

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'terminal-util.ps1')

# 1) Locate the terminal tab running this Claude session.
$tab = [IntPtr]::Zero
$shellPid = 0
$found = Get-ClaudeTerminalTab
if ($found) {
    $shellPid = $found.ShellPid
    $tab = $found.Hwnd
}
if (-not (Test-Hwnd $tab)) {
    $shell = Get-ClaudeShellProcess
    if ($shell) {
        $shellPid = $shell.Id
        $tab = Get-TabHwnd $shell.Id
    }
}
if (-not (Test-Hwnd $tab)) {
    $wt = Get-Process WindowsTerminal -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($wt -and $wt.MainWindowHandle -ne 0) { $tab = [IntPtr]$wt.MainWindowHandle }
}
$tabHex = '0x{0:X}' -f $tab.ToInt64()

# 2) Build the launch arguments. 点击通知后，Windows 会用 pwsh.exe 直接运行
#    focus-terminal.ps1，把当前会话所在的 Windows Terminal 标签页带到前台。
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
