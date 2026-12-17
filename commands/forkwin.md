---
description: 把当前对话 fork 到新的终端窗口（上下文相同、独立继续）
allowed-tools: Bash(bash:*)
---

用 Bash 工具执行下面这条命令，只执行一次：

```
bash ~/.claude/tools/forkwin.sh
```

执行成功后，用一句话告诉用户：

- 新终端窗口正在打开，里面是当前对话的 fork，上下文相同；
- 原对话保持不变，两边之后互不影响；
- 如果新窗口弹出“是否信任此文件夹”的提示，确认一下即可。
