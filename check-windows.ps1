# Does afk-ci put anything on the screen? Starts it the way logon does and the way `resume` does, with a stand-in
# for GitHub's runner that does what a job does (starts pwsh, cmd and, if it is there, node), and lists every window
# that shows up meanwhile, and every new tab in Windows Terminal (it can open a new console as a tab in a window you
# already have, which takes the screen without any new window). Nothing is registered with GitHub. Takes about a minute; open no windows while it runs.
# Then it cancels a step the way GitHub's runner does (lets go of its console) and starts another, with keep-console on.
#   pwsh -File check-windows.ps1 [-Control]     -Control: also cancels without keep-console, which must show a window or tab
param([string]$Temp = $env:TEMP, [switch]$Control)
$ErrorActionPreference = 'Stop'
$box = Join-Path $Temp "afk-ci-windows-$PID"
if ($box -match '\s') { throw "Pass -Temp a folder without spaces: $box" }

Add-Type -TypeDefinition @'
using System; using System.Collections.Generic; using System.Runtime.InteropServices; using System.Text; using System.Threading;
public static class AfkWindows {
  delegate bool Each(IntPtr h, IntPtr l);
  [DllImport("user32.dll")] static extern bool EnumWindows(Each e, IntPtr l);
  [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
  [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
  [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetClassName(IntPtr h, StringBuilder s, int n);
  [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern int GetWindowText(IntPtr h, StringBuilder s, int n);
  static HashSet<IntPtr> known; static List<string> seen; static volatile bool on; static Thread t;
  static bool IsConsole(IntPtr h) { var c = new StringBuilder(200); GetClassName(h, c, 200); var s = c.ToString(); return s == "ConsoleWindowClass" || s == "CASCADIA_HOSTING_WINDOW_CLASS"; }
  static List<IntPtr> Now() { var l = new List<IntPtr>(); EnumWindows((h, x) => { if (IsWindowVisible(h) && IsConsole(h)) l.Add(h); return true; }, IntPtr.Zero); return l; }
  [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
  // Windows Terminal runs one OpenConsole.exe for each console it is handed
  static List<int> Tabs() { var l = new List<int>(); foreach (var p in System.Diagnostics.Process.GetProcessesByName("OpenConsole")) { l.Add(p.Id); p.Dispose(); } return l; }
  static string Name(IntPtr h) { var s = new StringBuilder(200); GetWindowText(h, s, 200); uint p; GetWindowThreadProcessId(h, out p); return s + " (process " + p + ")"; }
  public static void Start() {
    known = new HashSet<IntPtr>(Now()); var tabs = new HashSet<int>(Tabs()); seen = new List<string>(); on = true;
    t = new Thread(() => { while (on) { foreach (var h in Now()) if (known.Add(h)) { Thread.Sleep(5); seen.Add((IsIconic(h) ? "taskbar" : "on screen") + (GetForegroundWindow() == h ? ", took the keyboard" : "") + ": " + Name(h)); } foreach (var id in Tabs()) if (tabs.Add(id)) seen.Add("a tab in Windows Terminal (process " + id + ")"); Thread.Sleep(5); } });
    t.IsBackground = true; t.Start();
  }
  public static string[] Stop() { on = false; t.Join(); return seen.ToArray(); }
}
'@

$failed = 0
New-Item -ItemType Directory -Force (Join-Path $box 'runner') | Out-Null
try {
  Copy-Item (Join-Path $PSScriptRoot 'afk-ci.ps1'), (Join-Path $PSScriptRoot 'keep-console.cs') $box
  # the stand-in: its last line writes a file, so a run that never got there can't pass
  $node = if (Get-Command node -ErrorAction SilentlyContinue) { "node -e `"require('child_process').spawnSync('cmd',['/c','ver'])`"" } else { 'rem no node' }
  @('@echo off', 'powershell -NoProfile -Command "cmd /c ver; Start-Sleep 1"', $node, 'echo done > "%~dp0done.txt"') | Set-Content (Join-Path $box 'runner\run.cmd')
  $script = Join-Path $box 'afk-ci.ps1'
  $done = Join-Path $box 'runner\done.txt'

  function Test-Quiet([string]$name, [scriptblock]$do) {
    Remove-Item $done -ErrorAction SilentlyContinue
    [AfkWindows]::Start()
    & $do
    for ($i = 0; $i -lt 60 -and -not (Test-Path $done); $i++) { Start-Sleep -Milliseconds 500 }
    Start-Sleep 1
    $seen = [AfkWindows]::Stop()
    if (-not (Test-Path $done)) { "FAIL ${name}: the stand-in runner never ran"; $script:failed++ }
    elseif ($seen.Count) { "FAIL ${name}: $($seen.Count) window(s) or tab(s)"; $seen | ForEach-Object { "       $_" }; $script:failed++ }
    else { "ok   ${name}: no window, no tab" }
  }

  $ast = [System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$null)
  $fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'New-StartLink' }, $true)
  Invoke-Expression $fn.Extent.Text
  $link = Join-Path $box 'logon.lnk'
  New-StartLink $link $script $(if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' })
  Test-Quiet 'logon' { (New-Object -ComObject Shell.Application).ShellExecute($link) }
  Start-Sleep 1
  Test-Quiet 'resume' { & (Get-Process -Id $PID).Path -NoProfile -ExecutionPolicy Bypass -File $script start | Out-Null }

  # the stand-in for the job's process: three cancels, each followed by a step 20 ms later (GitHub's runner does more in between)
  @'
param([string]$Dll, [string]$Done)
Add-Type -Namespace K -Name N -MemberDefinition '[DllImport("kernel32.dll")] public static extern bool FreeConsole();'
if ($Dll) { Add-Type -Path $Dll; [StartupHook]::Keep() }
$i = [Diagnostics.ProcessStartInfo]::new("$env:SystemRoot\System32\cmd.exe", '/c ping -n 2 127.0.0.1')
$i.UseShellExecute = $false; $i.RedirectStandardOutput = $true
Start-Sleep 2
foreach ($n in 1..3) { [K.N]::FreeConsole() | Out-Null; [Threading.Thread]::Sleep(20); $p = [Diagnostics.Process]::Start($i); $p.StandardOutput.ReadToEnd() | Out-Null; $p.WaitForExit() }
Set-Content $Done 'done'
'@ | Set-Content (Join-Path $box 'cancel.ps1')
  $cancel = { param($dll) Start-Process (Get-Process -Id $PID).Path -WindowStyle Hidden -Wait -ArgumentList "-NoProfile -ExecutionPolicy Bypass -File $box\cancel.ps1 -Done $done $(if ($dll) { "-Dll $dll" })" }
  Test-Quiet 'cancel' { & $cancel (Join-Path $box 'keep-console.dll') }
  if ($Control) {
    $before = $failed
    $out = Test-Quiet 'control' { & $cancel }
    if ($failed -gt $before -and $out -match 'window\(s\)') { $failed = $before; 'ok   control: without keep-console the same cancel does show'; $out | Select-Object -Skip 1 }
    else { 'FAIL control: nothing showed without keep-console, so the cancel check proves nothing here'; $failed++ }
  }
}
finally {
  Start-Sleep 1
  Remove-Item -Recurse -Force $box -ErrorAction SilentlyContinue
}
if ($failed) { exit 1 }
