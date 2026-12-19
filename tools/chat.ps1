# chat.ps1 - 跨目录查找 / 恢复 Claude Code 会话（带交互选择器）
# 用法:
#   chat                     列出会话并进入选择器: ↑↓ 选择 / 直接打字筛选 / 按 / 输入中文关键词 / Enter 打开 / Esc 退出
#   chat 3                   直接打开列表里的第 3 个（编号和 chat 列表一致）
#   chat 关键词              先按关键词筛选（标题/首句/最近一句/目录/ID），再进选择器
#   chat 关键词 -Content     连会话正文一起搜(较慢)
#   chat -All                列出全部（默认最多 25 条）
#   chat -Open <会话ID前缀>   直接恢复指定会话
#   chat 关键词 -First       恢复最新的匹配会话
#   chat -Gui                用表格窗口(Out-GridView)选，可鼠标点
#   ... -DryRun              只显示将要执行的命令（不进入选择器）

[CmdletBinding()]
param(
    [Parameter(Position = 0)][string]$Search,
    [string]$Open,
    [switch]$First,
    [switch]$All,
    [switch]$Content,
    [switch]$Codex,
    [switch]$ProjectTree,
    [switch]$Flat,
    [switch]$Gui,
    [switch]$DryRun,
    [int]$Limit = 25
)

$ErrorActionPreference = 'Stop'
$root        = Join-Path $env:USERPROFILE '.claude'
$historyFile = Join-Path $root 'history.jsonl'
$projectsDir = Join-Path $root 'projects'
$cachePath   = Join-Path $root 'tools\.chat-cache.json'

# ---------------- 基础工具 ----------------

function Get-ConsoleWidth {
    try { $w = [Console]::WindowWidth; if ($w -gt 20) { return $w } } catch {}
    return 120
}
function Get-ConsoleHeight {
    try { $h = [Console]::WindowHeight; if ($h -gt 5) { return $h } } catch {}
    return 30
}
function Test-Interactive {
    try {
        if ([Console]::IsInputRedirected -or [Console]::IsOutputRedirected) { return $false }
    } catch { return $false }
    return $true
}

# 中文/全角按 2 列计算，保证对齐
function Get-CharWidth([string]$s, [int]$i) {
    $ch = $s[$i]
    if ([char]::IsHighSurrogate($ch) -and ($i + 1) -lt $s.Length) { return 2 }
    $c = [int]$ch
    if ($c -ge 0x1100 -and (
        ($c -le 0x115F) -or
        ($c -ge 0x2E80 -and $c -le 0xA4CF) -or
        ($c -ge 0xAC00 -and $c -le 0xD7A3) -or
        ($c -ge 0xF900 -and $c -le 0xFAFF) -or
        ($c -ge 0xFE30 -and $c -le 0xFE4F) -or
        ($c -ge 0xFF00 -and $c -le 0xFF60) -or
        ($c -ge 0xFFE0 -and $c -le 0xFFE6))) { return 2 }
    return 1
}
function Get-DisplayWidth([string]$s) {
    if (-not $s) { return 0 }
    $w = 0
    for ($i = 0; $i -lt $s.Length; $i++) {
        if ([char]::IsLowSurrogate($s[$i])) { continue }
        $w += Get-CharWidth $s $i
    }
    return $w
}
# 压成单行并按显示宽度截断/补齐
function Fit([string]$s, [int]$width) {
    if ($width -le 0) { return '' }
    if ($null -eq $s) { $s = '' }
    $s = ($s -replace '[\r\n\t]+', ' ' -replace '\s{2,}', ' ').Trim()
    $dw = Get-DisplayWidth $s
    if ($dw -le $width) { return $s + (' ' * ($width - $dw)) }
    $sb = New-Object System.Text.StringBuilder
    $acc = 0
    for ($i = 0; $i -lt $s.Length; $i++) {
        $ch = $s[$i]
        if ([char]::IsLowSurrogate($ch)) { continue }
        $cw = Get-CharWidth $s $i
        if ($acc + $cw -gt $width - 1) { break }
        [void]$sb.Append($ch)
        if ($cw -eq 2 -and [char]::IsHighSurrogate($ch) -and ($i + 1) -lt $s.Length) { [void]$sb.Append($s[$i + 1]); $i++ }
        $acc += $cw
    }
    [void]$sb.Append('…'); $acc += 1
    if ($acc -lt $width) { [void]$sb.Append(' ' * ($width - $acc)) }
    return $sb.ToString()
}

# 过滤掉 /命令、[Image #1] 之类没有信息量的输入；返回 $null 表示无意义
function CleanPrompt([string]$s) {
    if (-not $s) { return $null }
    $t = $s.Trim()
    if (-not $t) { return $null }
    if ($t.StartsWith('/')) { return $null }
    $t2 = $t -replace '^(\[(?:Image|Pasted text|Request)[^\]]*\]\s*)+', ''
    if (-not $t2.Trim()) { return $null }
    return $t2.Trim()
}

