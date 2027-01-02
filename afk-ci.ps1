# afk-ci: your laptop is your CI. It runs while you're away.
#
# A GitHub Actions runner on your own Windows machine that works at full speed
# once you've been away from the keyboard a few minutes, and at low priority
# while you work. Commands (type `afk-ci <command>`):
#   status   (or nothing) on or off, speed and why, the job running now, what waits, the last result
#   auto     full speed once you've been away, low while you're at the keyboard (the default)
#   low      low priority until told otherwise: your work always comes first
#   full     full speed until told otherwise
#   pause    stop safely: waits for a running job to finish
#   stop     stop at once: the running job fails
#   resume   start again, in auto
#   setup    first time: afk-ci setup <owner/repo> [-Away 5] [-Labels a,b] [-NoStartup]
#   remove   unregister the runner and undo setup (keeps this folder)
#   help     this list
# While it is off, GitHub keeps new jobs queued for up to 24 hours, and the runner takes them when it starts again.
param(
  [Parameter(Position = 0)][string]$Do = 'status',
  [Parameter(Position = 1)][string]$Repo,
  [int]$Away = 5,
  [string[]]$Labels = @(),
  [switch]$NoStartup,
  [switch]$AllowPublic
)
$ErrorActionPreference = 'Stop'
$Do = $Do.ToLower()
if ($Do -eq 'resume') { $Do = 'start' }

$home_ = $PSScriptRoot                      # everything lives in this one folder
$runner = Join-Path $home_ 'runner'         # GitHub's runner program, downloaded by setup
$work = Join-Path $runner '_work'           # where jobs check out and build
$configFile = Join-Path $home_ 'afk-ci.json'
$modeFile = Join-Path $home_ 'mode.txt'
$logFile = Join-Path $home_ 'runner.log'
$startupFile = Join-Path ([Environment]::GetFolderPath('Startup')) ("afk-ci-" + (Split-Path $home_ -Leaf) + '.lnk')
$oldStartupFile = [IO.Path]::ChangeExtension($startupFile, '.cmd')   # 0.1.0's, which opened a window at logon
$keepSource = Join-Path $home_ 'keep-console.cs'   # keeps a cancelled job off the screen; why is in the file
$keepDll = Join-Path $home_ 'keep-console.dll'
$shell = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }

function Get-Config { if (Test-Path $configFile) { Get-Content $configFile -Raw | ConvertFrom-Json } else { $null } }
function Get-Mode { if (Test-Path $modeFile) { (Get-Content $modeFile -Raw).Trim() } else { 'auto' } }
function Set-Mode([string]$m) { Set-Content -Path $modeFile -Value $m -NoNewline }
function Test-Under([string]$path, [string]$folder) { $path -and (($path -replace '\\', '/') -like (($folder -replace '\\', '/') + '/*')) }

# ── the processes ──────────────────────────────────────────────────────────
function Get-Listener { @(Get-CimInstance Win32_Process -Filter "Name='Runner.Listener.exe'" | Where-Object { Test-Under $_.ExecutablePath $runner }) }
function Get-Worker { @(Get-CimInstance Win32_Process -Filter "Name='Runner.Worker.exe'" | Where-Object { Test-Under $_.ExecutablePath $runner }) }
function Get-Watcher {
  $me = ($PSCommandPath -replace '\\', '/')
  @(Get-CimInstance Win32_Process | Where-Object { ($_.Name -in @('pwsh.exe', 'powershell.exe')) -and $_.CommandLine -and (($_.CommandLine -replace '\\', '/') -like "*$me*watch*") })
}
function Get-Tree {
  # the runner and everything a job starts below it: the worker, node, compilers, test databases.
  # Also anything running from the jobs' work folder whose parent has already gone (some test databases outlive their parent).
  $all = @(Get-CimInstance Win32_Process)
  $ids = [System.Collections.Generic.List[int]]::new()
  Get-Listener | ForEach-Object { $ids.Add([int]$_.ProcessId) }
  for ($i = 0; $i -lt $ids.Count; $i++) {
    $all | Where-Object { $_.ParentProcessId -eq $ids[$i] } | ForEach-Object { if (-not $ids.Contains([int]$_.ProcessId)) { $ids.Add([int]$_.ProcessId) } }
  }
  $all | Where-Object { (Test-Under $_.ExecutablePath $work) -or ($_.CommandLine -and ($_.CommandLine -replace '\\', '/') -like ('*' + ($work -replace '\\', '/') + '/*')) } |
    ForEach-Object { if (-not $ids.Contains([int]$_.ProcessId)) { $ids.Add([int]$_.ProcessId) } }
  $ids
}
function Set-Speed([string]$class) {
  $n = 0
  foreach ($id in Get-Tree) {
    try { $p = Get-Process -Id $id -ErrorAction Stop; if ($p.PriorityClass -ne $class) { $p.PriorityClass = $class }; $n++ } catch {}
  }
  $n
}
function Get-Speed {
  $l = Get-Listener
  if (-not $l) { return $null }
  if ((Get-Process -Id $l[0].ProcessId).PriorityClass -eq 'BelowNormal') { 'low' } else { 'full' }
}

