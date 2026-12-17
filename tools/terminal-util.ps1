# Shared helpers for locating and focusing the terminal window running Claude Code.
# Pure logic, ASCII only (safe to load without BOM).

Add-Type @'
using System;
using System.Runtime.InteropServices;
public class TermUtil {
  public delegate bool EnumProc(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] public static extern bool EnumWindows(EnumProc cb, IntPtr l);
  [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  [DllImport("user32.dll")] public static extern IntPtr GetWindow(IntPtr h, uint cmd);
  [DllImport("user32.dll")] public static extern int GetClassName(IntPtr h, System.Text.StringBuilder s, int n);
  [DllImport("user32.dll")] public static extern bool IsWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int n);
  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
  [DllImport("user32.dll")] public static extern void keybd_event(byte vk, byte scan, uint flags, IntPtr extra);
}
'@

function Get-ParentPid([int]$ChildPid) {
  $ci = Get-CimInstance Win32_Process -Filter "ProcessId=$ChildPid" -ErrorAction SilentlyContinue
  if ($ci) { return [int]$ci.ParentProcessId }
  return 0
}

function Find-Ancestor([int]$StartPid, [string]$Pattern, [int]$MaxDepth = 16) {
  $p = Get-Process -Id $StartPid -ErrorAction SilentlyContinue
  for ($i = 0; $i -lt $MaxDepth -and $p; $i++) {
    if ($p.ProcessName -match $Pattern) { return $p }
    $parentId = Get-ParentPid $p.Id
    if (-not $parentId -or $parentId -eq 0) { break }
    $p = Get-Process -Id $parentId -ErrorAction SilentlyContinue
  }
  return $null
}

# The shell process (powershell/pwsh/cmd/...) that directly launched Claude Code.
function Get-ClaudeShellProcess {
  $claude = Find-Ancestor $PID '^(claude|node)$'
  if (-not $claude) { return $null }
  $shellPid = Get-ParentPid $claude.Id
  if (-not $shellPid) { return $null }
  $shell = Get-Process -Id $shellPid -ErrorAction SilentlyContinue
  if ($shell -and $shell.ProcessName -match '^(powershell|pwsh|cmd|bash|sh|zsh|fish|WindowsTerminal|conhost|OpenConsole)$') {
    return $shell
  }
  return $null
}

# Given a shell PID, return the Windows Terminal tab HWND (owner of its PseudoConsoleWindow).
function Get-TabHwnd([int]$ShellPid) {
  $script:termTargetPid = $ShellPid
  $script:termResult = [IntPtr]::Zero
  [TermUtil]::EnumWindows({ param($h,$l)
    [uint32]$wp = 0
    [TermUtil]::GetWindowThreadProcessId($h, [ref]$wp) | Out-Null
    if ($wp -eq $script:termTargetPid) {
      $cb = New-Object System.Text.StringBuilder 256
      [TermUtil]::GetClassName($h, $cb, 256) | Out-Null
      if ($cb.ToString() -eq 'PseudoConsoleWindow') {
        $owner = [TermUtil]::GetWindow($h, 4)  # GW_OWNER
        if ($owner -ne [IntPtr]::Zero) { $script:termResult = $owner }
      }
    }
    return $true
  }, [IntPtr]::Zero) | Out-Null
  return $script:termResult
}

function Test-Hwnd([IntPtr]$h) {
  return ($h -ne [IntPtr]::Zero) -and [TermUtil]::IsWindow($h)
}

function Focus-Hwnd([IntPtr]$h) {
  if (-not (Test-Hwnd $h)) { return $false }
  [TermUtil]::ShowWindow($h, 9) | Out-Null   # SW_RESTORE
  [TermUtil]::SetForegroundWindow($h) | Out-Null
  # release the Alt key to clear Windows' foreground-lock, then retry
  [TermUtil]::keybd_event(0x12, 0, 0, [IntPtr]::Zero)
  [TermUtil]::keybd_event(0x12, 0, 2, [IntPtr]::Zero)
  [TermUtil]::SetForegroundWindow($h) | Out-Null
  return $true
}
