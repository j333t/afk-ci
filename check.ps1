# Quick checks for afk-ci, no runner needed. Run in both PowerShells:
#   pwsh -File check.ps1      powershell -File check.ps1
# 1. afk-ci.ps1 parses.
# 2. The idle clock never reads as weeks away (a wrap-round once made the auto switch go full speed while you typed).
$ErrorActionPreference = 'Stop'
$path = Join-Path $PSScriptRoot 'afk-ci.ps1'
$failed = 0

$errors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
if ($errors) { "FAIL parse: $($errors[0].Message)"; $failed++ } else { 'ok   parses' }

$fn = $ast.Find({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Get-IdleSeconds' }, $true)
Invoke-Expression $fn.Extent.Text
$worst = 0
for ($i = 0; $i -lt 2000; $i++) { $s = Get-IdleSeconds; if ($s -gt $worst) { $worst = $s } }
if ($worst -gt 86400) { "FAIL idle: read $worst s (more than a day) in 2000 tries"; $failed++ } else { "ok   idle: 2000 reads, the largest $worst s" }

if ($failed) { exit 1 }
