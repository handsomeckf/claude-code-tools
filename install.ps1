<#
.SYNOPSIS
    安装 claude-code-tools 到 Claude Code 用户目录（默认 ~/.claude）。
.DESCRIPTION
    1. 复制 tools/ 和 commands/ 到 ~/.claude/
    2. 在 PowerShell 配置文件中加入 chat 和 chatx 函数
    3. 在 ~/.claude/settings.json 中加入任务完成通知的 Stop 钩子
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
Copy-Item -Path (Join-Path $repoRoot 'tools\*') -Destination $toolsDest -Exclude focus-protocol.ps1,register-claude-focus.ps1 -Force
Copy-Item -Path (Join-Path $repoRoot 'commands\*') -Destination $commandsDest -Force
Write-Host '[1/3] 已复制 tools/ 与 commands/'

# 2) chat 函数
$profileDir = Split-Path -Path $ProfilePath -Parent
if ($profileDir -and -not (Test-Path -LiteralPath $profileDir)) {
    New-Item -ItemType Directory -Force -Path $profileDir | Out-Null
}
$profileText = ''
if (Test-Path -LiteralPath $ProfilePath) {
    $profileText = Get-Content -LiteralPath $ProfilePath -Raw -ErrorAction SilentlyContinue
}
if ($profileText -and ($profileText -match '(?m)^\s*function\s+chat\b')) {
    Write-Host '[2/3] PowerShell 配置中已有 chat 函数，跳过'
} else {
    $chatBlock = @'

# Claude Code: find/resume conversations across all project folders
function chat { & (Join-Path $env:USERPROFILE '.claude\tools\chat.ps1') @args }
'@
    Add-Content -LiteralPath $ProfilePath -Value $chatBlock -Encoding UTF8
    Write-Host "[2/3] 已添加 chat 函数 -> $ProfilePath"
}

$chatxBlock = 'function chatx { & (Join-Path $env:USERPROFILE ''.claude\tools\chat.ps1'') -ProjectTree @args }'
if ($profileText -notmatch '(?m)^\s*function\s+chatx\b') {
    Add-Content -LiteralPath $ProfilePath -Value ([Environment]::NewLine + $chatxBlock) -Encoding UTF8
    Write-Host "[2/3] 已添加 chatx 函数 -> $ProfilePath"
}

# Allow existing PowerShell windows to discover chatx without reloading their profile.
if ($profileDir) {
    $moduleDir = Join-Path $profileDir 'Modules\ClaudeChatX'
    New-Item -ItemType Directory -Force -Path $moduleDir | Out-Null
    $moduleFile = Join-Path $moduleDir 'ClaudeChatX.psm1'
    Set-Content -LiteralPath $moduleFile -Value @($chatxBlock, 'Export-ModuleMember -Function chatx') -Encoding UTF8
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
    Write-Host '[3/3] settings.json 中已有 notify-done Stop 钩子，跳过'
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
    Write-Host '[3/3] 已向 settings.json 添加 Stop 通知钩子（原文件备份为 settings.json.bak）'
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
Write-Host '  - 重开一个 PowerShell 窗口后即可使用: chat / chatx'
Write-Host '  - 重启 Claude Code 后即可使用:    /forkwin'
Write-Host '  - Claude 停止时自动弹出任务完成通知'
