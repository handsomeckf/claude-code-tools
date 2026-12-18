param(
    [string]$Title = "Claude Code",
    [string]$Message = "任务完成了，点这条通知回到终端"
)

# 用 PowerShell 7 (pwsh) 来弹通知：BurntToast 在 pwsh 7 下加载 net5.0 版 toolkit，
# 通知显示与交互更稳定。钩子命令用的是 powershell.exe，这里自动转交给 pwsh 7 重新执行。
# 点击通知后的“聚焦终端”动作改由 claude-focus:// 协议处理（install.ps1 负责注册，
# 点击后由 wscript.exe 运行 focus-protocol.vbs，再静默启动 focus-terminal.ps1），
# 与本脚本的 BurntToast 激活机制解耦，不依赖 pwsh 版本、也不会弹多余的窗口。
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
        & $pwshExe -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Title $Title -Message $Message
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

# 2) 构造点击跳转 URI。claude-focus:// 协议由 install.ps1 注册，
#    点击后由 wscript.exe 运行 focus-protocol.vbs，再静默启动 focus-terminal.ps1。
$launch = 'claude-focus://{0}/{1}' -f $tabHex, $shellPid

# 3) 清理旧版（vbs 方案）遗留的跳转器
Get-ChildItem (Join-Path $PSScriptRoot 'focus-terminal-*.vbs') -ErrorAction SilentlyContinue |
    Remove-Item -Force -ErrorAction SilentlyContinue

# 4) Show the toast. Clicking runs the focus script above.
Import-Module BurntToast -ErrorAction SilentlyContinue
$textTitle = New-BTText -Text $Title
$textMsg   = New-BTText -Text $Message
$binding   = New-BTBinding -Children $textTitle, $textMsg
$visual    = New-BTVisual -BindingGeneric $binding
$content   = New-BTContent -Visual $visual -Launch $launch -ActivationType Protocol
Submit-BTNotification -Content $content
