<#
.SYNOPSIS
    安装 claude-code-tools 到 Claude Code 用户目录（默认 ~/.claude）。
.DESCRIPTION
    1. 复制 tools/ 和 commands/ 到 ~/.claude/
    2. 在 PowerShell 配置文件中加入 chat 函数
    3. 在 ~/.claude/settings.json 中加入任务完成通知的 Stop 钩子
    4. 检查/安装 BurntToast 模块（Windows Toast 通知依赖）
.EXAMPLE
    .\install.ps1
#>
[CmdletBinding()]
param(
    [string]$ClaudeDir = (Join-Path $env:USERPROFILE '.claude'),
    [string]$ProfilePath = $PROFILE,
    [switch]$SkipToastModule
)

$ErrorActionPreference = 'Stop'
$repoRoot = $PSScriptRoot

Write-Host '== claude-code-tools 安装 ==' -ForegroundColor Cyan
Write-Host "仓库目录: $repoRoot"
Write-Host "Claude 目录: $ClaudeDir"

$toolsDest    = Join-Path $ClaudeDir 'tools'
$commandsDest = Join-Path $ClaudeDir 'commands'
New-Item -ItemType Directory -Force -Path $toolsDest, $commandsDest | Out-Null

# 1) tools / commands
Copy-Item -Path (Join-Path $repoRoot 'tools\*') -Destination $toolsDest -Force
Copy-Item -Path (Join-Path $repoRoot 'commands\*') -Destination $commandsDest -Force
Write-Host '[1/5] 已复制 tools/ 与 commands/'

# 2) claude-focus:// 协议（点击通知跳回终端）
$protoKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Classes\claude-focus')
$protoKey.SetValue('', 'URL:claude-focus Protocol')
$protoKey.SetValue('URL Protocol', '')
$cmdKey = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Classes\claude-focus\shell\open\command')
$vbsPath = Join-Path $toolsDest 'focus-protocol.vbs'
$cmdKey.SetValue('', 'wscript.exe "' + $vbsPath + '" "%1"')
$protoKey.Close()
$cmdKey.Close()
Write-Host '[2/5] 已注册 claude-focus:// 协议（点击通知跳回终端）'

# 3) chat 函数
$profileDir = Split-Path -Path $ProfilePath -Parent
if ($profileDir -and -not (Test-Path -LiteralPath $profileDir)) {
    New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
}
$profileText = ''
if (Test-Path -LiteralPath $ProfilePath) {
    $profileText = Get-Content -LiteralPath $ProfilePath -Raw -ErrorAction SilentlyContinue
}
if ($profileText -and ($profileText -match '(?m)^\s*function\s+chat\b')) {
    Write-Host '[3/5] PowerShell 配置中已有 chat 函数，跳过'
} else {
    $chatBlock = @'

# Claude Code: find/resume conversations across all project folders
function chat { & (Join-Path $env:USERPROFILE '.claude\tools\chat.ps1') @args }
'@
    Add-Content -LiteralPath $ProfilePath -Value $chatBlock -Encoding UTF8
    Write-Host "[3/5] 已添加 chat 函数 -> $ProfilePath"
}

# 3) Stop hook（任务完成通知）
$settingsPath = Join-Path $ClaudeDir 'settings.json'
$notifyPath = (Join-Path $toolsDest 'notify-done.ps1') -replace '\\', '/'
$hookCommand = 'powershell.exe -NoProfile -ExecutionPolicy Bypass -File "' + $notifyPath + '"'

$settings = $null
if (Test-Path -LiteralPath $settingsPath) {
    $raw = Get-Content -LiteralPath $settingsPath -Raw -Encoding UTF8
    if ($raw -and $raw.Trim().Length -gt 0) {
        $settings = $raw | ConvertFrom-Json
    }
}
if ($null -eq $settings) { $settings = [pscustomobject]@{} }

if (-not ($settings.PSObject.Properties.Name -contains 'hooks') -or $null -eq $settings.hooks) {
    $settings | Add-Member -NotePropertyName 'hooks' -NotePropertyValue ([pscustomobject]@{}) -Force
}
if (-not ($settings.hooks.PSObject.Properties.Name -contains 'Stop') -or $null -eq $settings.hooks.Stop) {
    $settings.hooks | Add-Member -NotePropertyName 'Stop' -NotePropertyValue @() -Force
}

