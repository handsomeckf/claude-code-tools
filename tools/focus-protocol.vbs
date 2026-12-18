' focus-protocol.vbs — protocol handler for claude-focus://<tabHex>/<shellPid>
' Invoked by wscript.exe via the registered claude-focus:// URI protocol.
' wscript.exe is a GUI-subsystem host (no console window), and the target
' process is launched with window style 0 (hidden), so no window ever flashes.
Option Explicit

Dim uri, rest, parts, tabHex, shellPid
Dim toolsDir, ps1, cmd, sh, fso

uri = ""
If WScript.Arguments.Count > 0 Then uri = WScript.Arguments(0)

tabHex = "0x0"
shellPid = "0"

' Expect: claude-focus://<tabHex>/<shellPid>
If InStr(1, uri, "claude-focus://", vbTextCompare) = 1 Then
    rest = Mid(uri, Len("claude-focus://") + 1)
    parts = Split(rest, "/")
    If UBound(parts) >= 1 Then
        If Len(parts(0)) > 0 Then tabHex = parts(0)
        If Len(parts(1)) > 0 Then shellPid = parts(1)
    End If
End If

Set fso = CreateObject("Scripting.FileSystemObject")
toolsDir = fso.GetParentFolderName(WScript.ScriptFullName)
ps1 = toolsDir & "\focus-terminal.ps1"

' powershell.exe is always present on Windows and the focus logic runs fine under 5.1.
cmd = "powershell.exe -NoProfile -ExecutionPolicy Bypass -File """ & ps1 & """ -Tab " & tabHex & " -ShellPid " & shellPid

Set sh = CreateObject("WScript.Shell")
sh.Run cmd, 0, False   ' 0 = SW_HIDE, False = do not wait