function Format-When($dt) {
    if (-not $dt) { return '' }
    $today = (Get-Date).Date
    $diff  = ($today - $dt.Date).Days
    if ($diff -eq 0) { return ('今天 ' + $dt.ToString('HH:mm')) }
    if ($diff -eq 1) { return ('昨天 ' + $dt.ToString('HH:mm')) }
    if ($dt.Year -eq $today.Year) { return ($dt.ToString('MM-dd HH:mm') + '  ' + $diff + '天前') }
    return $dt.ToString('yyyy-MM-dd HH:mm')
}

# ---------------- 会话文件扫描（带缓存，只读新增部分） ----------------

function Get-UserLineText([string]$line) {
    try { $o = $line | ConvertFrom-Json } catch { return $null }
    if ($o.type -ne 'user') { return $null }
    if ($o.isMeta -or $o.isSidechain) { return $null }
    if ($o.toolUseResult) { return $null }
    $c = $o.message.content
    $texts = @()
    if ($c -is [string]) { $texts += $c }
    elseif ($c -is [array]) {
        foreach ($b in $c) {
            if ($b.type -eq 'text' -and $b.text) { $texts += $b.text }
        }
    }
    foreach ($t in $texts) {
        $u = $t.Trim()
        if (-not $u) { continue }
        if ($u.StartsWith('<')) { continue }   # system-reminder / command 之类
        $cp = CleanPrompt $u
        if ($cp) { return $cp }
    }
    return $null
}

