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

# 2) Write a per-session launcher so THIS toast focuses THIS terminal,
#    independent of any other session's notification.
$vbsPath = Join-Path $PSScriptRoot "focus-terminal-$shellPid.vbs"
$focusScript = Join-Path $PSScriptRoot 'focus-terminal.ps1'
$vbsBody = @"
Set shell = CreateObject("WScript.Shell")
shell.Run "powershell.exe -NoProfile -ExecutionPolicy Bypass -File ""$focusScript"" -Tab $tabHex -ShellPid $shellPid", 0, False
"@
Set-Content -Path $vbsPath -Value $vbsBody -Encoding ascii

# 3) Sweep launchers from sessions that ended more than a day ago.
Get-ChildItem (Join-Path $PSScriptRoot 'focus-terminal-*.vbs') -ErrorAction SilentlyContinue |
    Where-Object { $_.LastWriteTime -lt (Get-Date).AddDays(-1) } |
    Remove-Item -Force -ErrorAction SilentlyContinue

# 4) Show the toast. Clicking anywhere runs the per-session .vbs above.
Import-Module BurntToast -ErrorAction SilentlyContinue
$textTitle = New-BTText -Text $Title
$textMsg   = New-BTText -Text $Message
$binding   = New-BTBinding -Children $textTitle, $textMsg
$visual    = New-BTVisual -BindingGeneric $binding
$content   = New-BTContent -Visual $visual -Launch $vbsPath -ActivationType Protocol
Submit-BTNotification -Content $content