$stops = @($settings.hooks.Stop)
$already = $false
foreach ($entry in $stops) {
    foreach ($h in @($entry.hooks)) {
        if ($h.command -and ($h.command -like '*notify-done.ps1*')) { $already = $true }
    }
}

if ($already) {
    Write-Host '[4/5] settings.json 中已有 notify-done Stop 钩子，跳过'
} else {
    $newEntry = [pscustomobject]@{
        hooks = @(
            [pscustomobject]@{
                type    = 'command'
                command = $hookCommand
                timeout = 15
            }
        )
    }
    $settings.hooks.Stop = @($stops + $newEntry)

    if (Test-Path -LiteralPath $settingsPath) {
        Copy-Item -LiteralPath $settingsPath -Destination ($settingsPath + '.bak') -Force
    }
    $json = $settings | ConvertTo-Json -Depth 32
    [System.IO.File]::WriteAllText($settingsPath, $json, (New-Object System.Text.UTF8Encoding($false)))
    Write-Host '[4/5] 已向 settings.json 添加 Stop 通知钩子（原文件备份为 settings.json.bak）'
}

# 4) BurntToast（通知依赖）
if ($SkipToastModule) {
    Write-Host '[5/5] 跳过 BurntToast 检查'
} else {
    # 通知实际由 pwsh 7 弹出（notify-done.ps1 会自动转交），BurntToast 需装在 pwsh 7 的模块路径。
    # 优先用 pwsh 7 安装（其 PowerShellGet 能正常引导 NuGet provider），否则退回当前 PowerShell。
    $pwshExe = (Get-Command pwsh.exe -ErrorAction SilentlyContinue).Source
    if (-not $pwshExe) {
        $pwshCands = @(
            (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'),
            (Join-Path ${env:ProgramFiles(x86)} 'PowerShell\7\pwsh.exe'),
            (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe')
        )
        $pwshExe = $pwshCands | Where-Object { $_ -and (Test-Path -LiteralPath $_) } | Select-Object -First 1
    }
    $burntInstalled = [bool](Get-Module -ListAvailable -Name BurntToast)
    if (-not $burntInstalled -and $pwshExe) {
        $burntInstalled = [bool](& $pwshExe -NoProfile -Command "Get-Module -ListAvailable -Name BurntToast" 2>$null)
    }

    if ($burntInstalled) {
        Write-Host '[5/5] BurntToast 已安装'
    } elseif ($pwshExe) {
        Write-Host '[5/5] 未检测到 BurntToast，用 pwsh 7 为当前用户安装...'
        $setup = "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12; Set-PSRepository -Name PSGallery -InstallationPolicy Trusted -ErrorAction SilentlyContinue; Install-Module BurntToast -Scope CurrentUser -Force -AllowClobber -ErrorAction Stop"
        & $pwshExe -NoProfile -Command $setup
        if ($LASTEXITCODE -eq 0) {
            Write-Host '[5/5] BurntToast 安装完成'
        } else {
            Write-Warning 'BurntToast 自动安装失败，请手动运行: Install-Module BurntToast -Scope CurrentUser -Force'
        }
    } else {
        Write-Host '[5/5] 未检测到 BurntToast，尝试用当前 PowerShell 安装...'
        try {
            Install-Module -Name BurntToast -Scope CurrentUser -Force -AllowClobber -Confirm:$false -ErrorAction Stop
            Write-Host '[5/5] BurntToast 安装完成'
        } catch {
            Write-Warning ('自动安装 BurntToast 失败: ' + $_.Exception.Message)
            Write-Host '  请手动运行: Install-Module BurntToast -Scope CurrentUser -Force'
        }
    }
}

# 执行策略提示
try {
    $policy = Get-ExecutionPolicy -Scope CurrentUser
    if ($policy -in @('Restricted', 'AllSigned')) {
        Write-Warning "当前 PowerShell 执行策略为 $policy，chat.ps1 可能无法运行。可运行: Set-ExecutionPolicy -Scope CurrentUser RemoteSigned"
    }
} catch {}

Write-Host ''
Write-Host '安装完成！' -ForegroundColor Green
Write-Host '  - 重开一个 PowerShell 窗口后即可使用: chat'
Write-Host '  - 重启 Claude Code 后即可使用:    /forkwin'
Write-Host '  - Claude 停止时自动弹出任务完成通知（需要 BurntToast）'
