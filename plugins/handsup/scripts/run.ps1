# run.ps1 - STAGE 2 of the fixed launcher (see launcher.ps1 for stage 1, the small encoded command in the skills).
# Stage 1 found this file through the recorded user install and passed the script name. This script does the rest:
#   - only a known script name runs (an unknown name fails closed, exit 94);
#   - handsup@ross must hold no entry that is not user scope (95) and exactly one user entry (92);
#   - the recorded installPath must be a drive path under %USERPROFILE%\.claude\plugins\cache\ross\handsup (93);
#   - THIS file must sit in that recorded install (a copy of run.ps1 anywhere else refuses, 93);
#   - <install>\scripts\<name>.ps1 must exist (94); it runs and its exit code is returned.
# Every refusal prints "LAUNCH ERROR: ..." on stdout and exits nonzero; it never runs a script on a doubt.
param([string]$Name)
$ErrorActionPreference = 'Stop'
function Stop-Launch([int]$code, [string]$msg) { [Console]::Out.WriteLine("LAUNCH ERROR: $msg"); exit $code }

$known = @('library-map', 'changed-files', 'docx-to-text', 'new-letter', 'xlsx-lookup', 'auto-update')
if ($known -cnotcontains $Name) { Stop-Launch 94 'unknown script name' }
$up = $env:USERPROFILE
if ([string]::IsNullOrWhiteSpace($up)) { Stop-Launch 91 'USERPROFILE is not set' }
try {
    $rec = [IO.File]::ReadAllText((Join-Path $up '.claude\plugins\installed_plugins.json')) | ConvertFrom-Json
    $all = @($rec.plugins.'handsup@ross' | Where-Object { $_ })
} catch { Stop-Launch 91 'installed_plugins.json cannot be read' }
if (@($all | Where-Object { $_.scope -ne 'user' }).Count -gt 0) { Stop-Launch 95 'a project install of HandsUp is not supported; install it for your user only' }
if ($all.Count -ne 1) { Stop-Launch 92 'handsup@ross has no single user install' }
$raw = [string]$all[0].installPath
if ($raw -notmatch '^[A-Za-z]:[\\/]' -or $raw -match '[\x00-\x1F]') { Stop-Launch 92 'installPath is not a drive path' }
try {
    $root = [IO.Path]::GetFullPath((Join-Path $up '.claude\plugins\cache\ross\handsup')).TrimEnd([char]92) + [char]92
    $inst = [IO.Path]::GetFullPath($raw).TrimEnd([char]92) + [char]92
    $mine = [IO.Path]::GetFullPath((Split-Path -Parent $PSScriptRoot)).TrimEnd([char]92) + [char]92
} catch { Stop-Launch 92 'installPath cannot be resolved' }
if ($inst.Length -le $root.Length -or -not $inst.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { Stop-Launch 93 'installPath is outside the plugin cache' }
if ($mine -ne $inst -and $mine.ToLowerInvariant() -ne $inst.ToLowerInvariant()) { Stop-Launch 93 'run.ps1 is not in the recorded install' }
$target = $inst + 'scripts' + [char]92 + $Name + '.ps1'
if (-not [IO.File]::Exists($target)) { Stop-Launch 94 "missing $target" }
$global:LASTEXITCODE = 0
try { & $target } catch { [Console]::Out.WriteLine("LAUNCH ERROR: $Name stopped: $_"); exit 1 }
exit ([int]$LASTEXITCODE)
