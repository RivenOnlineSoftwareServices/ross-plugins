# libmap-test.ps1 - tests the library-map scan exactly as it is written in
# skills/setup/SKILL.md. The scan's PowerShell block is extracted from the
# skill, so the test always runs the shipped text, never a copy.
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File libmap-test.ps1 -Root <empty scratch folder>
param([Parameter(Mandatory = $true)][string]$Root)
$ErrorActionPreference = 'Stop'
$fail = 0
function Check($name, $cond) { if ($cond) { "PASS $name" } else { "FAIL $name"; $script:fail++ } }

# Extract the scan block: from the "$lib = '<library>'" line to the closing fence.
$skill = Join-Path $PSScriptRoot '..\skills\setup\SKILL.md'
$lines = Get-Content -LiteralPath $skill -Encoding UTF8
$start = ($lines | Select-String -SimpleMatch "`$lib = '<library>'" | Select-Object -First 1).LineNumber
if (-not $start) { 'FAIL could not find the scan block in SKILL.md'; exit 1 }
$block = New-Object System.Collections.Generic.List[string]
for ($i = $start - 1; $i -lt $lines.Count; $i++) {
    if ($lines[$i].Trim() -eq '```') { break }
    $block.Add($lines[$i])
}
$block[0] = '$lib = $env:HU_LIB'
$scan = Join-Path $Root 'scan.ps1'

# cmd's rmdir removes a junction without going into it (Windows PowerShell
# 5.1's Remove-Item -Recurse follows junctions, so a rerun could fail or
# delete what a junction points to).
if (Test-Path -LiteralPath $Root) { cmd /c rmdir /s /q "`"$Root`"" | Out-Null }
New-Item -ItemType Directory -Force $Root | Out-Null
$block | Set-Content -LiteralPath $scan -Encoding UTF8
function Scan([string]$lib) {
    $env:HU_LIB = $lib
    # Local to this function: with 'Stop', 5.1 turns the scan's stderr into a
    # terminating error instead of capturing it as text for the checks.
    $ErrorActionPreference = 'Continue'
    $o = (powershell -NoProfile -ExecutionPolicy Bypass -File $scan 2>&1 | Out-String)
    $script:lastExit = $LASTEXITCODE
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

"FAILURES: $fail"
exit $fail
