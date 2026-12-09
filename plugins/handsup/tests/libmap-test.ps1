# libmap-test.ps1 - tests scripts/library-map.ps1 (the library-map scan that
# /handsup:setup runs). The library path is never on the command line: the script
# gets only the workspace's short name and reads the path from the workspace.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File libmap-test.ps1 -Root <empty scratch folder>
param([Parameter(Mandatory = $true)][string]$Root)
$ErrorActionPreference = 'Stop'
$fail = 0
function Check($name, $cond) { if ($cond) { "PASS $name" } else { "FAIL $name"; $script:fail++ } }

$scan = Join-Path $PSScriptRoot '..\scripts\library-map.ps1'
if (-not (Test-Path -LiteralPath $scan)) { 'FAIL could not find scripts\library-map.ps1'; exit 1 }

# cmd's rmdir removes a junction without going into it (Windows PowerShell
# 5.1's Remove-Item -Recurse follows junctions, so a rerun could fail or
# delete what a junction points to).
if (Test-Path -LiteralPath $Root) { cmd /c rmdir /s /q "`"$Root`"" | Out-Null }
New-Item -ItemType Directory -Force $Root | Out-Null
$realProfile = $env:USERPROFILE
$wsDir = Join-Path $Root 'HandsUp\ws'
New-Item -ItemType Directory -Force $wsDir | Out-Null
function Scan([string]$lib, [switch]$FromJson) {
    # The hook-style hand-over: the path goes into the workspace as a file (as setup
    # writes it with the Write tool), never onto the command line.
    $env:USERPROFILE = $Root
    if ($FromJson) {
        @{ library = $lib } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $wsDir 'handsup.json') -Encoding UTF8
    } else {
        [IO.File]::WriteAllText((Join-Path $wsDir 'library-path.txt'), $lib + "`r`n", (New-Object Text.UTF8Encoding $false))
    }
    # Local to this function: with 'Stop', 5.1 turns the scan's stderr into a
    # terminating error instead of capturing it as text for the checks.
    $ErrorActionPreference = 'Continue'
    $o = (powershell -NoProfile -ExecutionPolicy Bypass -File $scan -Name ws 2>&1 | Out-String)
    $script:lastExit = $LASTEXITCODE
    $env:USERPROFILE = $realProfile
    return $o
}

# Fixture: a library with a junction to the outside, a hidden folder, a deep
# tree, an archive and a file whose name must never appear.
$lib = Join-Path $Root 'lib'; $outside = Join-Path $Root 'outside'
New-Item -ItemType Directory -Force (Join-Path $lib 'A\b2\c3\d4'), (Join-Path $lib 'A\.hid\B'), (Join-Path $lib 'Old Archive\x'), (Join-Path $outside 'secret-folder') | Out-Null
Set-Content (Join-Path $lib 'A\Smith ID 8001015009087.pdf') 'x'
# File names whose "extension" is really part of the name.
Set-Content (Join-Path $lib 'A\Notice to Mr. Jones') 'x'
Set-Content (Join-Path $lib 'A\.Unit12_Brown') 'x'
# Short plain suffixes that are a name or a number, not a file type (Codex round 9).
Set-Content (Join-Path $lib 'A\Notice.Maria') 'x'
Set-Content (Join-Path $lib 'A\Account.12345') 'x'
attrib +h (Join-Path $lib 'A\.hid') | Out-Null
cmd /c mklink /J (Join-Path $lib 'A\jx') $outside | Out-Null

$o = Scan $lib
Check 'hidden folder is listed' ($o -match 'A\\\.hid\\B')
Check 'junction named, not followed' ($o -match '(?m)^A\\jx\s.*not followed' -and $o -notmatch 'secret-folder')
Check 'INCOMPLETE line for the link' ($o -match 'INCOMPLETE: 1 folder link')
Check 'DEEPER line for level 4' ($o -match 'DEEPER: 1 folder')
Check 'archive not looked into' ($o -match 'archive, not looked into' -and $o -notmatch 'Old Archive\\x')
Check 'no file name in the output' ($o -notmatch 'Smith' -and $o -notmatch '8001015009087')
Check 'no part of a file name as a type' ($o -notmatch 'Jones' -and $o -notmatch 'Unit12' -and $o -notmatch 'Brown' -and $o -notmatch '(?i)maria' -and $o -notmatch '12345' -and $o -match 'other 4')
Check 'folder names sit between the markers' ($o -match '(?s)BEGIN FOLDER NAMES.*\bA\b.*END FOLDER NAMES')

# A library that is itself a link, or sits under a linked folder, is refused.
cmd /c mklink /J (Join-Path $Root 'rootlink') $lib | Out-Null
New-Item -ItemType Directory -Force (Join-Path $Root 'realparent\Scheme\A') | Out-Null
cmd /c mklink /J (Join-Path $Root 'jparent') (Join-Path $Root 'realparent') | Out-Null
# A refusal must also scan nothing: no folder row may follow it.
$o = Scan (Join-Path $Root 'rootlink')
Check 'linked root refused' ($o -match 'LINK ROOT' -and $o -notmatch '(?m)^A\s')
$o = Scan (Join-Path $Root 'jparent\Scheme')
Check 'library under a linked parent refused' ($o -match 'LINK ROOT' -and $o -notmatch '(?m)^A\s')
$o = Scan (Join-Path $Root 'realparent\Scheme')
Check 'same library through its real path is scanned' ($script:lastExit -eq 0 -and $o -notmatch 'LINK ROOT' -and $o -match '(?m)^A\s+0')
$o = Scan (Join-Path $lib 'Old Archive')
Check 'archive root refused' ($o -match 'ARCHIVE ROOT' -and $o -notmatch '(?m)^x\s')

# Curly quotes and injection-shaped names (Windows PowerShell 5.1 treats U+2018 to
# U+201B as single quotes): they are plain data now, never part of any command text.
$q = [string][char]0x2019
$curly = Join-Path $Root ("St Mary" + $q + "s")
New-Item -ItemType Directory -Force (Join-Path $curly 'Z') | Out-Null
$o = Scan $curly
Check "a library named with a curly quote is scanned" ($o -match '(?m)^Z\s' -and $script:lastExit -eq 0 -and $o -notmatch 'ParserError|missing the terminator')
$inj = Join-Path $Root ("Scheme" + $q + "; Write-Output INJECTED; #")
New-Item -ItemType Directory -Force (Join-Path $inj 'Z') | Out-Null
$o = Scan $inj
Check 'an injection-shaped library name runs nothing' ($o -match '(?m)^Z\s' -and $o -notmatch '(?m)^INJECTED')
$injSub = Join-Path $lib ("B" + $q + "; Write-Output INJECTED; #")
New-Item -ItemType Directory -Force $injSub | Out-Null
$o = Scan $lib
Check 'an injection-shaped folder name is only listed, between the markers' ($o -notmatch '(?m)^INJECTED' -and $o -match '(?s)BEGIN FOLDER NAMES.*INJECTED.*END FOLDER NAMES')
Remove-Item -LiteralPath $injSub -Force
# The path comes from handsup.json when no hand-over file exists, and the hand-over file is consumed.
$o = Scan $lib -FromJson
Check 'library path read from handsup.json' ($o -match '(?m)^A\s')
$o = Scan $lib
Check 'the hand-over file is removed once read' (-not (Test-Path -LiteralPath (Join-Path $wsDir 'library-path.txt')))
$env:USERPROFILE = $Root
$o = (powershell -NoProfile -ExecutionPolicy Bypass -File $scan -Name "bad name'; calc" 2>&1 | Out-String)
$env:USERPROFILE = $realProfile
Check 'a bad short name is refused' ($o -match 'BAD NAME')

# changed-files.ps1: the library comes from handsup.json, never from the command line.
$cf = Join-Path $PSScriptRoot '..\scripts\changed-files.ps1'
$cfLib = Join-Path $Root ("Oak" + $q + "; Write-Output INJECTED; #")
New-Item -ItemType Directory -Force $cfLib | Out-Null
Set-Content (Join-Path $cfLib 'new file.txt') 'x'
Set-Content (Join-Path $cfLib 'old file.txt') 'x'
(Get-Item (Join-Path $cfLib 'old file.txt')).LastWriteTime = (Get-Date).AddDays(-40)
Set-Content (Join-Path $cfLib '~$temp.docx') 'x'
@{ library = $cfLib } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $wsDir 'handsup.json') -Encoding UTF8
function Run-Changed([string]$name, $days) {
    $env:USERPROFILE = $Root
    $ErrorActionPreference = 'Continue'
    $o = (powershell -NoProfile -ExecutionPolicy Bypass -File $cf -Name $name -Days $days 2>&1 | Out-String)
    $env:USERPROFILE = $realProfile
    return $o
}
$o = Run-Changed 'ws' 7
Check 'changed files: a curly-quote, injection-shaped library lists its recent file between markers' ($o -match '(?s)BEGIN FILE NAMES.*new file\.txt.*END FILE NAMES' -and $o -notmatch '(?m)^INJECTED')
Check 'changed files: old files and temp files are left out' ($o -notmatch 'old file' -and $o -notmatch '~\$temp')
$o = Run-Changed 'ws' 0
Check 'changed files: Days outside 1-30 is refused' ($o -notmatch 'BEGIN FILE NAMES')
$o = Run-Changed "bad name'; calc" 7
Check 'changed files: a bad short name is refused' ($o -match 'BAD NAME')

"FAILURES: $fail"
exit $fail
