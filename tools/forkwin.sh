#!/usr/bin/env bash
# forkwin.sh — 打开一个新的终端窗口，里面是当前 Claude Code 对话的 fork。
# 新会话与当前对话上下文相同，但独立继续，互不影响。
set -euo pipefail

sid="${CLAUDE_CODE_SESSION_ID:-}"
if [ -z "$sid" ]; then
  echo "forkwin: CLAUDE_CODE_SESSION_ID 未设置，请在 Claude Code 会话内运行 /forkwin。" >&2
  exit 1
fi

claude_bin="$(command -v claude || command -v claude.exe || command -v claude.cmd || true)"
if [ -z "$claude_bin" ]; then
  echo "forkwin: 在 PATH 中找不到 claude 可执行文件。" >&2
  exit 1
fi

# Windows Terminal 需要 Windows 风格的 bash 路径，且显式指定 Git Bash 最稳。
bash_win="$(cygpath -w "$(command -v bash)")"
workdir="$PWD"

# 新窗口：cd 到同一目录，resume 当前会话并 fork 成新的 session id。
wt -w new "$bash_win" -lc "cd '$workdir' && exec '$claude_bin' --resume '$sid' --fork-session"