# ── are you at the keyboard? ───────────────────────────────────────────────
function Get-IdleSeconds {
  if (-not ('AfkCi.Input' -as [type])) {
    Add-Type -Namespace AfkCi -Name Input -MemberDefinition @'
[StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
[DllImport("user32.dll")] static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
[DllImport("kernel32.dll")] static extern uint GetTickCount();
public static uint Seconds() {
  var i = new LASTINPUTINFO(); i.cbSize = (uint)Marshal.SizeOf(i); GetLastInputInfo(ref i);
  // the same clock GetLastInputInfo uses; an input stamped a moment after the read would wrap round to ~49 days, so it counts as now
  uint ms = GetTickCount() - i.dwTime;
  return ms > 0x7FFFFFFF ? 0 : ms / 1000;
}
'@
  }
  [AfkCi.Input]::Seconds()
}
function Get-AwaySeconds { $c = Get-Config; if ($c -and $c.awayMinutes) { 60 * [int]$c.awayMinutes } else { 300 } }
function Get-Wanted {
  switch (Get-Mode) {
    'low' { 'BelowNormal' }
    'full' { 'Normal' }
    default { if ((Get-IdleSeconds) -ge (Get-AwaySeconds)) { 'Normal' } else { 'BelowNormal' } }
  }
}
function Start-Watcher {
  if (Get-Watcher) { return }
  Start-Process $shell -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$PSCommandPath`"", 'watch') | Out-Null
}

# ── on and off ─────────────────────────────────────────────────────────────
function New-StartLink([string]$link, [string]$script, [string]$shell) {
  # a shortcut to a console with no window: a .cmd here, or pwsh's own -WindowStyle Hidden, shows one first
  $s = (New-Object -ComObject WScript.Shell).CreateShortcut($link)
  $s.TargetPath = "$env:SystemRoot\System32\conhost.exe"
  $s.Arguments = "--headless $shell -NoProfile -ExecutionPolicy Bypass -File `"$script`" start"
  $s.Description = 'afk-ci: starts the runner at logon. Undo: afk-ci remove, or delete this file.'
  $s.Save()
}
function Build-Keeper {
  # with the C# compiler every Windows has; without the helper the runner still works
  Remove-Item -Force $keepDll -ErrorAction SilentlyContinue
  try { & "$env:SystemRoot\Microsoft.NET\Framework64\v4.0.30319\csc.exe" /nologo /target:library "/out:$keepDll" $keepSource 2>&1 | Out-Null } catch {}
  Test-Path $keepDll
}
function Start-Runner {
  if (-not (Test-Path (Join-Path $runner 'run.cmd'))) { "Not set up yet. Run: afk-ci setup <owner/repo>"; return }
  Set-Mode 'auto'
  if (Test-Path $oldStartupFile) { New-StartLink $startupFile $PSCommandPath $shell; Remove-Item -Force $oldStartupFile }
  if (-not (Get-Listener)) {
    $hook = if (Build-Keeper) { "set `"DOTNET_STARTUP_HOOKS=$keepDll`"&& " } else { 'Could not build keep-console.dll: a cancelled job may open windows.' | Out-Host; '' }
    # started through WMI so it outlives the window that typed the command; hidden, and so is all a job starts in its console
    $hidden = New-CimInstance -ClassName Win32_ProcessStartup -ClientOnly -Property @{ ShowWindow = [uint16]0 }
    $r = Invoke-CimMethod -ClassName Win32_Process -MethodName Create -Arguments @{
      CommandLine      = "cmd.exe /c `"$hook`"$runner\run.cmd`" > `"$logFile`" 2>&1`""
      CurrentDirectory = $runner
      ProcessStartupInformation = $hidden
    }
    if ($r.ReturnValue -ne 0) { "Could not start the runner (Windows said $($r.ReturnValue))."; return }
    for ($i = 0; $i -lt 15 -and -not (Get-Listener); $i++) { Start-Sleep -Seconds 1 }
  }
  Start-Watcher
  "On, mode auto: full speed when you've been away $([int]((Get-AwaySeconds) / 60)) min, low while you work."
}
function Stop-All([bool]$wait) {
  if ($wait -and (Get-Worker)) {
    'A job is running: waiting for it to finish. Ctrl+C leaves it running; `afk-ci stop` stops it at once.'
    while (Get-Worker) { Start-Sleep -Seconds 10 }
  }
  Get-Watcher | ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
  $tree = @(Get-Tree)
  [array]::Reverse($tree)
  foreach ($id in $tree) { Stop-Process -Id $id -Force -ErrorAction SilentlyContinue }
  # GitHub doesn't see a killed job for many minutes, and won't send this runner the next one until it does: tell it now
  $c = Get-Config
  if ($c -and $tree.Count -and (Get-Command gh -ErrorAction SilentlyContinue)) {
    $runs = gh run list -R $c.repo --status in_progress --json databaseId --jq '.[].databaseId' 2>$null
    foreach ($run in @($runs | Where-Object { $_ })) {
      $jobs = (gh api "repos/$($c.repo)/actions/runs/$run/jobs" 2>$null | ConvertFrom-Json).jobs
      if (@($jobs | Where-Object { $_.status -eq 'in_progress' -and $_.runner_name -eq $c.runnerName }).Count) { gh run cancel $run -R $c.repo 2>$null | Out-Null; "Told GitHub the job in run $run stopped (cancelled)." }
    }
  }
  'Stopped. New jobs wait on GitHub (up to 24 h) until `afk-ci resume`.'
}

# ── what it is doing ───────────────────────────────────────────────────────
function Format-Ago([datetime]$t) {
  $s = [int]((Get-Date) - $t.ToLocalTime()).TotalSeconds
  if ($s -lt 60) { "${s}s" } elseif ($s -lt 3600) { "$([int]($s / 60)) min" } else { "$([math]::Round($s / 3600, 1)) h" }
}
function Show-Status {
  $c = Get-Config
  if (-not $c) { 'afk-ci is not set up yet. Run: afk-ci setup <owner/repo>'; return }
  $mode = Get-Mode
  if (-not (Get-Listener)) { "afk-ci ($($c.repo)): OFF. New jobs wait on GitHub (up to 24 h). ``afk-ci resume`` starts it." }
  else {
    $why = switch ($mode) {
      'auto' { $idle = Get-IdleSeconds; if ($idle -ge (Get-AwaySeconds)) { "you've been away $([int]($idle / 60)) min" } else { 'you are at the keyboard' } }
      default { "set by 'afk-ci $mode'" }
    }
    $watch = if ((Get-Watcher) -or $mode -ne 'auto') { '' } else { '  (the auto switch is not running: `afk-ci auto` restarts it)' }
    "afk-ci ($($c.repo)): ON, $(Get-Speed) speed, mode $mode ($why).$watch"
  }
  if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { '  (install the GitHub CLI, gh, to see jobs here)'; return }
  $runs = gh run list -R $c.repo -L 12 --json status,conclusion,headBranch,createdAt,updatedAt,displayTitle 2>$null | ConvertFrom-Json
  if (-not $runs) { '  (GitHub did not answer: no job list)'; return }
  $now = @($runs | Where-Object status -eq 'in_progress')
  $queued = @($runs | Where-Object { $_.status -in 'queued', 'waiting', 'pending' })
  $off = if (Get-Listener) { '' } else { ' (stopped here; GitHub marks it failed in a few minutes)' }
  foreach ($r in $now) { "  Now:     $($r.headBranch), running $(Format-Ago ([datetime]$r.createdAt))${off}: $($r.displayTitle)" }
  if (-not $now) { '  Now:     no job running' }
  if ($queued) { "  Waiting: $($queued.Count) job(s): $(($queued | ForEach-Object headBranch) -join ', ')" }
  $last = $runs | Where-Object status -eq 'completed' | Select-Object -First 1
  if ($last) {
    $word = if ($last.conclusion -eq 'success') { 'passed' } else { "$($last.conclusion)".ToUpper() }
    "  Last:    $($last.headBranch) $word, $(Format-Ago ([datetime]$last.updatedAt)) ago: $($last.displayTitle)"
  }
}

# ── first time, and undoing it ─────────────────────────────────────────────
function Invoke-Setup {
  if (-not $Repo -or $Repo -notmatch '^[\w.-]+/[\w.-]+$') { 'Usage: afk-ci setup <owner/repo> [-Away 5] [-Labels a,b] [-NoStartup]'; return }
  if ($home_ -match '\s') { "This folder's path has a space in it ($home_). GitHub's runner breaks on that: move the folder (for example to C:\afk-ci) and run setup again."; return }
  if (-not (Get-Command gh -ErrorAction SilentlyContinue)) { 'afk-ci needs the GitHub CLI: https://cli.github.com, then `gh auth login`.'; return }
  gh auth status 2>$null | Out-Null
  if ($LASTEXITCODE -ne 0) { 'Sign in to GitHub first: gh auth login'; return }

  # a public repo would run any stranger's pull request on this machine
  $visibility = gh repo view $Repo --json visibility --jq .visibility 2>$null
  if ($LASTEXITCODE -ne 0) { "Can't see $Repo with your GitHub sign-in. Check the name, and that you're an admin of it."; return }
  if ($visibility -eq 'PUBLIC' -and -not $AllowPublic) {
    "$Repo is public. On a public repo, anyone's pull request could run their code on this machine (GitHub's own warning)."
    'afk-ci stops here. Use it on private repos. (-AllowPublic overrides this, if you know exactly why.)'
    return
  }
  if (Test-Path (Join-Path $runner '.runner')) { "Already set up here ($((Get-Config).repo)). To start over: afk-ci remove, then setup again."; return }

  'Downloading GitHub''s runner (Windows x64, latest release)...'
  New-Item -ItemType Directory -Force -Path $runner | Out-Null
  $zipDir = Join-Path $home_ 'download'
  Remove-Item -Recurse -Force $zipDir -ErrorAction SilentlyContinue
  gh release download -R actions/runner --pattern 'actions-runner-win-x64-*.zip' --dir $zipDir
  if ($LASTEXITCODE -ne 0) { 'The download failed.'; return }
  $zip = Get-ChildItem $zipDir -Filter '*.zip' | Select-Object -First 1
  Expand-Archive -Path $zip.FullName -DestinationPath $runner -Force
  Remove-Item -Recurse -Force $zipDir

  'Registering it with GitHub...'
  $token = gh api -X POST "repos/$Repo/actions/runners/registration-token" --jq .token
  if ($LASTEXITCODE -ne 0 -or -not $token) { "GitHub refused a runner token for $Repo (you need admin rights on it)."; return }
  $name = "$env:COMPUTERNAME-afk".ToLower()
  $allLabels = (@('afk-ci') + $Labels | Where-Object { $_ }) -join ','
  Push-Location $runner
  try { & .\config.cmd --unattended --url "https://github.com/$Repo" --token $token --name $name --labels $allLabels --work _work --replace | Out-Host }
  finally { Pop-Location }
  if ($LASTEXITCODE -ne 0) { 'Registering failed (see above).'; return }

  [ordered]@{ repo = $Repo; awayMinutes = $Away; labels = $allLabels; runnerName = $name } | ConvertTo-Json | Set-Content $configFile
  # `afk-ci` from any window: this folder goes on your own PATH (not the machine's)
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not (($userPath -split ';') -contains $home_)) {
    [Environment]::SetEnvironmentVariable('Path', (($userPath.TrimEnd(';'), $home_) -join ';').TrimStart(';'), 'User')
    "Added $home_ to your PATH: open a new window to type afk-ci from anywhere."
  }
  if (-not $NoStartup) {
    New-StartLink $startupFile $PSCommandPath $shell
    "Starts at logon: $startupFile"
  }
  Start-Runner
  ''
  'Last step, in your workflow file (.github/workflows/*.yml), send jobs here:'
  '    runs-on: [self-hosted, afk-ci]'
}
function Invoke-Remove {
  $c = Get-Config
  Stop-All $false | Out-Null
  if ($c -and (Test-Path (Join-Path $runner '.runner'))) {
    $token = gh api -X POST "repos/$($c.repo)/actions/runners/remove-token" --jq .token
    Push-Location $runner
    try { & .\config.cmd remove --token $token | Out-Host } finally { Pop-Location }
  }
  Remove-Item -Force $startupFile, $oldStartupFile, $configFile, $modeFile, $logFile, $keepDll -ErrorAction SilentlyContinue
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if ($userPath) { [Environment]::SetEnvironmentVariable('Path', (($userPath -split ';' | Where-Object { $_ -and $_ -ne $home_ }) -join ';'), 'User') }
  Remove-Item -Recurse -Force $runner -ErrorAction SilentlyContinue
  'Removed: the runner is unregistered from GitHub and deleted, and it no longer starts at logon. Delete this folder to finish.'
}

switch ($Do) {
  'help' { Get-Content $PSCommandPath | Select-Object -First 16 | ForEach-Object { $_ -replace '^# ?', '' } }
  'status' { Show-Status }
  { $_ -in 'auto', 'low', 'full' } {
    Set-Mode $Do
    if (-not (Get-Listener)) { "Mode set to $Do; the runner is off (afk-ci resume)."; break }
    if ($Do -eq 'auto') { Start-Watcher }
    $n = Set-Speed (Get-Wanted)
    "Mode $Do, now $(Get-Speed) speed ($n processes)."
  }
  'start' { Start-Runner }
  'pause' { Stop-All $true }
  'stop' { Stop-All $false }
  'setup' { Invoke-Setup }
  'remove' { Invoke-Remove }
  'watch' {
    # the auto switch: every 20 seconds, while the runner is up
    while (Get-Listener) {
      if ((Get-Mode) -eq 'auto') { Set-Speed (Get-Wanted) | Out-Null }
      Start-Sleep -Seconds 20
    }
  }
  default { "Unknown: afk-ci $Do. Try: afk-ci help" }
}
