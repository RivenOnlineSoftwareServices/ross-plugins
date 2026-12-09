# launcher.ps1 - builds the ONE fixed command the skills ship for running a plugin script.
#
# The command is "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand <base64>". The base64
# holds only A-Z a-z 0-9 + / =, so neither Git Bash nor Windows PowerShell 5.1 can expand, strip or
# split anything: the same text works from the Bash tool and the PowerShell tool.
#
# What the encoded launcher does (it never searches, never picks "the newest"):
#   1. reads %USERPROFILE%\.claude\plugins\installed_plugins.json (the ACTIVE install record);
#   2. takes the single user-scope entry of plugins["handsup@ross"] and its installPath;
#   3. refuses the install unless it sits under %USERPROFILE%\.claude\plugins\cache\ross\handsup;
#   4. runs exactly <installPath>\scripts\<name>.ps1 and exits with that script's exit code.
# Anything else prints "LAUNCH ERROR: ..." on STDOUT (a parent PowerShell reads an -EncodedCommand child's stderr as CLIXML and would lose plain text) and exits 91 (record unreadable), 92 (no single
# user entry / bad installPath), 93 (installPath outside the cache) or 94 (the script is missing).
# These never collide with the scripts' own codes (0, 1, 2).
#
# The Stop hook compares the command text of a Bash/PowerShell call to these exact strings.

$script:HandsUpLauncherTemplate = @'
$n='__NAME__'
function F($c,$m){[Console]::Out.WriteLine('LAUNCH ERROR: '+$m);exit $c}
$u=$env:USERPROFILE
if(!$u){F 91 'USERPROFILE is not set'}
$j=Join-Path $u '.claude\plugins\installed_plugins.json'
if(![IO.File]::Exists($j)){F 91 'installed_plugins.json is missing'}
try{$d=[IO.File]::ReadAllText($j)|ConvertFrom-Json}catch{F 91 'installed_plugins.json cannot be read'}
$e=@($d.plugins.'handsup@ross'|Where-Object{$_.scope -eq 'user'})
if($e.Count -ne 1){F 92 'handsup@ross has no single user install'}
$p=[string]$e[0].installPath
if($p -notmatch '^[A-Za-z]:[\\/]' -or $p -match '[\x00-\x1F]'){F 92 'installPath is not a drive path'}
try{$r=[IO.Path]::GetFullPath((Join-Path $u '.claude\plugins\cache\ross\handsup')).TrimEnd('\')+'\';$i=[IO.Path]::GetFullPath($p).TrimEnd('\')+'\'}catch{F 92 'installPath cannot be resolved'}
if($i.Length -le $r.Length -or !$i.StartsWith($r,[StringComparison]::OrdinalIgnoreCase)){F 93 'installPath is outside the plugin cache'}
$s=$i+'scripts\'+$n+'.ps1'
if(![IO.File]::Exists($s)){F 94 ('missing '+$s)}
$global:LASTEXITCODE=0
& $s
exit ([int]$LASTEXITCODE)
'@

function Get-HandsUpLauncherSource([string]$name) {
    # The readable launcher with the script name filled in (line endings fixed so the text never varies by checkout).
    return ($script:HandsUpLauncherTemplate -replace "`r`n", "`n").Replace('__NAME__', $name)
}
function Get-HandsUpLauncher([string]$name) {
    # The exact command text the skills ship for this script name.
    $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-HandsUpLauncherSource $name)))
    return "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $b64"
}
