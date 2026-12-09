# launcher.ps1 - builds the ONE fixed command the skills ship for running a plugin script.
#
# The command is "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand <base64>". The base64
# holds only A-Z a-z 0-9 + / =, so neither Git Bash nor Windows PowerShell 5.1 can expand, strip or
# split anything: the same text works from the Bash tool and the PowerShell tool.
#
# The encoded part is a deliberately small STAGE 1 (the skills must hold it, and a skill edit is
# size-limited). It never searches and never picks "the newest":
#   1. reads %USERPROFILE%\.claude\plugins\installed_plugins.json and takes the user-scope entry of
#      plugins["handsup@ross"] (at least one) and its installPath;
#   2. requires that installPath to sit under %USERPROFILE%\.claude\plugins\cache\ross\handsup;
#   3. requires <installPath>\scripts\run.ps1 to exist, then runs it with the script name and exits
#      with its exit code.
# STAGE 2 is scripts\run.ps1 (everything else: scope rules, own-folder check, known names, the script).
# A stage-1 failure prints "LAUNCH ERROR: ..." on STDOUT (a parent PowerShell reads an -EncodedCommand
# child's stderr as CLIXML and would lose plain text) and exits 91 (record unreadable), 92 (no single
# user entry), 93 (installPath outside the cache), 94 (run.ps1 missing) or 96 (run.ps1 never reached an
# exit). Stage 2 adds 95 (handsup@ross has ANY entry that is not user scope). None collides with the
# scripts' own codes (0, 1, 2).
#
# The Stop hook compares the command text of a Bash/PowerShell call to these exact strings.

$script:HandsUpLauncherTemplate = @'
trap{"LAUNCH ERROR: $_";exit $c}
$u=[IO.Path]::GetFullPath("$env:USERPROFILE\.claude\plugins")
$c=91
$a=@(([IO.File]::ReadAllText("$u\installed_plugins.json")|ConvertFrom-Json).plugins.'handsup@ross'|?{$_.scope-eq'user'})
$c=92
if($a.Count-ne1){throw 'install HandsUp once, for the user'}
$p=[IO.Path]::GetFullPath($a[0].installPath).TrimEnd('\')
$c=93
if(!$p.StartsWith("$u\cache\ross\handsup\",5)){throw 'outside'}
$c=94
$global:LASTEXITCODE=96
& "$p\scripts\run.ps1" __NAME__
exit $LASTEXITCODE
'@

function Get-HandsUpLauncherSource([string]$name) {
    # The readable stage 1 with the script name filled in (line endings fixed so the text never varies by checkout).
    return ($script:HandsUpLauncherTemplate -replace "`r`n", "`n").Replace('__NAME__', $name)
}
function Get-HandsUpLauncher([string]$name) {
    # The exact command text the skills ship for this script name.
    $b64 = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes((Get-HandsUpLauncherSource $name)))
    return "powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $b64"
}

function Get-HandsUpUserInstall {
    # The full install folder of the ONE user-scope handsup@ross entry, or $null when the record is unreadable, has
    # no entry, has more than one, or holds any entry that is not user scope (the launcher refuses those too).
    try {
        $j = Join-Path $env:USERPROFILE '.claude\plugins\installed_plugins.json'
        $d = [IO.File]::ReadAllText($j) | ConvertFrom-Json
        $a = @($d.plugins.'handsup@ross' | Where-Object { $_ })
        if ($a.Count -ne 1 -or $a[0].scope -ne 'user') { return $null }
        return [IO.Path]::GetFullPath([string]$a[0].installPath).TrimEnd([char]92)
    } catch { return $null }
}
