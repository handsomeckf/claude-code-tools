# claude-code-tools

一些给 [Claude Code](https://claude.com/claude-code) 用的 Windows 小工具：

| 功能 | 命令 | 说明 |
| --- | --- | --- |
| **chat** | `chat` | 跨目录查找 / 恢复 Claude Code 会话（带交互式选择器，支持关键词、中文搜索、表格窗口） |
| **forkwin** | `/forkwin` | 把当前对话 fork 到新的终端窗口（上下文相同、独立继续，原对话不受影响） |
| **完成通知** | 自动 | Claude 任务结束时弹出 Windows Toast 通知，点击通知直接跳回对应的终端标签页 |

> 仅支持 Windows（依赖 PowerShell、Windows Terminal、Git Bash）。已在 Windows 11 + Windows PowerShell 5.1 / PowerShell 7 下测试。

## 安装

```powershell
git clone https://github.com/handsomeckf/claude-code-tools.git
cd claude-code-tools
.\install.ps1
```

`install.ps1` 会：

1. 把 `tools/` 复制到 `%USERPROFILE%\.claude\tools\`，`commands/` 复制到 `%USERPROFILE%\.claude\commands\`
2. 注册 `claude-focus://` 协议（点击通知后跳回终端的动作）
3. 在你的 PowerShell 配置（`$PROFILE`）里加上 `chat` 函数
4. 往 `%USERPROFILE%\.claude\settings.json` 里加入 `Stop` 钩子（原文件会备份为 `settings.json.bak`）
5. 检查并安装 `BurntToast` 模块（弹出通知用；失败的话手动执行 `Install-Module BurntToast -Scope CurrentUser -Force`）

安装完成后**重开一个 PowerShell 窗口**，`chat` 即可使用；**重启 Claude Code**，`/forkwin` 即可使用。

> 如果提示脚本被禁止运行，先执行：`Set-ExecutionPolicy -Scope CurrentUser RemoteSigned`

## 使用

### chat：跨目录找会话

```powershell
chat                  # 列出最近会话并进入选择器（↑↓ 选择 / 直接打字筛选 / Esc 退出 / Enter 打开）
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

- 找到运行当前 Claude 会话的 Windows Terminal 标签页
- 用 `BurntToast` 弹出通知
- **点击通知**通过 `claude-focus://` 协议触发：由 `wscript.exe` 静默运行 `focus-protocol.vbs` → `focus-terminal.ps1`，把对应标签页带到前台（不会弹出多余的窗口）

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

> 提示：如果同时有多个会话，通知只聚焦“触发这条通知的那个会话”的终端页。

## 手动安装（不跑 install.ps1）

```powershell
# 1. 复制脚本
Copy-Item tools\*    "$env:USERPROFILE\.claude\tools\"    -Force
Copy-Item commands\* "$env:USERPROFILE\.claude\commands\" -Force

# 2. 注册 claude-focus:// 协议（点击通知跳回终端）：
#    在 HKCU\Software\Classes\claude-focus 下建键，默认值 "URL:claude-focus Protocol"，
#    加空字符串值 "URL Protocol"；再建 \shell\open\command，默认值：
#    wscript.exe "<tools路径>\focus-protocol.vbs" "%1"

# 3. 在 $PROFILE 里加上：
#    function chat { & (Join-Path $env:USERPROFILE '.claude\tools\chat.ps1') @args }

# 4. 把上面的 Stop 钩子 JSON 片段合并进 ~/.claude/settings.json
```

## 卸载

1. 删除注册表 `HKCU\Software\Classes\claude-focus`
2. 从 `$PROFILE` 里删掉 `function chat ...` 那一行
3. 从 `~/.claude/settings.json` 里删掉 `notify-done.ps1` 对应的 Stop 钩子
4. 删除 `~/.claude/tools/` 下的 `chat.ps1`、`forkwin.sh`、`notify-done.ps1`、`focus-terminal.ps1`、`terminal-util.ps1`、`focus-protocol.vbs` 以及 `~/.claude/commands/forkwin.md`

## 目录结构

```
claude-code-tools/
├── install.ps1              # 一键安装
├── commands/
│   └── forkwin.md           # /forkwin 斜杠命令（Claude Code 会自动加载 ~/.claude/commands/）
└── tools/
    ├── chat.ps1             # 会话查找/恢复（PowerShell）
    ├── forkwin.sh           # 新窗口 fork 会话（Git Bash）
    ├── notify-done.ps1      # Stop 钩子：弹通知
    ├── focus-protocol.vbs   # claude-focus:// 协议处理器：静默拉起 focus-terminal
    ├── focus-terminal.ps1   # 点击通知后聚焦对应终端标签页
    └── terminal-util.ps1    # 窗口/进程工具函数（被 focus-terminal 共用）
```

## License

MIT