function Get-FileMeta([string]$file, $prev) {
    $fi = Get-Item -LiteralPath $file -ErrorAction SilentlyContinue
    if (-not $fi) { return $null }
    $size  = [long]$fi.Length
    $ticks = $fi.LastWriteTimeUtc.Ticks

    if ($prev -and -not ($prev.PSObject.Properties.Name -contains 'Prompts')) { $prev = $null }  # 旧版缓存
    if ($prev) {
        if ([long]$prev.Scanned -eq $size -and [long]$prev.Ticks -eq $ticks) { return $prev }
        if ([long]$prev.Scanned -gt $size) { $prev = $null }   # 文件被重写过，全量重扫
    }
    if ($prev -and [long]$prev.Scanned -eq $size) {
        $prev.Ticks = $ticks   # 内容没变长，只是时间戳变了
        return $prev
    }

    $meta = [pscustomobject]@{
        Scanned   = $size
        Ticks     = $ticks
        AiTitle   = $null
        FirstText = $null
        Cwd       = $null
        StartTs   = $null
        Prompts   = 0
    }
    $startAt = [long]0
    if ($prev) {
        $meta.AiTitle   = $prev.AiTitle
        $meta.FirstText = $prev.FirstText
        $meta.Cwd       = $prev.Cwd
        $meta.StartTs   = $prev.StartTs
        $meta.Prompts   = [int]$prev.Prompts
        $startAt = [long]$prev.Scanned
    }
    $needHead = (-not $meta.FirstText) -or (-not $meta.Cwd) -or (-not $meta.StartTs)

    $fs = [System.IO.File]::Open($file, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
        ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
    try {
        if ($startAt -gt 0) { [void]$fs.Seek($startAt, [System.IO.SeekOrigin]::Begin) }
        $sr = New-Object System.IO.StreamReader($fs, [System.Text.Encoding]::UTF8, $false, 65536)
        try {
            while ($true) {
                $line = $sr.ReadLine()
                if ($null -eq $line) { break }
                if ($line.Length -eq 0) { continue }

                if ($line.Contains('"type":"ai-title"')) {
                    $m = [regex]::Match($line, '"aiTitle":"((?:[^"\\]|\\.)*)"')
                    if ($m.Success) {
                        $t = $m.Groups[1].Value
                        if ($t.Contains('\')) { try { $t = ($line | ConvertFrom-Json).aiTitle } catch {} }
                        if ($t) { $meta.AiTitle = $t }
                    }
                    continue
                }
                # 统计真正的用户提问（排除工具结果、sidechain、元消息、/命令、<tag> 注入）
                if ($line.Contains('"type":"user"') -and -not $line.Contains('"isSidechain":true') -and -not $line.Contains('"tool_use_id"') -and -not $line.Contains('"isMeta":true')) {
                    $cm = [regex]::Match($line, '"content":("((?:[^"\\]|\\.){0,24})|\[)')
                    if ($cm.Success -and ($cm.Groups[1].Value -eq '[' -or (-not $cm.Groups[2].Value.StartsWith('<') -and -not $cm.Groups[2].Value.StartsWith('/')))) {
                        $meta.Prompts = [int]$meta.Prompts + 1
                    }
                }
                if (-not $needHead) { continue }

                if (-not $meta.StartTs -and $line.Contains('"timestamp":"')) {
                    $m = [regex]::Match($line, '"timestamp":"([^"]+)"')
                    if ($m.Success) {
                        try { $meta.StartTs = [DateTimeOffset]::Parse($m.Groups[1].Value).LocalDateTime.ToString('yyyy-MM-dd HH:mm') } catch {}
                    }
                }
                if (-not $meta.Cwd -and $line.Contains('"cwd":"')) {
                    $m = [regex]::Match($line, '"cwd":"((?:[^"\\]|\\.)*)"')
                    if ($m.Success) {
                        $v = $m.Groups[1].Value
                        if ($v.Contains('\')) { $v = [regex]::Unescape($v) }
                        if ($v) { $meta.Cwd = $v }
                    }
                }
                if (-not $meta.FirstText -and $line.Contains('"type":"user"') -and -not $line.Contains('"isSidechain":true')) {
                    $txt = Get-UserLineText $line
                    if ($txt) { $meta.FirstText = $txt }
                }
                if ($meta.StartTs -and $meta.Cwd -and $meta.FirstText) { $needHead = $false }
            }
        } finally { $sr.Dispose() }
    } finally { $fs.Dispose() }
    return $meta
}

function Test-ContentHit([string]$file, [string]$needle) {
    $n = 0
    foreach ($line in [System.IO.File]::ReadLines($file, [System.Text.Encoding]::UTF8)) {
        $n++
        if ($line.Contains($needle)) { return $true }
        if ($n -gt 200000) { break }
    }
    return $false
}

# ---------------- 展示 ----------------

function Build-Row($s, [int]$idx, [int]$W) {
    $projW = 22; $whenW = 19; $cntW = 6
    if ($W -lt 100) { $projW = 15 }
    $titleW = $W - 3 - 2 - $projW - 2 - $whenW - 2 - $cntW
    if ($titleW -lt 16) { $titleW = 16 }

    $proj = $s.Project
    if ($proj) { $proj = $proj -replace [regex]::Escape($env:USERPROFILE), '~' }
    $when = Format-When $s.Last
    $cnt  = if ($s.Count) { "$($s.Count)条" } else { '' }
    $l1 = ('{0,2} ' -f $idx) + (Fit $s.Title $titleW) + '  ' + (Fit $proj $projW) + '  ' + (Fit $when $whenW) + '  ' + $cnt

    $first = $s.First; $recent = $s.Recent
    if ($first -and $recent -and $recent -eq $first) { $recent = $null }
    if ($first -and $recent) {
        $tot = $W - 16
        if ($tot -lt 24) { $tot = 24 }
        $fb = [int]($tot * 0.55)
        if ($fb -lt 8) { $fb = 8 }
        $rb = $tot - $fb
        if ($rb -lt 8) { $rb = 8 }
        $l2 = '    首: ' + (Fit $first $fb) + ' · 最近: ' + (Fit $recent $rb)
    } elseif ($first) {
        $l2 = '    首: ' + (Fit $first ($W - 8))
    } elseif ($recent) {
        $l2 = '    最近: ' + (Fit $recent ($W - 11))
    } else {
        $l2 = ''
    }
    return @($l1.TrimEnd(), $l2.TrimEnd())
}

function Write-List($Sessions, [int]$Count) {
    $W = [Math]::Min((Get-ConsoleWidth), 140)
    for ($i = 0; $i -lt $Count; $i++) {
        $row = Build-Row $Sessions[$i] ($i + 1) $W
        Write-Host $row[0] -ForegroundColor Gray
        if ($row[1]) { Write-Host $row[1] -ForegroundColor DarkGray }
    }
}

function Test-Match($s, [string]$q) {
    if (-not $q) { return $true }
    if ($s.Title -and $s.Title -like "*$q*") { return $true }
    if ($s.First -and $s.First -like "*$q*") { return $true }
    if ($s.Recent -and $s.Recent -like "*$q*") { return $true }
    if ($s.Project -and $s.Project -like "*$q*") { return $true }
    if ($s.Id.StartsWith($q)) { return $true }
    return $false
}

# 补齐到指定显示宽度（超宽时截断）
function Pad-Display([string]$s, [int]$width) {
    if ($null -eq $s) { $s = '' }
    $dw = Get-DisplayWidth $s
    if ($dw -lt $width) { return $s + (' ' * ($width - $dw)) }
    if ($dw -eq $width) { return $s }
    return (Fit $s $width)
}

# 增量重绘一帧: 只重写发生变化/颜色变化的行，不整屏清屏，避免闪烁
# 约定: 光标停在本帧最后一行行首；$frame.Lines 记录上一帧
function Draw-Frame($frame, $newLines) {
    $n = $newLines.Count
    $prev = $frame.Lines
    $full = ($null -eq $prev) -or ($prev.Count -ne $n)
    if (-not $full) {
        # 回到上一帧第一行（用相对位置，兼容有滚动缓冲区的控制台）
        [Console]::SetCursorPosition(0, [Console]::CursorTop - ($n - 1))
    }
    $startRow = [Console]::CursorTop
    for ($i = 0; $i -lt $n; $i++) {
        $ln = $newLines[$i]
        if (-not $full) {
            $p = $prev[$i]
            if ($p.T -ceq $ln.T -and $p.Fg -eq $ln.Fg -and $p.Bg -eq $ln.Bg) { continue }
        }
        [Console]::SetCursorPosition(0, $startRow + $i)
        [Console]::ForegroundColor = $ln.Fg
        [Console]::BackgroundColor = $ln.Bg
        [Console]::Write($ln.T)
    }
    [Console]::SetCursorPosition(0, $startRow + $n - 1)
    $frame.Lines = $newLines
}

# 交互选择器: 返回选中的会话对象，Esc 返回 $null
function Start-Picker($Sessions, [int]$Count) {
    $W = [Math]::Min((Get-ConsoleWidth) - 1, 140)
    if ($W -lt 30) { $W = 30 }
    $sel = 0; $top = 0; $filter = ''
    $origFg = [Console]::ForegroundColor
    $origBg = [Console]::BackgroundColor
    $blank = ' ' * $W
    $frame = [pscustomobject]@{ Lines = $null }

    try { [Console]::CursorVisible = $false } catch {}
    try { [Console]::Clear() } catch {}
    try {
        while ($true) {
            $view = New-Object System.Collections.ArrayList
            for ($i = 0; $i -lt $Count; $i++) {
                $s = $Sessions[$i]
                if (Test-Match $s $filter) { [void]$view.Add([pscustomobject]@{ Idx = $i + 1; S = $s }) }
            }
            if ($sel -ge $view.Count) { $sel = [Math]::Max(0, $view.Count - 1) }
            # 每屏条数: 总行数 = 2*rowsPer + 6，不能超出窗口高度，否则滚动会让相对定位错位
            $rowsPer = [Math]::Max(3, [int](([Math]::Min((Get-ConsoleHeight), 50) - 8) / 2))
            if ($sel -lt $top) { $top = $sel }
            if ($sel -ge $top + $rowsPer) { $top = $sel - $rowsPer + 1 }
            if ($top + $rowsPer -gt $view.Count) { $top = [Math]::Max(0, $view.Count - $rowsPer) }
            if ($top -lt 0) { $top = 0 }

            # 组装整帧（固定行数，每行补齐到 W，覆盖旧内容）
            $lines = New-Object System.Collections.ArrayList
            $hdr = "Claude 会话 · 共 $Count 个"
            if ($view.Count -ne $Count) { $hdr += " · 匹配 $($view.Count) 个" }
            if ($filter) { $hdr += " · 筛选: $filter" }
            [void]$lines.Add([pscustomobject]@{ T = (Fit $hdr $W); Fg = [ConsoleColor]::White; Bg = $origBg })
            [void]$lines.Add([pscustomobject]@{ T = (Fit '  ↑↓ 选择 · 直接打字筛选 · / 输入中文关键词 · Enter 打开 · Esc 退出' $W); Fg = [ConsoleColor]::DarkGray; Bg = $origBg })
            [void]$lines.Add([pscustomobject]@{ T = $blank; Fg = $origFg; Bg = $origBg })
            $end = [Math]::Min($view.Count, $top + $rowsPer)
            for ($k = 0; $k -lt $rowsPer; $k++) {
                $r = $top + $k
                if ($r -lt $end) {
                    $item = $view[$r]
                    $row = Build-Row $item.S $item.Idx $W
                    if ($r -eq $sel) {
                        [void]$lines.Add([pscustomobject]@{ T = (Pad-Display ('>' + $row[0].Substring(1)) $W); Fg = [ConsoleColor]::Black; Bg = [ConsoleColor]::Cyan })
                        [void]$lines.Add([pscustomobject]@{ T = (Pad-Display $row[1] $W); Fg = [ConsoleColor]::White; Bg = $origBg })
                    } else {
                        [void]$lines.Add([pscustomobject]@{ T = (Pad-Display (' ' + $row[0]) $W); Fg = [ConsoleColor]::Gray; Bg = $origBg })
                        [void]$lines.Add([pscustomobject]@{ T = (Pad-Display $row[1] $W); Fg = [ConsoleColor]::DarkGray; Bg = $origBg })
                    }
                } else {
                    [void]$lines.Add([pscustomobject]@{ T = $blank; Fg = $origFg; Bg = $origBg })
                    [void]$lines.Add([pscustomobject]@{ T = $blank; Fg = $origFg; Bg = $origBg })
                }
            }
            [void]$lines.Add([pscustomobject]@{ T = $blank; Fg = $origFg; Bg = $origBg })
            if ($view.Count -eq 0) {
                [void]$lines.Add([pscustomobject]@{ T = (Fit '  没有匹配的会话（Backspace 删字 / Esc 清除筛选）' $W); Fg = [ConsoleColor]::Yellow; Bg = $origBg })
            } elseif ($top -gt 0 -or $end -lt $view.Count) {
                [void]$lines.Add([pscustomobject]@{ T = (Fit ("  -- 第 {0}-{1} 条 / 共 {2} 条 --" -f ($top + 1), $end, $view.Count) $W); Fg = [ConsoleColor]::DarkGray; Bg = $origBg })
            } else {
                [void]$lines.Add([pscustomobject]@{ T = $blank; Fg = $origFg; Bg = $origBg })
            }
            [void]$lines.Add([pscustomobject]@{ T = (Fit ("  筛选: {0}_" -f $filter) $W); Fg = [ConsoleColor]::Yellow; Bg = $origBg })

            Draw-Frame $frame $lines

            $key = [Console]::ReadKey($true)
            if ($key.Key -eq [ConsoleKey]::UpArrow) { if ($sel -gt 0) { $sel-- } }
            elseif ($key.Key -eq [ConsoleKey]::DownArrow) { if ($sel -lt $view.Count - 1) { $sel++ } }
            elseif ($key.Key -eq [ConsoleKey]::PageUp) { $sel = [Math]::Max(0, $sel - $rowsPer); if ($sel -lt $top) { $top = $sel } }
            elseif ($key.Key -eq [ConsoleKey]::PageDown) { $sel = [Math]::Min([Math]::Max(0, $view.Count - 1), $sel + $rowsPer) }
            elseif ($key.Key -eq [ConsoleKey]::Enter) {
                if ($view.Count -gt 0 -and $sel -lt $view.Count) {
                    try { [Console]::CursorVisible = $true } catch {}
                    try { [Console]::Clear() } catch {}
                    return $view[$sel].S
                }
            }
            elseif ($key.Key -eq [ConsoleKey]::Escape) {
                if ($filter) { $filter = ''; $sel = 0; $top = 0 }
                else {
                    try { [Console]::CursorVisible = $true } catch {}
                    try { [Console]::Clear() } catch {}
                    return $null
                }
            }
            elseif ($key.Key -eq [ConsoleKey]::Backspace) {
                if ($filter) { $filter = $filter.Substring(0, $filter.Length - 1); $sel = 0; $top = 0 }
            }
            elseif ($key.Key -eq [ConsoleKey]::C -and ($key.Modifiers -band [ConsoleModifiers]::Control)) {
                try { [Console]::CursorVisible = $true } catch {}
                try { [Console]::Clear() } catch {}
                return $null
            }
            elseif ($key.KeyChar -eq '/') {
                try { [Console]::CursorVisible = $true } catch {}
                Write-Host ''
                $q = Read-Host '输入关键词（支持中文/粘贴，直接回车=清除筛选）'
                try { [Console]::CursorVisible = $false } catch {}
                $frame.Lines = $null
                try { [Console]::Clear() } catch {}
                $filter = if ($null -eq $q) { '' } else { $q.Trim() }
                $sel = 0; $top = 0
            }
            elseif ($key.KeyChar -and [int]$key.KeyChar -ge 32) {
                $filter += $key.KeyChar
                $sel = 0; $top = 0
            }
        }
    } finally {
        try { [Console]::CursorVisible = $true } catch {}
        try { [Console]::ForegroundColor = $origFg; [Console]::BackgroundColor = $origBg } catch {}
    }
}

function Get-ChatProjects($Sessions, $Catalog, [bool]$OnlyCodex) {
    $lookup = @{}
    foreach ($session in $Sessions) { $lookup[$session.Id] = $session }
    $linked = @{}
    foreach ($group in $Catalog) {
        $children = foreach ($entry in $group.items) {
            $session = $lookup[[string]$entry.sid]
            if ($session) { $linked[$session.Id] = $true }
            $status = if ($session) { '' } elseif ($entry.status) { $entry.status } else { '未同步' }
            [pscustomobject]@{
                Title = $entry.title
                Session = $session
                Status = $status
                Last = [DateTimeOffset]::FromUnixTimeSeconds($entry.updated).LocalDateTime
            }
        }
        [pscustomobject]@{ Name = $group.name; Source = 'Codex'; Items = @($children | Sort-Object @{ Expression = { [bool]$_.Status } }, @{ Expression = { $_.Last }; Descending = $true }) }
    }
    if (!$OnlyCodex) {
        $others = $Sessions | Where-Object { !$linked.ContainsKey($_.Id) }
        foreach ($group in ($others | Group-Object Project | Sort-Object { $_.Group[0].Last } -Descending)) {
            $children = foreach ($session in $group.Group) {
                [pscustomobject]@{ Title = $session.Title; Session = $session; Status = ''; Last = $session.Last }
            }
            [pscustomobject]@{ Name = $group.Name; Source = 'Claude'; Items = @($children | Sort-Object @{ Expression = { [bool]$_.Status } }, @{ Expression = { $_.Last }; Descending = $true }) }
        }
    }
}

function Get-ProjectRows($Groups, $Expanded, [string]$Query) {
    $pattern = '*' + [WildcardPattern]::Escape($Query) + '*'
    for ($i = 0; $i -lt $Groups.Count; $i++) {
        $group = $Groups[$i]
        $children = $group.Items
        if ($Query -and $group.Name -notlike $pattern) {
            $children = @($children | Where-Object {
                $_.Title -like $pattern -or ($_.Session -and $_.Session.First -like $pattern)
            })
            if (!$children.Count) { continue }
        }
        $parent = [pscustomobject]@{
            Index = $i; Group = $group; Child = $null
            Count = $children.Count; Open = [bool]$Expanded[$i]
        }
        $parent
        if ($parent.Open) {
            foreach ($child in $children) {
                [pscustomobject]@{ Index = $i; Group = $group; Child = $child }
            }
        }
    }
}

function Format-ProjectRow($Row, [int]$Width) {
    if (!$Row.Child) {
        $marker = if (!$Row.Count) { '·' } elseif ($Row.Open) { '▼' } else { '▶' }
        $suffix = "  $($Row.Count)  $($Row.Group.Source)"
        $name = Fit $Row.Group.Name ($Width - 3 - $suffix.Length)
        return " $marker $name$suffix"
    }
    $child = $Row.Child
    $suffix = if ($child.Status) { "  [$($child.Status)]" } else { '  ' + (Format-When $child.Last) }
    $name = Fit $child.Title ($Width - 5 - (Get-DisplayWidth $suffix))
    return "     $name$suffix"
}

function Show-ChatProjects($Groups, [bool]$Interactive) {
    $expanded = @{}
    $width = [Math]::Max(28, [Math]::Min((Get-ConsoleWidth) - 1, 140))
    if (!$Interactive) {
        for ($i = 0; $i -lt $Groups.Count; $i++) { $expanded[$i] = $true }
        foreach ($row in (Get-ProjectRows $Groups $expanded '')) {
            Write-Host (Format-ProjectRow $row $width)
        }
        return
    }
    $fg = [Console]::ForegroundColor
    $bg = [Console]::BackgroundColor
    $frame = [pscustomobject]@{ Lines = $null }
    $selected = 0
    $top = 0
    $query = ''
    $notice = ''
    try {
        [Console]::CursorVisible = $false
        [Console]::Clear()
        while ($true) {
            $rows = @(Get-ProjectRows $Groups $expanded $query)
            $selected = [Math]::Max(0, [Math]::Min($selected, $rows.Count - 1))
            $current = if ($rows.Count) { $rows[$selected] }
            $height = [Math]::Max(1, [Math]::Min((Get-ConsoleHeight), 50) - 5)
            $top = [Math]::Max(0, [Math]::Min($top, $rows.Count - $height))
            $top = [Math]::Min($selected, [Math]::Max($top, $selected - $height + 1))
            $lines = @(
                [pscustomobject]@{ T = Fit "项目与会话   搜索  $query" $width; Fg = 'White'; Bg = $bg }
                [pscustomobject]@{ T = Fit '↑↓ 选择   ← 收起   → 展开   Enter 打开   / 中文搜索   Esc 返回' $width; Fg = 'DarkGray'; Bg = $bg }
                for ($i = $top; $i -lt $top + $height; $i++) {
                    $row = if ($i -lt $rows.Count) { $rows[$i] }
                    $line = if ($row) { Format-ProjectRow $row $width } else { '' }
                    $color = if (!$row.Child) { 'Cyan' } elseif ($row.Child.Status) { 'DarkGray' } else { 'Gray' }
                    $active = $row -and $i -eq $selected
                    [pscustomobject]@{
                        T = Pad-Display $line $width
                        Fg = if ($active) { 'Black' } else { $color }
                        Bg = if ($active) { 'Cyan' } else { $bg }
                    }
                }
                $hint = if ($notice) { $notice }
                    elseif (!$current) { '没有匹配结果' }
                    elseif ($current.Child.Status) { "$($current.Group.Name) · $($current.Child.Status) · 暂无可恢复的对话正文" }
                    elseif ($current.Child) { "$($current.Group.Name) · $($current.Child.Session.Project) · $($current.Child.Session.Count) 条提问" }
                    else { "$($current.Group.Name) · $($current.Count) 个会话" }
                [pscustomobject]@{ T = Fit $hint $width; Fg = 'Yellow'; Bg = $bg }
            )
            Draw-Frame $frame $lines
            $key = [Console]::ReadKey($true)
            $notice = ''
            $oldQuery = $query
            switch ($key.Key.ToString()) {
                'UpArrow' { $selected-- }
                'DownArrow' { $selected++ }
                'PageUp' { $selected -= $height }
                'PageDown' { $selected += $height }
                'Home' { $selected = 0 }
                'End' { $selected = $rows.Count - 1 }
                'LeftArrow' {
                    if ($current) {
                        while ($rows[$selected].Child) { $selected-- }
                        $expanded[$current.Index] = $false
                    }
                }
                'RightArrow' {
                    if ($current.Count -and !$current.Child) { $expanded[$current.Index] = $true }
                }
                'Enter' {
                    if ($current.Child.Session) { return $current.Child.Session }
                    if ($current -and !$current.Child -and $current.Count) { $expanded[$current.Index] = !$current.Open }
                    elseif ($current -and !$current.Child) { $notice = '这个项目暂时没有会话' }
                }
                'Escape' {
                    if (!$query) { return }
                    $query = ''
                }
                'Backspace' { if ($query) { $query = $query.Substring(0, $query.Length - 1) } }
                default {
                    if ($key.KeyChar -eq '/') {
                        [Console]::CursorVisible = $true
                        Write-Host ''
                        $query = [string](Read-Host '搜索项目或会话')
                        [Console]::CursorVisible = $false
                        [Console]::Clear()
                        $frame.Lines = $null
                    } elseif ([int]$key.KeyChar -ge 32) { $query += $key.KeyChar }
                }
            }
            if ($query -cne $oldQuery) {
                $selected = 0
                $expanded.Clear()
                if ($query) {
                    for ($i = 0; $i -lt $Groups.Count; $i++) { $expanded[$i] = $true }
                }
            }
        }
    } finally {
        [Console]::CursorVisible = $true
        [Console]::ForegroundColor = $fg
        [Console]::BackgroundColor = $bg
        [Console]::Clear()
    }
}

# ---------------- 主流程 ----------------

# 1) sessionId -> 文件路径
$projDirs = @{}
Get-ChildItem -LiteralPath $projectsDir -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $d = $_.FullName
    foreach ($f in Get-ChildItem -LiteralPath $d -Filter *.jsonl -File -ErrorAction SilentlyContinue) {
        $projDirs[$f.BaseName] = $f.FullName
    }
}

# 2) 读缓存
$cache = @{}
if (Test-Path -LiteralPath $cachePath) {
    try {
        $raw = [System.IO.File]::ReadAllText($cachePath, [System.Text.Encoding]::UTF8)
        if ($raw) {
            $obj = $raw | ConvertFrom-Json
            foreach ($p in $obj.PSObject.Properties) { $cache[$p.Name] = $p.Value }
        }
    } catch { $cache = @{} }
}

# 3) 全局输入历史: 每个会话的首句、最近一句、提问次数
$rows = @{}
if (Test-Path -LiteralPath $historyFile) {
    foreach ($line in [System.IO.File]::ReadLines($historyFile, [System.Text.Encoding]::UTF8)) {
        if (-not $line) { continue }
        try { $o = $line | ConvertFrom-Json } catch { continue }
        $sid = $o.sessionId
        if (-not $sid) { continue }
        if (-not $rows.ContainsKey($sid)) {
            $rows[$sid] = [pscustomobject]@{
                Project = $null; Count = 0
                FirstDisplay = $null; FirstTs = [double]::MaxValue
                LastDisplay = $null; LastRealTs = -1
                LastTs = -1
            }
        }
        $r = $rows[$sid]
        $ts = [double]$o.timestamp
        $proj = [string]$o.project
        if ($ts -ge $r.LastTs) {
            $r.LastTs = $ts
            if ($proj) { $r.Project = $proj }
        }
        $disp = [string]$o.display
        if ($disp) {
            $cp = CleanPrompt $disp
            if ($cp) {
                $r.Count++
                if ($ts -lt $r.FirstTs) { $r.FirstTs = $ts; $r.FirstDisplay = $cp }
                if ($ts -ge $r.LastRealTs) { $r.LastRealTs = $ts; $r.LastDisplay = $cp }
            }
        }
    }
}

# 4) 合并成会话列表
$allSessions = @()
$newCache = @{}
foreach ($sid in $projDirs.Keys) {
    $file = $projDirs[$sid]
    $prev = $null
    if ($cache.ContainsKey($sid)) { $prev = $cache[$sid] }
    $meta = Get-FileMeta $file $prev
    if (-not $meta) { continue }
    $newCache[$sid] = $meta

    $fi = Get-Item -LiteralPath $file -ErrorAction SilentlyContinue
    $last = if ($fi) { $fi.LastWriteTime } else { $null }
    $h = $null
    if ($rows.ContainsKey($sid)) { $h = $rows[$sid] }

    $project = $null; $histCount = 0; $firstText = $null; $recent = $null
    if ($h) {
        $project = $h.Project; $histCount = $h.Count
        $firstText = $h.FirstDisplay; $recent = $h.LastDisplay
    }
    if (-not $project) { $project = $meta.Cwd }
    if (-not $firstText) { $firstText = $meta.FirstText }
    $count = $histCount
    if ([int]$meta.Prompts -gt 0) { $count = [int]$meta.Prompts }
    $title = $meta.AiTitle
    if (-not $title) { $title = $firstText }
    if (-not $title) { $title = $recent }
    if (-not $title) { $title = '(无文字输入)' }

    $allSessions += [pscustomobject]@{
        Id      = $sid
        Project = $project
        Title   = $title
        First   = $firstText
        Recent  = $recent
        Count   = $count
        Last    = $last
        Start   = $meta.StartTs
        File    = $file
    }
}

# 目录兜底：优先取同目录其他会话已知的项目路径，其次按 projects 目录名反推（C--Users-x -> C:\Users\x）
$knownByDir = @{}
foreach ($s in $allSessions) {
    if ($s.Project) { $knownByDir[(Split-Path (Split-Path $s.File -Parent) -Leaf)] = $s.Project }
}
foreach ($s in $allSessions) {
    if ($s.Project) { continue }
    $dname = Split-Path (Split-Path $s.File -Parent) -Leaf
    $cand = $knownByDir[$dname]
    if (-not $cand) {
        $m = [regex]::Match($dname, '^([A-Za-z])--(.*)$')
        if ($m.Success) {
            $try = $m.Groups[1].Value + ':\' + ($m.Groups[2].Value -replace '-', '\')
            if (Test-Path -LiteralPath $try) { $cand = $try }
        }
    }
    if ($cand) { $s.Project = $cand } else { $s.Project = '?' }
}

try {
    $json = $newCache | ConvertTo-Json -Depth 4 -Compress
    [System.IO.File]::WriteAllText($cachePath, $json, (New-Object System.Text.UTF8Encoding($false)))
} catch {}
$allSessions = @($allSessions | Sort-Object Last -Descending)

function Open-Session($target) {
    if (-not $target) { return }
    if (-not $target.Project -or $target.Project -eq '?' -or -not (Test-Path -LiteralPath $target.Project)) {
        Write-Host "会话所在目录不存在: $($target.Project)" -ForegroundColor Red
        return
    }
    Write-Host "目录: $($target.Project)" -ForegroundColor Cyan
    Write-Host "会话: $($target.Id)  $($target.Title)" -ForegroundColor Cyan
    if ($DryRun) { Write-Host '[DryRun] Set-Location + claude --resume' -ForegroundColor DarkGray; return }
    Set-Location -LiteralPath $target.Project
    & claude --resume $target.Id
}

# Synced projects use desktop project IDs, independent of the resume directory.
$catalogPath = Join-Path $root 'codex-projects.json'
$onlyCodex = ($Codex -and !$Search) -or ($Search -eq 'Codex' -and !$Content)
if ($ProjectTree -and !$Flat -and !$Gui -and !$First -and !$Open -and !$Content -and (!$Search -or $onlyCodex)) {
    if (Test-Path -LiteralPath $catalogPath) {
        $catalog = @(Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json)
        $groups = @(Get-ChatProjects $allSessions $catalog $onlyCodex)
        $interactive = (Test-Interactive) -and !$DryRun
        $choice = Show-ChatProjects $groups $interactive
        if ($choice) { Open-Session $choice }
        return
    } elseif ($onlyCodex) {
        Write-Host '请先在 Claude Code 执行 /codex-sync 建立项目索引。' -ForegroundColor Yellow
        return
    }
}
# 5) chat 3 —— 按编号直接打开
if ($Search -and ($Search -match '^\d{1,3}$') -and -not $Open -and -not $Content) {
    $n = [int]$Search
    $list = $allSessions
    if (-not $All -and $list.Count -gt $Limit) { $list = @($list | Select-Object -First $Limit) }
    if ($n -lt 1 -or $n -gt $list.Count) {
        Write-Host "编号超出范围（当前列表 1..$($list.Count)）；想看全部用 chat -All" -ForegroundColor Yellow
        return
    }
    Open-Session $list[$n - 1]
    return
}

# 6) 过滤
$sessions = $allSessions
if ($Search) {
    $sessions = @($allSessions | Where-Object { Test-Match $_ $Search })
    if ($Content) {
        $have = @{}
        foreach ($s in $sessions) { $have[$s.Id] = $true }
        foreach ($s in $allSessions) {
            if ($have.ContainsKey($s.Id)) { continue }
            if (Test-ContentHit $s.File $Search) {
                $sessions += $s
                $have[$s.Id] = $true
            }
        }
    }
}
if ($Codex -and (Test-Path -LiteralPath $catalogPath)) {
    $codexIds = @{}
    foreach ($group in (Get-Content -LiteralPath $catalogPath -Raw -Encoding UTF8 | ConvertFrom-Json)) {
        foreach ($item in $group.items) { if ($item.sid) { $codexIds[$item.sid] = $true } }
    }
    $sessions = @($sessions | Where-Object { $codexIds.ContainsKey($_.Id) })
}
$sessions = @($sessions | Sort-Object Last -Descending)

if (-not $sessions -or $sessions.Count -eq 0) {
    Write-Host '没有找到匹配的会话。' -ForegroundColor Yellow
    return
}

# 7) 直接打开
$target = $null
if ($Open) {
    $cands = @($sessions | Where-Object { $_.Id.StartsWith($Open) })
    if ($cands.Count -eq 0) { Write-Host "没有以 $Open 开头的会话。" -ForegroundColor Yellow; return }
    if ($cands.Count -gt 1) {
        Write-Host "前缀 $Open 有多个会话，请写长一点：" -ForegroundColor Yellow
        $cands | ForEach-Object { "  $($_.Id)  $($_.Project)" }
        return
    }
    $target = $cands[0]
}
elseif ($First) {
    $target = $sessions[0]
}
if ($target) {
    Open-Session $target
    return
}

$limitCount = $sessions.Count
if (-not $All -and $limitCount -gt $Limit) { $limitCount = $Limit }

# 8) 表格窗口选择
if ($Gui) {
    $items = @()
    for ($i = 0; $i -lt $limitCount; $i++) {
        $s = $sessions[$i]
        $items += [pscustomobject][ordered]@{
            序号     = $i + 1
            标题     = $s.Title
            首句     = $s.First
            最近一句 = $s.Recent
            目录     = $s.Project
            最后活动 = if ($s.Last) { $s.Last.ToString('yyyy-MM-dd HH:mm') } else { '' }
            起始时间 = $s.Start
            提问数   = $s.Count
            会话ID   = $s.Id
        }
    }
    $pick = $items | Out-GridView -Title '选择要恢复的 Claude 会话（选中后点确定 / 双击）' -OutputMode Single
    if ($pick) { Open-Session $sessions[([int]$pick.序号 - 1)] }
    return
}

# 9) 交互选择器 / 纯列表
if ((Test-Interactive) -and (-not $DryRun)) {
    $pick = Start-Picker $sessions $limitCount
    if ($pick) { Open-Session $pick }
    return
}

$dirCount = @($sessions | ForEach-Object { $_.Project } | Sort-Object -Unique).Count
Write-Host ("共 {0} 个会话，{1} 个目录（显示前 {2} 个）" -f $sessions.Count, $dirCount, $limitCount) -ForegroundColor DarkGray
Write-List $sessions $limitCount
Write-Host ''
Write-Host '提示: chat 3 直接开第3个 | chat 关键词 | chat -All | chat -Gui | chat -Open <ID前缀>' -ForegroundColor DarkGray
