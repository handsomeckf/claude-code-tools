# claude-code-tools

一些给 [Claude Code](https://claude.com/claude-code) 用的 Windows 小工具：

| 功能 | 命令 | 说明 |
| --- | --- | --- |
| **chat** | `chat` | 跨目录查找 / 恢复 Claude Code 会话（带交互式选择器，支持关键词、中文搜索、表格窗口） |
| **forkwin** | `/forkwin` | 把当前对话 fork 到新的终端窗口（上下文相同、独立继续，原对话不受影响） |
| **完成通知** | 自动 | Claude 完成回答时显示桌面卡片，点击返回对应的终端窗口 |

> 仅支持 Windows（依赖 PowerShell、Windows Terminal、Git Bash）。已在 Windows 11 + Windows PowerShell 5.1 / PowerShell 7 下测试。

## 安装

```powershell
git clone https://github.com/handsomeckf/claude-code-tools.git
cd claude-code-tools
.\install.ps1
```

`install.ps1` 会：

1. 把 `tools/` 复制到 `%USERPROFILE%\.claude\tools\`，`commands/` 复制到 `%USERPROFILE%\.claude\commands\`
2. 在你的 PowerShell 配置（`$PROFILE`）里加上 `chat` 和 `chatx` 函数，并安装 `ClaudeChatX` 自动加载模块
3. 往 `%USERPROFILE%\.claude\settings.json` 里加入 `Stop` 钩子（原文件会备份为 `settings.json.bak`）

安装完成后**重开一个 PowerShell 窗口**，`chat` 即可使用；**重启 Claude Code**，`/forkwin` 即可使用。

> 如果提示脚本被禁止运行，先执行：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

## 使用

### /codex-sync：同步本机 Codex 项目

需要 Python 3.9+ 和 Git Bash。安装后在 Claude Code 里运行 /codex-sync，更新项目目录和已完成的本地对话。同步会跳过子代理，保留 Claude 中的续聊。如果 Codex 又有新内容，已续聊的记录会保留，新版本另存。

在 PowerShell 输入 chatx，用 ↑↓ 选择，→ 展开，← 收起，Enter 打开。按 / 输入中文搜索项目或标题。项目下优先显示可恢复的会话。“仅索引”表示本机缺少对话正文。同步只读取本机数据。

### chat：跨目录找会话

```powershell
chat                  # 按最近使用时间列出会话
chatx                 # 展开项目树，查看 Codex 项目和其他 Claude 会话
chatx Codex           # 只看 Codex 项目树
chat 3                # 直接打开列表里的第 3 个
chat 关键词            # 先按关键词筛选（标题/首句/最近一句/目录/ID），再进选择器
chat 关键词 -Content   # 连会话正文一起搜索（较慢）
chat -All             # 显示全部（默认最多 25 条）
chat -Gui             # 弹出表格窗口用鼠标选
chat -Open <会话ID前缀> # 直接恢复指定会话
chat 关键词 -First     # 恢复最新的匹配会话
chat ... -DryRun      # 只显示将要执行的命令，不真正打开
```

底层读的是 `%USERPROFILE%\.claude\history.jsonl` 和 `projects\` 下的会话文件，打开时等价于 `cd <项目目录> && claude --resume <会话ID>`。

### forkwin：把当前对话 fork 到新窗口

在 Claude Code 里输入：

```
/forkwin
```

会通过 `wt -w new` 打开一个新的 Windows Terminal 窗口，执行 `claude --resume <当前会话ID> --fork-session`。
新窗口里是当前对话的副本（上下文相同），两边之后互不影响。

要求：

- 已安装 **Windows Terminal**（`wt` 在 PATH 中）
- 已安装 **Git Bash**（`bash` / `cygpath` 可用）
- `claude` 命令在 PATH 中
- 在 Claude Code 会话内运行（依赖环境变量 `CLAUDE_CODE_SESSION_ID`）

### 完成通知

安装器在 `~/.claude/settings.json` 里加入了 `Stop` 钩子，Claude 结束回答时自动执行 `notify-done.ps1`：

- 记录当前 Claude 会话所在的终端进程和启动时间。
- 通过 Windows PowerShell 和 WPF 在桌面右下角显示卡片，30 秒后自动关闭。
- 点击卡片返回对应的 Windows Terminal 窗口，点击右上角的 × 可直接关闭。

手动配置的话，`settings.json` 片段如下（路径按实际改）：

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "powershell.exe -NoProfile -ExecutionPolicy Bypass -File \"C:/Users/<你>/.claude/tools/notify-done.ps1\"",
            "timeout": 15
          }
        ]
      }
    ]
  }
}
```

> 终端进程已退出时，点击卡片会直接关闭。

## 手动安装（不跑 install.ps1）

```powershell
# 1. 复制脚本
Copy-Item tools\*    "$env:USERPROFILE\.claude\tools\"    -Force
Copy-Item commands\* "$env:USERPROFILE\.claude\commands\" -Force

# 2. 在 $PROFILE 里加上：
#    function chat { & (Join-Path $env:USERPROFILE '.claude\tools\chat.ps1') @args }

#    function chatx { & (Join-Path $env:USERPROFILE '.claude\tools\chat.ps1') -ProjectTree @args }

# 3. 把上面的 Stop 钩子 JSON 片段合并进 ~/.claude/settings.json
```

## 卸载

1. 仅旧版用户需删除旧版注册的 `HKCU\Software\Classes\claude-focus`。
2. 从 `$PROFILE` 里删掉 `function chat ...` 和 `function chatx ...` 两行，移除配置文件同目录下的 `Modules/ClaudeChatX/ClaudeChatX.psm1`
3. 从 `~/.claude/settings.json` 里删掉 `notify-done.ps1` 对应的 Stop 钩子
4. 删除 `~/.claude/tools/` 下的 `chat.ps1`、`forkwin.sh`、`notify-done.ps1`、`focus-terminal.ps1`、`terminal-util.ps1`、`focus-protocol.vbs` 以及 `codex-sync.py`，删除 `~/.claude/commands/` 下的 `forkwin.md` 和 `codex-sync.md`

## 目录结构

```
claude-code-tools/
├── install.ps1              # 一键安装
├── commands/
│   ├── codex-sync.md        # 同步本机 Codex 会话
│   └── forkwin.md           # /forkwin 斜杠命令（Claude Code 会自动加载 ~/.claude/commands/）
└── tools/
    ├── codex-sync.py        # 导入对话与项目索引
    ├── chat.ps1             # 会话查找/恢复（PowerShell）
    ├── forkwin.sh           # 新窗口 fork 会话（Git Bash）
    ├── notify-done.ps1      # Stop 钩子：弹通知
    ├── focus-terminal.ps1   # 兼容旧版的聚焦脚本
    └── terminal-util.ps1    # 定位终端进程和聚焦窗口
```

## License

MIT
