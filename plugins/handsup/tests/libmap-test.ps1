# libmap-test.ps1 - tests the plugin's scripts that take inputs (library-map,
# changed-files, docx-to-text, new-letter, xlsx-lookup).
#
# No input is ever on a command line (text typed into a command can break out of
# its quotes; Windows PowerShell 5.1 treats the curly quotes U+2018 to U+201B as
# quote marks). The tests therefore (1) run the SHIPPED commands: they are
# extracted from the skills' SKILL.md text (and the register lookup from the
# wiki-claude.md template), with ${CLAUDE_PLUGIN_ROOT} replaced by the plugin
# folder with forward slashes (as Claude Code does on Windows), and run in Git
# Bash and in Windows PowerShell; and (2) check each script's validation errors
# and exit codes.
#
# Usage: powershell -NoProfile -ExecutionPolicy Bypass -File libmap-test.ps1 -Root <scratch folder> [-Skills <skills folder>]
param([Parameter(Mandatory = $true)][string]$Root, [string]$Skills = '')
$ErrorActionPreference = 'Stop'
$fail = 0
function Check($name, $cond) { if ($cond) { "PASS $name" } else { "FAIL $name"; $script:fail++ } }
# Is sheet row $n among the rows a Header row? line names as "not read as part of the header"?
function Named([string]$out, [int]$n) { $out -match "Rows? (?:[0-9]+, )*$n(?:, [0-9]+)* (?:was|were) not read as part of the header but may be part of it or label its columns" }

$plug = (Resolve-Path (Join-Path $PSScriptRoot '..')).Path
$scriptsDir = Join-Path $plug 'scripts'
$plugFwd = $plug -replace '\\', '/'
if (-not $Skills) { $Skills = Join-Path $plug 'skills' }
if (-not (Test-Path -LiteralPath (Join-Path $scriptsDir 'library-map.ps1'))) { 'FAIL could not find scripts\library-map.ps1'; exit 1 }

# The scratch folder is wiped on every run: refuse one this test did not create.
$rootMarker = '.handsup-test-scratch'
# Normalise FIRST (so C:\x\.. is seen as C:\), then refuse a drive root or a share root.
if (-not $Root -or $Root -notmatch '^([A-Za-z]:[\\/]|\\\\)') { 'REFUSED: -Root must be a full path to a scratch folder.'; exit 2 }
try { $Root = [IO.Path]::GetFullPath($Root) } catch { 'REFUSED: -Root is not a valid path.'; exit 2 }
if ($Root.TrimEnd('\') -eq [IO.Path]::GetPathRoot($Root).TrimEnd('\')) { 'REFUSED: -Root is a drive root or share root, not a scratch folder.'; exit 2 }
$Root = $Root.TrimEnd('\')
if ((Test-Path -LiteralPath $Root) -and (@(Get-ChildItem -LiteralPath $Root -Force -ErrorAction SilentlyContinue).Count -gt 0) -and -not (Test-Path -LiteralPath (Join-Path $Root $rootMarker))) {
    "REFUSED: $Root is not empty and is not a HandsUp test scratch folder (no $rootMarker file); nothing was deleted."; exit 2
}
# cmd's rmdir removes a junction without going into it (Windows PowerShell
# 5.1's Remove-Item -Recurse follows junctions, so a rerun could fail or
# delete what a junction points to).
if (Test-Path -LiteralPath $Root) { cmd /c rmdir /s /q "`"$Root`"" | Out-Null }
New-Item -ItemType Directory -Force $Root | Out-Null
Set-Content -LiteralPath (Join-Path $Root $rootMarker) 'HandsUp script tests: this folder is wiped on every run.'
$realProfile = $env:USERPROFILE
$hu = Join-Path $Root 'HandsUp'
$wsDir = Join-Path $hu 'ws'
New-Item -ItemType Directory -Force $wsDir | Out-Null
$reqFile = Join-Path $hu 'request.json'
$q = [string][char]0x2019   # a curly quote, built from its code point

function Write-Req($obj) {
    # What Claude does with the Write tool: a JSON file at a fixed place.
    $t = if ($obj -is [string]) { $obj } else { $obj | ConvertTo-Json -Compress }
    [IO.File]::WriteAllText($reqFile, $t, (New-Object Text.UTF8Encoding $false))
}
function Run-Script([string]$name, [string]$cwd = $Root) {
    # A script run with nothing on its command line, from $cwd.
    $env:USERPROFILE = $Root
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    Push-Location -LiteralPath $cwd
    $o = (powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $scriptsDir "$name.ps1") 2>&1 | Out-String)
    $script:lastExit = $LASTEXITCODE
    Pop-Location; $ErrorActionPreference = $old; $env:USERPROFILE = $realProfile
    return $o
}

# ---- Shipped commands ----
$bash = @('C:\Program Files\Git\bin\bash.exe', 'C:\Program Files (x86)\Git\bin\bash.exe') | Where-Object { Test-Path -LiteralPath $_ } | Select-Object -First 1
. (Join-Path $scriptsDir 'launcher.ps1')
function Launcher([string]$name) {
    # The one command form the skills ship: powershell ... -EncodedCommand <base64>. It reads the ACTIVE install from
    # installed_plugins.json, checks it sits under the plugin cache and runs exactly that install's scripts\<name>.ps1.
    # No plugin path is ever substituted or typed into command text, and base64 has nothing to quote.
    return (Get-HandsUpLauncher $name)
}
function Get-Shipped([string]$skill, [string]$script) {
    # The fixed command a skill tells Claude to run for this script, or $null when its text does not hold it.
    # <skills>\<skill>\SKILL.md, or a drafts folder holding <skill>-SKILL.md files.
    $f = Join-Path $Skills "$skill\SKILL.md"
    if (-not (Test-Path -LiteralPath $f)) { $f = Join-Path $Skills "$skill-SKILL.md" }
    if (-not (Test-Path -LiteralPath $f)) { return $null }
    $t = Get-Content -LiteralPath $f -Raw -Encoding UTF8
    $cmd = Launcher $script
    if ($t.Contains([string][char]96 + $cmd + [string][char]96)) { return $cmd }
    return $null
}
function Run-Command([string]$cmd, [string]$shell, [string]$cwd = $Root) {
    # Runs command text as the named tool would: bash through a script file, PowerShell through -EncodedCommand
    # (both avoid the native-argument quoting of Windows PowerShell 5.1 altering the text under test).
    $env:USERPROFILE = $Root
    $old = $ErrorActionPreference; $ErrorActionPreference = 'Continue'
    Push-Location -LiteralPath $cwd
    if ($shell -eq 'bash') {
        $sh = Join-Path $Root 'cmd.sh'
        [IO.File]::WriteAllText($sh, ($cmd + "`n"), (New-Object Text.UTF8Encoding $false))
        $o = (& $bash ($sh -replace '\\', '/') 2>&1 | Out-String)
    } else {
        # The exit status of the command is passed on (a bare -EncodedCommand reports only 0 or 1).
        $enc = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($cmd + '; exit $LASTEXITCODE'))
        $o = (powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand $enc 2>&1 | Out-String)
    }
    $script:lastExit = $LASTEXITCODE
    Pop-Location; $ErrorActionPreference = $old; $env:USERPROFILE = $realProfile
    return $o
}
$shells = @('powershell'); if ($bash) { $shells += 'bash' } else { 'SKIP bash: Git Bash not found, shipped commands run in PowerShell only' }

# The plugin cache the launcher searches ($env:USERPROFILE\.claude\plugins\cache\ross\handsup), faked inside the scratch folder.
function Set-InstallRecord([string]$profileDir, $entries) {
    # installed_plugins.json (version 2) with plugins["handsup@ross"] = $entries (a list of hashtables), or no entry when $null.
    $plugins = @{ 'other@x' = @(@{ scope = 'user'; installPath = 'C:\elsewhere' }) }
    if ($null -ne $entries) { $plugins['handsup@ross'] = @($entries) }
    $dir = Join-Path $profileDir '.claude\plugins'
    [void][IO.Directory]::CreateDirectory($dir)
    [IO.File]::WriteAllText((Join-Path $dir 'installed_plugins.json'), (@{ version = 2; plugins = $plugins } | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding $false))
}
function New-FakeCache([string]$profileDir, [string]$version = '0.3.0') {
    # The real scripts copied into <profile>\.claude\plugins\cache\ross\handsup\<version>, recorded as the active install.
    $c = Join-Path $profileDir ".claude\plugins\cache\ross\handsup\$version"
    New-Item -ItemType Directory -Force $c | Out-Null
    Copy-Item -LiteralPath $scriptsDir -Destination (Join-Path $c 'scripts') -Recurse
    Set-InstallRecord $profileDir @(@{ scope = 'user'; installPath = $c; version = $version })
}
New-FakeCache $Root

# ---- Fixture: a library with a junction to the outside, a hidden folder, a deep tree, an archive, names that must never appear ----
$lib = Join-Path $Root 'lib'; $outside = Join-Path $Root 'outside'
New-Item -ItemType Directory -Force (Join-Path $lib 'A\b2\c3\d4'), (Join-Path $lib 'A\.hid\B'), (Join-Path $lib 'Old Archive\x'), (Join-Path $outside 'secret-folder') | Out-Null
Set-Content (Join-Path $lib 'A\Smith ID 8001015009087.pdf') 'x'
Set-Content (Join-Path $lib 'A\Notice to Mr. Jones') 'x'
Set-Content (Join-Path $lib 'A\.Unit12_Brown') 'x'
Set-Content (Join-Path $lib 'A\Notice.Maria') 'x'
Set-Content (Join-Path $lib 'A\Account.12345') 'x'
attrib +h (Join-Path $lib 'A\.hid') | Out-Null
cmd /c mklink /J (Join-Path $lib 'A\jx') $outside | Out-Null

# 1. library-map through the shipped command, in each shell.
foreach ($sh in $shells) {
    $cmd = Get-Shipped 'setup' 'library-map'
    Check "setup/SKILL.md ships a fixed library-map command ($sh)" ($cmd -and $cmd -notmatch 'CLAUDE_PLUGIN_ROOT' -and $cmd -notmatch '<')
    if (-not $cmd) { continue }
    Write-Req @{ script = 'library-map'; library = $lib }
    $o = Run-Command $cmd $sh
    Check "library-map via the shipped command ($sh): scanned, exit 0" ($script:lastExit -eq 0 -and $o -match '(?s)BEGIN FOLDER NAMES.*\bA\b.*END FOLDER NAMES')
    Check "library-map ($sh): the request file is used once and removed" (-not (Test-Path -LiteralPath $reqFile))
    $o = Run-Command $cmd $sh
    Check "library-map ($sh): run again without a new request: REQUEST ERROR, exit 2, nothing scanned" ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: no request file' -and $o -notmatch 'BEGIN FOLDER NAMES')
}

function Scan([string]$libPath) { Write-Req @{ script = 'library-map'; library = $libPath }; return (Run-Script 'library-map') }
$o = Scan $lib
Check 'library-map: hidden folder is listed' ($o -match 'A\\\.hid\\B')
Check 'library-map: junction named, not followed' ($o -match '(?m)^A\\jx\s.*not followed' -and $o -notmatch 'secret-folder')
Check 'library-map: INCOMPLETE line for the link' ($o -match 'INCOMPLETE: 1 folder link')
Check 'library-map: DEEPER line for level 4' ($o -match 'DEEPER: 1 folder')
Check 'library-map: archive not looked into' ($o -match 'archive, not looked into' -and $o -notmatch 'Old Archive\\x')
Check 'library-map: no file name in the output' ($o -notmatch 'Smith' -and $o -notmatch '8001015009087')
Check 'library-map: no part of a file name as a type' ($o -notmatch 'Jones' -and $o -notmatch 'Unit12' -and $o -notmatch 'Brown' -and $o -notmatch '(?i)maria' -and $o -notmatch '12345' -and $o -match 'other 4')
Check 'library-map: folder names sit between the markers' ($o -match '(?s)BEGIN FOLDER NAMES.*\bA\b.*END FOLDER NAMES')
# 0.3.1 (finder item 7): a library path with a '..' step or a trailing '/' lists the same names, none cut short.
$libName = Split-Path $lib -Leaf
foreach ($alt in @(($lib + '/'), (Join-Path $lib ('A\..\..\' + $libName)))) {
    $o = Scan $alt
    Check "library-map: library given as '$alt' lists whole folder names" ($script:lastExit -eq 0 -and $o -match '(?m)^A\\jx\s' -and $o -match 'A\\\.hid\\B' -and $o -notmatch '(?m)^\\')
}

# A library that is itself a link, or sits under a linked folder, is refused.
cmd /c mklink /J (Join-Path $Root 'rootlink') $lib | Out-Null
New-Item -ItemType Directory -Force (Join-Path $Root 'realparent\Scheme\A') | Out-Null
cmd /c mklink /J (Join-Path $Root 'jparent') (Join-Path $Root 'realparent') | Out-Null
$o = Scan (Join-Path $Root 'rootlink')
Check 'library-map: linked root refused, nothing scanned' ($o -match 'LINK ROOT' -and $o -notmatch '(?m)^A\s')
$o = Scan (Join-Path $Root 'jparent\Scheme')
Check 'library-map: library under a linked parent refused' ($o -match 'LINK ROOT' -and $o -notmatch '(?m)^A\s')
$o = Scan (Join-Path $Root 'realparent\Scheme')
Check 'library-map: same library through its real path is scanned' ($script:lastExit -eq 0 -and $o -notmatch 'LINK ROOT' -and $o -match '(?m)^A\s+0')
$o = Scan (Join-Path $lib 'Old Archive')
Check 'library-map: archive root refused' ($o -match 'ARCHIVE ROOT' -and $o -notmatch '(?m)^x\s')

# Curly quotes and injection-shaped names are plain data: never part of any command text.
$curly = Join-Path $Root ("St Mary" + $q + "s")
New-Item -ItemType Directory -Force (Join-Path $curly 'Z') | Out-Null
$o = Scan $curly
Check 'library-map: a library named with a curly quote is scanned' ($o -match '(?m)^Z\s' -and $script:lastExit -eq 0 -and $o -notmatch 'ParserError|missing the terminator')
$inj = Join-Path $Root ("Scheme" + $q + "; Write-Output INJECTED; #")
New-Item -ItemType Directory -Force (Join-Path $inj 'Z') | Out-Null
$o = Scan $inj
Check 'library-map: an injection-shaped library name runs nothing' ($o -match '(?m)^Z\s' -and $o -notmatch '(?m)^INJECTED')
$injSub = Join-Path $lib ("B" + $q + "; Write-Output INJECTED; #")
New-Item -ItemType Directory -Force $injSub | Out-Null
$o = Scan $lib
Check 'library-map: an injection-shaped folder name is only listed, between the markers' ($o -notmatch '(?m)^INJECTED' -and $o -match '(?s)BEGIN FOLDER NAMES.*INJECTED.*END FOLDER NAMES')
Remove-Item -LiteralPath $injSub -Force

# 2. Request validation: the actual error text and exit code for each bad request.
function Check-Rejected([string]$what, [string]$script, [string]$expect) {
    $o = Run-Script $script
    Check "$script rejects $what (exit 2, '$expect', nothing done)" ($script:lastExit -eq 2 -and $o -match [regex]::Escape($expect) -and $o -match '^REQUEST ERROR' -and $o -notmatch 'BEGIN FOLDER NAMES')
}
if (Test-Path -LiteralPath $reqFile) { Remove-Item -LiteralPath $reqFile }
Check-Rejected 'a missing request file' 'library-map' 'no request file'
Write-Req '{ not json'
Check-Rejected 'a request that is not JSON' 'library-map' 'could not be read'
Write-Req '["a", "b"]'
Check-Rejected 'a JSON array' 'library-map' 'not a JSON object'
Write-Req @{ script = 'docx-to-text'; library = $lib }
Check-Rejected 'a request written for another script' 'library-map' 'different script'
Write-Req @{ script = 'library-map'; library = 'lib\relative' }
Check-Rejected 'a relative library path' 'library-map' 'library must be a full path'
# Gemini PR #7 class sweep B10: a device or long-path prefix is refused; a forward-slash share is a full path.
Write-Req @{ script = 'library-map'; library = ('\\?\' + $lib) }
Check-Rejected 'a "\\?\" library path' 'library-map' 'library must be a full path'
Write-Req @{ script = 'library-map'; library = '\\.\PhysicalDrive0' }
Check-Rejected 'a device path' 'library-map' 'library must be a full path'
Write-Req @{ script = 'library-map'; library = ($lib + [string][char]1 + "x") }
Check-Rejected 'a library path with a control character' 'library-map' 'library must be a full path'
Write-Req @{ script = 'library-map' }
Check-Rejected 'a request with no library' 'library-map' 'library must be a full path'
Write-Req @{ script = 'library-map'; library = $lib }
(Get-Item -LiteralPath $reqFile).LastWriteTime = (Get-Date).AddMinutes(-20)
Check-Rejected 'a request older than 15 minutes (a stale hand-over)' 'library-map' 'older than 15 minutes'
foreach ($case in @(@(1440, 'dated in the future'), @(5, 'dated in the future'))) {
    Write-Req @{ script = 'library-map'; library = $lib }
    (Get-Item -LiteralPath $reqFile).LastWriteTime = (Get-Date).AddMinutes($case[0])
    Check-Rejected "a request dated $($case[0]) minutes in the future" 'library-map' $case[1]
}
foreach ($case in @(@(16, 'older than 15 minutes'))) {
    Write-Req @{ script = 'library-map'; library = $lib }
    (Get-Item -LiteralPath $reqFile).LastWriteTime = (Get-Date).AddMinutes(-$case[0])
    Check-Rejected "a request $($case[0]) minutes old" 'library-map' $case[1]
}
foreach ($ok in @(1, -1, -14)) {
    Write-Req @{ script = 'library-map'; library = $lib }
    (Get-Item -LiteralPath $reqFile).LastWriteTime = (Get-Date).AddMinutes($ok)
    $o = Run-Script 'library-map'
    Check "a request dated $ok minutes from now is accepted (clock skew of 2 minutes, 15 minutes old)" ($script:lastExit -eq 0 -and $o -match 'BEGIN FOLDER NAMES')
}
Write-Req @{ script = 'library-map'; library = $lib }
$fs = [IO.File]::Open($reqFile, 'Open', 'ReadWrite', 'None')
try { Check-Rejected 'a request file that cannot be read (locked)' 'library-map' 'could not be read' } finally { $fs.Dispose() }
Check 'a request that could not be read is not used later either (still there, not scanned)' ((Test-Path -LiteralPath $reqFile))
# A request that is read but cannot be removed is not used: a read-sharing handle without delete sharing stops the removal.
$fs = [IO.File]::Open($reqFile, 'Open', 'Read', 'Read')
try {
    $o = Run-Script 'library-map'
    Check 'a request that cannot be removed after reading is refused (exit 2, nothing scanned)' ($script:lastExit -eq 2 -and $o -match 'could not be removed' -and $o -notmatch 'BEGIN FOLDER NAMES')
} finally { $fs.Dispose() }
Remove-Item -LiteralPath $reqFile -ErrorAction SilentlyContinue

# 3. changed-files: finds the workspace from the folder it runs in, reads library and days from handsup.json.
$cfLib = Join-Path $Root ("Oak" + $q + "; Write-Output INJECTED; #")
New-Item -ItemType Directory -Force $cfLib | Out-Null
Set-Content (Join-Path $cfLib 'new file.txt') 'x'
Set-Content (Join-Path $cfLib 'mid file.txt') 'x'
(Get-Item (Join-Path $cfLib 'mid file.txt')).LastWriteTime = (Get-Date).AddDays(-10)
# 0.3.1 (finder item 8): a 5-day-old file tells the default 7 apart from a rounded 2.5 (2 or 3 days).
Set-Content (Join-Path $cfLib 'five file.txt') 'x'
(Get-Item (Join-Path $cfLib 'five file.txt')).LastWriteTime = (Get-Date).AddDays(-5)
Set-Content (Join-Path $cfLib 'old file.txt') 'x'
(Get-Item (Join-Path $cfLib 'old file.txt')).LastWriteTime = (Get-Date).AddDays(-40)
Set-Content (Join-Path $cfLib '~$temp.docx') 'x'
function Write-Ws($library, $settings) {
    $c = [ordered]@{ person = 'Bernard'; schemeName = 'CRE'; library = $library; settings = $settings }
    ($c | ConvertTo-Json -Depth 5) | Set-Content -LiteralPath (Join-Path $wsDir 'handsup.json') -Encoding UTF8
}
Write-Ws $cfLib @{}
foreach ($sh in $shells) {
    $cmd = Get-Shipped 'start' 'changed-files'
    Check "start/SKILL.md ships a fixed changed-files command ($sh)" ($cmd -and $cmd -notmatch 'CLAUDE_PLUGIN_ROOT' -and $cmd -notmatch '<')
    if (-not $cmd) { continue }
    $o = Run-Command $cmd $sh $wsDir
    Check "changed-files via the shipped command ($sh): a curly-quote, injection-shaped library lists its recent file between markers" ($script:lastExit -eq 0 -and $o -match '(?s)BEGIN FILE NAMES.*new file\.txt.*END FILE NAMES' -and $o -notmatch '(?m)^INJECTED')
    Check "changed-files ($sh): older and temp files are left out (default 7 days)" ($o -notmatch 'old file' -and $o -notmatch 'mid file' -and $o -notmatch '~\$temp')
}
$o = Run-Script 'changed-files' $cfLib
Check 'changed-files: run from the library folder itself finds the same workspace' ($script:lastExit -eq 0 -and $o -match 'new file\.txt')
Write-Ws $cfLib @{ changedFilesDays = 30 }
$o = Run-Script 'changed-files' $wsDir
Check 'changed-files: changedFilesDays 30 also lists the 10-day-old file' ($script:lastExit -eq 0 -and $o -match 'mid file' -and $o -notmatch 'old file')
Write-Ws $cfLib @{ changedFilesDays = 0 }
$o = Run-Script 'changed-files' $wsDir
Check 'changed-files: changedFilesDays 0 is OFF, exit 0, no list' ($script:lastExit -eq 0 -and $o -match '^OFF:' -and $o -notmatch 'BEGIN FILE NAMES')
foreach ($bad in @(99, -3, 'seven', 2.5)) {
    Write-Ws $cfLib @{ changedFilesDays = $bad }
    $o = Run-Script 'changed-files' $wsDir
    Check "changed-files: changedFilesDays '$bad' is invalid, the default 7 is used (lists new and the 5-day-old file, not the 10-day-old file), exit 0" ($script:lastExit -eq 0 -and $o -match 'new file' -and $o -match 'five file' -and $o -notmatch 'mid file')
}
Write-Ws (Join-Path $Root 'no such library') @{}
$o = Run-Script 'changed-files' $wsDir
Check 'changed-files: a library folder that is missing is NOT CHECKED, exit 2, never "no files changed"' ($script:lastExit -eq 2 -and $o -match 'NOT CHECKED: the library folder was not found' -and $o -notmatch 'no files changed')
$o = Run-Script 'changed-files' $Root
Check 'changed-files: a folder that is not a workspace is NOT CHECKED, exit 2' ($script:lastExit -eq 2 -and $o -match 'NOT CHECKED: this folder is not a HandsUp workspace')
Write-Ws $cfLib @{}
$ws2 = Join-Path $hu 'ws2'; New-Item -ItemType Directory -Force $ws2 | Out-Null
Copy-Item (Join-Path $wsDir 'handsup.json') (Join-Path $ws2 'handsup.json')
$o = Run-Script 'changed-files' $cfLib
Check 'changed-files: two workspaces name the library: NOT CHECKED, exit 2' ($script:lastExit -eq 2 -and $o -match 'NOT CHECKED: more than one scheme matches')
Remove-Item -LiteralPath $ws2 -Recurse -Force
# An unreadable folder: the enumeration is incomplete, so it is never reported as "no files".
$cfLib2 = Join-Path $Root 'cflib2'
New-Item -ItemType Directory -Force (Join-Path $cfLib2 'ok'), (Join-Path $cfLib2 'locked') | Out-Null
Set-Content (Join-Path $cfLib2 'locked\hidden.txt') 'x'
Write-Ws $cfLib2 @{}
$me = [Security.Principal.WindowsIdentity]::GetCurrent().Name
icacls (Join-Path $cfLib2 'locked') /deny "${me}:(RD)" | Out-Null
try {
    $o = Run-Script 'changed-files' $wsDir
    Check 'changed-files: an unreadable folder: NOT CHECKED (incomplete), exit 2, not "no files changed"' ($script:lastExit -eq 2 -and $o -match 'NOT CHECKED \(incomplete\)' -and $o -notmatch '(?m)^\(no files changed')
} finally { icacls (Join-Path $cfLib2 'locked') /remove:d "$me" | Out-Null }

# 4. docx-to-text, new-letter and xlsx-lookup through the shipped commands.
Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem
function New-Zip([string]$path, $entries) {
    if (Test-Path -LiteralPath $path) { Remove-Item -LiteralPath $path -Force }
    $z = [IO.Compression.ZipFile]::Open($path, 'Create')
    try {
        foreach ($k in $entries.Keys) {
            $e = $z.CreateEntry($k); $w = New-Object IO.StreamWriter($e.Open(), (New-Object Text.UTF8Encoding $false))
            $w.Write($entries[$k]); $w.Dispose()
        }
    } finally { $z.Dispose() }
}
$wns = 'xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"'
$ctDoc = '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>'
$relsDoc = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>'
function New-Docx([string]$path, [string]$paras) {
    $body = "<w:document $wns><w:body>$paras<w:sectPr/></w:body></w:document>"
    New-Zip $path ([ordered]@{ '[Content_Types].xml' = $ctDoc; '_rels/.rels' = $relsDoc; 'word/document.xml' = $body })
}
$docs = Join-Path $Root 'docs'; New-Item -ItemType Directory -Force $docs | Out-Null
$docxQ = Join-Path $docs ("O" + $q + "Brien rules.docx")
New-Docx $docxQ '<w:p><w:r><w:t>Rule one text</w:t></w:r></w:p>'
foreach ($sh in $shells) {
    $cmd = Get-Shipped 'setup' 'docx-to-text'
    Check "setup/SKILL.md ships a fixed docx-to-text command ($sh)" ($cmd -and $cmd -notmatch 'CLAUDE_PLUGIN_ROOT' -and $cmd -notmatch '<')
    if (-not $cmd) { continue }
    $outMd = Join-Path $docs "copy-$sh.md"
    Write-Req @{ script = 'docx-to-text'; path = $docxQ; out = $outMd; replace = $false }
    $o = Run-Command $cmd $sh
    Check "docx-to-text via the shipped command ($sh): a curly-quote file name is read, copy written, exit 0" ($script:lastExit -eq 0 -and (Test-Path -LiteralPath $outMd) -and (Get-Content -LiteralPath $outMd -Raw) -match 'Rule one text')
    Write-Req @{ script = 'docx-to-text'; path = $docxQ; out = $outMd; replace = $false }
    $o = Run-Command $cmd $sh
    Check "docx-to-text ($sh): an existing copy is not overwritten without replace (exit non-zero)" ($script:lastExit -ne 0 -and $o -match 'Refusing to overwrite')
    Write-Req @{ script = 'docx-to-text'; path = $docxQ; out = $outMd; replace = $true }
    $o = Run-Command $cmd $sh
    Check "docx-to-text ($sh): replace true overwrites its own copy" ($script:lastExit -eq 0)
}
Write-Req @{ script = 'docx-to-text'; path = 'docs\relative.docx' }
$o = Run-Script 'docx-to-text'
Check 'docx-to-text rejects a relative path (exit 2, "path must be a full path to a .docx")' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: path must be a full path to a \.docx')
Write-Req @{ script = 'docx-to-text'; path = $docxQ; out = 'rel.md' }
$o = Run-Script 'docx-to-text'
Check 'docx-to-text rejects a relative out (exit 2, "out must be a full path")' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: out must be a full path')

# new-letter
$letterhead = Join-Path $docs 'letterhead.docx'
New-Docx $letterhead '<w:p><w:r><w:t>LETTERHEAD</w:t></w:r></w:p>'
$draftDir = Join-Path $docs 'letters'; New-Item -ItemType Directory -Force $draftDir | Out-Null
$draft = Join-Path $draftDir '_draft-1.txt'
[IO.File]::WriteAllText($draft, ("title: Notice`nBody paragraph one`n> Quoted rule " + $q + "s text`n"), (New-Object Text.UTF8Encoding $false))
foreach ($sh in $shells) {
    $cmd = Get-Shipped 'letter' 'new-letter'
    Check "letter/SKILL.md ships a fixed new-letter command ($sh)" ($cmd -and $cmd -notmatch 'CLAUDE_PLUGIN_ROOT' -and $cmd -notmatch '<')
    if (-not $cmd) { continue }
    Write-Req @{ script = 'new-letter'; template = $letterhead; content = $draft; outDir = $draftDir; baseName = "2026-12-09-test-$sh"; pdf = $false }
    $o = Run-Command $cmd $sh
    Check "new-letter via the shipped command ($sh): letter made, exit 0, prints its path" ($script:lastExit -eq 0 -and $o -match 'Letter: ' -and (Test-Path -LiteralPath (Join-Path $draftDir "2026-12-09-test-$sh.docx")))
}
Write-Req @{ script = 'new-letter'; template = $letterhead; content = $draft; outDir = $draftDir; baseName = '..\evil' }
$o = Run-Script 'new-letter'
Check 'new-letter rejects a base name holding a path (exit 2, "baseName must be a plain file name")' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: baseName must be a plain file name')
Write-Req @{ script = 'new-letter'; template = 'letterhead.docx'; content = $draft; outDir = $draftDir; baseName = 'x' }
$o = Run-Script 'new-letter'
Check 'new-letter rejects a relative template (exit 2, "template must be a full path")' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: template must be a full path')

# xlsx-lookup: through the shipped command in the wiki-claude.md template (the plugin cache folder is faked inside the scratch folder).
$sheet = '<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>' +
    '<row r="1"><c r="A1" t="inlineStr"><is><t>Erf</t></is></c><c r="B1" t="inlineStr"><is><t>Surname</t></is></c></row>' +
    '<row r="2"><c r="A2"><v>12</v></c><c r="B2" t="inlineStr"><is><t>Smith</t></is></c></row>' +
    '<row r="3"><c r="A3"><v>13</v></c><c r="B3" t="inlineStr"><is><t>O' + $q + 'Brien</t></is></c></row></sheetData></worksheet>'
$xlsx = Join-Path $docs ("Register" + $q + "s.xlsx")
New-Zip $xlsx ([ordered]@{
    '[Content_Types].xml' = '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/></Types>'
    '_rels/.rels' = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>'
    'xl/workbook.xml' = '<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Owners" sheetId="1" r:id="rId1"/></sheets></workbook>'
    'xl/_rels/workbook.xml.rels' = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/></Relationships>'
    'xl/worksheets/sheet1.xml' = $sheet })
# A drafts folder (-Skills) may hold wiki-claude.md next to the <skill>-SKILL.md files; otherwise the plugin's template is used.
$tplFile = Join-Path $Skills 'wiki-claude.md'
if (-not (Test-Path -LiteralPath $tplFile)) { $tplFile = Join-Path $plug 'templates\wiki-claude.md' }
$tplText = Get-Content -LiteralPath $tplFile -Raw -Encoding UTF8
$lookup = Launcher 'xlsx-lookup'
$lm = [pscustomobject]@{ Success = $tplText.Contains([string][char]96 + $lookup + [string][char]96) }
Check 'wiki-claude.md ships the fixed xlsx-lookup launcher (no register path or search text in it)' ($lm.Success -and $lookup -notmatch '-Path' -and $lookup -notmatch '-Find')
if ($lm.Success) {
    Write-Req @{ script = 'xlsx-lookup'; path = $xlsx; find = ('O' + $q + 'Brien') }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup via the shipped command: a curly-quote register name and search text work, exit 0' ($script:lastExit -eq 0 -and $o -match 'Brien' -and $o -notmatch 'Smith')
    Write-Req @{ script = 'xlsx-lookup'; path = $xlsx; find = '12' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup: an erf number finds its row' ($script:lastExit -eq 0 -and $o -match 'Smith')
    Write-Req @{ script = 'xlsx-lookup'; path = $xlsx; find = ("x" + [string][char]1 + "y") }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup rejects a control character in the search (exit 2, "find must be 1 to 100 characters")' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: find must be 1 to 100 characters')
    Write-Req @{ script = 'xlsx-lookup'; path = $xlsx; find = '12'; max = 500 }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup rejects max 500 (exit 2, "max must be 1 to 50")' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: max must be 1 to 50')
    foreach ($badMax in @('"many"', '1.5', '0', '-1', '51', 'true', 'null', '[3]', '99999999999999999999999999', '1e999')) {
        Write-Req ('{"script": "xlsx-lookup", "path": ' + (ConvertTo-Json $xlsx -Compress) + ', "find": "12", "max": ' + $badMax + '}')
        $o = Run-Command $lookup 'powershell'
        Check "xlsx-lookup rejects max $badMax through REQUEST ERROR (exit 2, 'max must be 1 to 50')" ($script:lastExit -eq 2 -and $o -match $(if ($badMax -eq '1e999') { '^REQUEST ERROR: (max must be 1 to 50|the request file could not be read)' } else { '^REQUEST ERROR: max must be 1 to 50' }))
    }
    foreach ($goodMax in @('1', '50')) {
        Write-Req ('{"script": "xlsx-lookup", "path": ' + (ConvertTo-Json $xlsx -Compress) + ', "find": "12", "max": ' + $goodMax + '}')
        $o = Run-Command $lookup 'powershell'
        Check "xlsx-lookup accepts max $goodMax" ($script:lastExit -eq 0 -and $o -match 'Smith')
    }
    Write-Req @{ script = 'xlsx-lookup'; path = 'Register.xlsx'; find = '12' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup rejects a relative register path (exit 2)' ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: path must be a full path')

    # 0.3.3: a sectional scheme numbers units or doors, not erven. With no keyHeader, a sheet's key column is the
    # first of Erf, Unit, Unit no, Door, Door no, Section, Section no, Stand that it has.
    function New-Book([string]$file, [string[]]$sheetRows, [int[]]$hidden = @(), [int[]]$broken = @(), [hashtable]$merges = @{}, [string[]]$shared = @()) {
        # One sheet per string of row XML, named Sheet1, Sheet2 ... A sheet number in $hidden is marked hidden;
        # one in $broken points at a part that is not in the file.
        $parts = [ordered]@{
            '[Content_Types].xml' = '<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/></Types>'
            '_rels/.rels' = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>' }
        $sh = ''; $rl = ''
        for ($i = 1; $i -le $sheetRows.Count; $i++) {
            $st = if ($i -in $hidden) { ' state="hidden"' } else { '' }
            $tg = if ($i -in $broken) { "worksheets/missing$i.xml" } else { "worksheets/sheet$i.xml" }
            $sh += "<sheet name=`"Sheet$i`" sheetId=`"$i`"$st r:id=`"rId$i`"/>"
            $rl += "<Relationship Id=`"rId$i`" Type=`"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet`" Target=`"$tg`"/>"
            # A sheet number in $merges lists its merged ranges ("C1:D1"), written after sheetData as Excel does.
            $mx = if ($merges.ContainsKey($i)) { '<mergeCells>' + (($merges[$i] | ForEach-Object { "<mergeCell ref=`"$_`"/>" }) -join '') + '</mergeCells>' } else { '' }
            $parts["xl/worksheets/sheet$i.xml"] = '<?xml version="1.0" encoding="UTF-8"?><worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetData>' + $sheetRows[$i - 1] + '</sheetData>' + $mx + '</worksheet>'
        }
        # $shared, if given, is written as the shared-string table (index 0 first).
        if ($shared.Count -gt 0) { $parts['xl/sharedStrings.xml'] = '<?xml version="1.0" encoding="UTF-8"?><sst xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">' + (($shared | ForEach-Object { "<si><t>$_</t></si>" }) -join '') + '</sst>' }
        $parts['xl/workbook.xml'] = '<?xml version="1.0" encoding="UTF-8"?><workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets>' + $sh + '</sheets></workbook>'
        $parts['xl/_rels/workbook.xml.rels'] = '<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">' + $rl + '</Relationships>'
        New-Zip $file $parts
    }
    function Cell([string]$ref, [string]$v) { if ($v -match '^[0-9]+$') { "<c r=`"$ref`"><v>$v</v></c>" } else { "<c r=`"$ref`" t=`"inlineStr`"><is><t>$v</t></is></c>" } }
    # Cell references as text ("A1"): a [char] plus an [int] does not add in PowerShell (Gemini on #11).
    function Row([int]$n, [string[]]$vals) { $cols = @('A', 'B', 'C', 'D', 'E', 'F', 'G', 'H'); $i = 0; '<row r="' + $n + '">' + (($vals | ForEach-Object { Cell ("$($cols[$i++])$n") $_ }) -join '') + '</row>' }
    $units = Join-Path $docs 'Unit Owners.xlsx'
    New-Book $units ((Row 1 @('Door no', 'Floor', 'Owner')) + (Row 2 @('305', '3', 'Ordiforce Ltd')) + (Row 3 @('3050', '30', 'Tenfold Trust')) + (Row 4 @('30', '0', 'Thirty Holdings')))
    Write-Req @{ script = 'xlsx-lookup'; path = $units; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: door 305 is found in the "Door no" column with no keyHeader, and only that row' ($script:lastExit -eq 0 -and $o -match 'Ordiforce' -and $o -notmatch 'Tenfold' -and $o -notmatch 'Thirty')
    Write-Req @{ script = 'xlsx-lookup'; path = $units; find = '30' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: door 30 matches its own row only (not floor 30 or door 3050)' ($script:lastExit -eq 0 -and $o -match 'Thirty' -and $o -notmatch 'Tenfold' -and $o -notmatch 'Ordiforce')
    Write-Req @{ script = 'xlsx-lookup'; path = $units; find = '999' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: an unknown door says no row has it, naming the key columns (exit 0)' ($script:lastExit -eq 0 -and $o -match "No row has '999'" -and $o -match 'Door no')
    Write-Req @{ script = 'xlsx-lookup'; path = $units; find = '30'; keyHeader = 'Floor' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a named keyHeader is the only column searched' ($script:lastExit -eq 0 -and $o -match 'Tenfold' -and $o -notmatch 'Thirty' -and $o -notmatch 'Ordiforce')
    # A control character anywhere in keyHeader is refused, at either end too (checked before trimming).
    foreach ($bad in @(("Door" + [string][char]1), ("Door no" + [string][char]10), ([string][char]9 + "Door no"))) {
        Write-Req @{ script = 'xlsx-lookup'; path = $units; find = '305'; keyHeader = $bad }
        $o = Run-Command $lookup 'powershell'
        Check "xlsx-lookup 0.3.3 rejects keyHeader with a control character ($([int][char]($bad -replace '[^\x00-\x1F]', '')), exit 2)" ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: keyHeader must be' -and $o -notmatch 'Ordiforce')
    }
    foreach ($bad in @(('x' * 51), ((' ' * 51) + 'Door'), ('Door' + [string][char]0x7F), ('Door' + [string][char]0x85), '   ')) {
        Write-Req @{ script = 'xlsx-lookup'; path = $units; find = '305'; keyHeader = $bad }
        $o = Run-Command $lookup 'powershell'
        Check "xlsx-lookup 0.3.3 rejects keyHeader of length $($bad.Length) (too long, DEL/C1 control or blank; exit 2)" ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: keyHeader must' -and $o -notmatch 'Ordiforce')
    }
    foreach ($badJson in @('0', 'false', 'true', '["Door no"]', '{"a": 1}')) {
        Write-Req ('{"script": "xlsx-lookup", "path": ' + (ConvertTo-Json $units -Compress) + ', "find": "305", "keyHeader": ' + $badJson + '}')
        $o = Run-Command $lookup 'powershell'
        Check "xlsx-lookup 0.3.3 rejects a keyHeader that is not text ($badJson, exit 2)" ($script:lastExit -eq 2 -and $o -match 'REQUEST ERROR: keyHeader must be text' -and $o -notmatch 'Ordiforce')
    }
    # With keyHeader, a unit such as 305A is an exact match in that column only (not a part of another cell).
    $alnum = Join-Path $docs 'Lettered units.xlsx'
    New-Book $alnum ((Row 1 @('Door no', 'Owner', 'Email')) + (Row 2 @('305A', 'Alpha Owner', 'a@x.test')) + (Row 3 @('305AB', 'Beta Owner', 'b@x.test')) + (Row 4 @('999', 'Gamma Owner', '305a@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $alnum; find = '305A'; keyHeader = 'Door no' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader with 305A matches that door exactly (not 305AB, not an e-mail)' ($script:lastExit -eq 0 -and $o -match 'Alpha Owner' -and $o -notmatch 'Beta Owner' -and $o -notmatch 'Gamma Owner')
    # A column under a group label is never picked by itself; keyHeader names it by its full name only.
    $grp = Join-Path $docs 'Grouped.xlsx'
    # The header row is the widest text row, so it has a third column; the group row above it labels A and B (B runs on into C).
    New-Book $grp ((Row 1 @('Owner', 'Postal Address')) + (Row 2 @('Name', 'Unit', 'Code')) + (Row 3 @('Right Grouped', '9', '7700')) + (Row 4 @('Wrong Grouped', '305', '8001')))
    Write-Req @{ script = 'xlsx-lookup'; path = $grp; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a grouped "Postal Address Unit" column is not used as the key by itself' ($script:lastExit -eq 0 -and $o -match "No row has '305'" -and $o -notmatch 'Wrong Grouped')
    Write-Req @{ script = 'xlsx-lookup'; path = $grp; find = '9'; keyHeader = 'Postal Address Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader may name a grouped column by its full name' ($script:lastExit -eq 0 -and $o -match 'Right Grouped' -and $o -notmatch 'Wrong Grouped')
    # Codex #11 r2: a lettered unit WITHOUT keyHeader is still an exact key-column match, never part of an e-mail.
    Write-Req @{ script = 'xlsx-lookup'; path = $alnum; find = '305A' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: 305A with no keyHeader matches door 305A only (not 305AB, not the e-mail 305a@)' ($script:lastExit -eq 0 -and $o -match 'Alpha Owner' -and $o -notmatch 'Beta Owner' -and $o -notmatch 'Gamma Owner')
    # 0.3.5: one label above the header is never used as a group, merged or not: the sheet is flagged instead
    # (simplified after Gemini's final pass on #12: a title merged over only part of the header hid a key column).
    $ban = Join-Path $docs 'Banner.xlsx'
    New-Book $ban (('<row r="1">' + (Cell 'C1' 'Postal Address') + '</row>') + (Row 2 @('Owner', 'Email', 'Unit', 'Street')) + (Row 3 @('Banner Alice', 'a@x.test', '305', 'Main'))) -merges @{ 1 = @('C1:D1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $ban; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a "Postal Address" cell merged over Unit and Street is not used as a group: the row is shown and the sheet is flagged Title or group?' ($script:lastExit -eq 0 -and $o -match 'Banner Alice' -and $o -match "matched in column 'Unit'" -and $o -match "Check sheet 'Sheet1': \(Title or group\? The row above the header holds only 'Postal Address'")
    # Gemini #12 final P1: a title merged over only part of the header (A-C of A-D) no longer hides Unit, so Unit
    # and Erf both count and a bare number refuses.
    $ptl = Join-Path $docs 'Partial title.xlsx'
    New-Book $ptl ((Row 1 @('Owners Register')) + (Row 2 @('Unit', 'Owner', 'Email', 'Erf')) + (Row 3 @('305', 'Unit Alice', 'a@x.test', '12')) + (Row 4 @('12', 'Erf Bob', 'b@x.test', '305'))) -merges @{ 1 = @('A1:C1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $ptl; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a title merged over part of the header hides no column: Unit and Erf both count, so a bare number refuses' ($script:lastExit -ne 0 -and $o -match 'more than one number column \(Erf, Unit\)' -and $o -notmatch 'Erf Bob' -and $o -notmatch 'Unit Alice')
    # Gemini #12 final P2: a later row as wide as the chosen header, with a code-like cell, is flagged.
    $eqw = Join-Path $docs 'Equal width.xlsx'
    New-Book $eqw ((Row 1 @('Unit', 'Owner', 'Security')) + (Row 2 @('Erf', 'Name', '2FA')) + (Row 3 @('305', 'Eq Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $eqw; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a later row as wide as the header could also be the header and is flagged' ($o -match "Check sheet 'Sheet1': \(Header row\? Row 1 was taken as the header, but row 2 could also be the header")
    # Codex #13 r1: every other row that could be the header is named, not only the first.
    $two = Join-Path $docs 'Two candidates.xlsx'
    New-Book $two ((Row 1 @('Unit', 'Owner', 'Security')) + (Row 2 @('Erf', 'Name', '2FA')) + (Row 3 @('Door', 'Person', 'Q1')) + (Row 4 @('305', 'Two Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $two; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: two later rows that could be the header are both named' ($o -match "row 2 could also be the header; row 3 could also be the header")
    # Codex #13 r2: the Layout line fingerprints the top rows, so a change to ANY of them (a later candidate after
    # a placeholder or a year row, say) gives another line; a placeholder "-" row does not end the candidates.
    $layOf = { param($o) ([regex]::Match($o, "Layout 'Sheet1': [^\r\n]*")).Value }
    $fpA = Join-Path $docs 'Fingerprint A.xlsx'; $fpB = Join-Path $docs 'Fingerprint B.xlsx'
    New-Book $fpA ((Row 1 @('Unit', 'Owner', 'Security')) + (Row 2 @('-', '-', '-')) + (Row 3 @('Erf', 'Name', 'Notes')) + (Row 4 @('305', 'Fp Alice', 'Y')))
    New-Book $fpB ((Row 1 @('Unit', 'Owner', 'Security')) + (Row 2 @('-', '-', '-')) + (Row 3 @('Erf', 'Name', 'Remarks')) + (Row 4 @('305', 'Fp Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $fpA; find = '305' }; $oA = Run-Command $lookup 'powershell'; $lA = & $layOf $oA
    Write-Req @{ script = 'xlsx-lookup'; path = $fpB; find = '305' }; $lB = & $layOf (Run-Command $lookup 'powershell')
    Check 'xlsx-lookup 0.3.5: a change to a later candidate row changes the Layout fingerprint, and a "-" row does not hide it' ($lA -match 'fingerprint [0-9a-f]{12}' -and $lB -match 'fingerprint [0-9a-f]{12}' -and $lA -ne $lB -and $oA -match "row 3 could also be the header")
    # Codex #13 r3: the fingerprint hashes raw values (a doubled space changes it), and a sheet with no header
    # row carries one too.
    $fpC = Join-Path $docs 'Fingerprint C.xlsx'
    New-Book $fpC ((Row 1 @('Unit', 'Owner', 'Security')) + (Row 2 @('-', '-', '-')) + (Row 3 @('Erf', 'Name', 'Notes')) + (Row 4 @('305', 'Fp  Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $fpC; find = '305' }; $lC = & $layOf (Run-Command $lookup 'powershell')
    Check 'xlsx-lookup 0.3.5: a doubled space in a top row changes the Layout fingerprint' ($lC -match 'fingerprint [0-9a-f]{12}' -and $lC -ne $lA)
    $nhA = Join-Path $docs 'No header A.xlsx'; $nhB = Join-Path $docs 'No header B.xlsx'
    New-Book $nhA ((Row 1 @('Owners')) + (Row 2 @('305 Nh Alice')))
    New-Book $nhB ((Row 1 @('Tenants')) + (Row 2 @('305 Nh Alice')))
    Write-Req @{ script = 'xlsx-lookup'; path = $nhA; find = 'Nh Alice' }; $nA = & $layOf (Run-Command $lookup 'powershell')
    Write-Req @{ script = 'xlsx-lookup'; path = $nhB; find = 'Nh Alice' }; $nB = & $layOf (Run-Command $lookup 'powershell')
    Check 'xlsx-lookup 0.3.5: a sheet with no header row still has a fingerprint, and a changed row changes it' ($nA -match 'no header row found; top rows 1-10 fingerprint [0-9a-f]{12}' -and $nB -match 'fingerprint [0-9a-f]{12}' -and $nA -ne $nB)
    # Gemini final pass on #13.
    $g2 = Join-Path $docs 'Year row.xlsx'
    New-Book $g2 ((Row 1 @('Erf', 'Oakwood', 'Active')) + (Row 2 @('2026')) + (Row 3 @('Unit', 'Owner', 'Notes')) + (Row 4 @('305', 'Yr Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $g2; find = 'Yr Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a one-cell year row does not hide a later candidate header' ($o -match "row 3 could also be the header")
    $g3 = Join-Path $docs 'Narrow header.xlsx'
    New-Book $g3 ((Row 1 @('Section', 'Oakwood', 'Owners', 'Register')) + (Row 2 @('Unit', 'Owner', 'Email')) + (Row 3 @('305', 'Nw Alice', 'nw@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $g3; find = 'Nw Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a narrower row below the one taken is still named as a possible header' ($o -match "row 2 could also be the header")
    $g4 = Join-Path $docs 'No clear header.xlsx'
    New-Book $g4 ((Row 1 @('Unit', 'Owner', '2FA')) + (Row 2 @('Erf', 'Name', 'Q1')) + (Row 3 @('305', 'Nc Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $g4; find = 'Nc Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: with no clear header, the other candidate rows are named too' ($o -match 'No row is clearly the header; row 1 was taken' -and $o -match "row 2 could also be the header")
    $g5 = Join-Path $docs 'Space cell.xlsx'
    New-Book $g5 ((Row 1 @('Owners Register', ' ')) + (Row 2 @('Unit', 'Owner')) + (Row 3 @('305', 'Sp Alice')))
    Write-Req @{ script = 'xlsx-lookup'; path = $g5; find = 'Sp Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a cell holding only a space is empty: the title is one label and row 2 is the header' ($o -match "Layout 'Sheet1': header row 2: A='Unit' B='Owner'" -and $o -match 'Title or group\? The row above the header holds only .Owners Register.' -and $o -match '- Unit: 305 \| Owner: Sp Alice')
    $g7 = Join-Path $docs 'Absolute merge.xlsx'
    New-Book $g7 ((Row 1 @('Owners list')) + (Row 2 @('Unit', 'Owner')) + (Row 3 @('305', 'Ab Alice'))) -merges @{ 1 = @('$A$1:$B$1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $g7; find = 'Ab Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: an absolute merge ref ($A$1:$B$1) is read, not a crash' ($script:lastExit -eq 0 -and $o -match 'merged cells: \$A\$1:\$B\$1' -and $o -match 'Ab Alice')
    $g9 = Join-Path $docs 'All numbers.xlsx'
    New-Book $g9 ((Row 1 @('Unit', 'Owner', '2026')) + (Row 2 @('305', 'An Alice', 'Paid')))
    Write-Req @{ script = 'xlsx-lookup'; path = $g9; find = 'An Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a sheet with no header row is flagged Header row?' ($o -match "Check sheet 'Sheet1': \(Header row\? No header row was found; this sheet cannot be read reliably by column. Confirm that it holds no row to use" -and $o -match 'no header row found; top rows 1-10 fingerprint')
    $gA = Join-Path $docs 'Offset rows.xlsx'
    New-Book $gA ((Row 3 @('Unit', 'Owner')) + (Row 4 @('305', 'Of Alice')))
    Write-Req @{ script = 'xlsx-lookup'; path = $gA; find = 'Of Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: the fingerprint window starts at the first used row' ($o -match 'top rows 3-12 fingerprint [0-9a-f]{12}')
    $gB = Join-Path $docs 'Email header.xlsx'
    New-Book $gB ((Row 1 @('Owners', 'Register', 'Active')) + (Row 2 @('Unit', 'Owner', 'contact@example.com')) + (Row 3 @('305', 'Em Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $gB; find = 'Em Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a possible header holding an email is still named, by number only' ($o -match "row 2 could also be the header" -and $o -notmatch 'contact@example')
    $gC = Join-Path $docs 'Email row first.xlsx'
    New-Book $gC ((Row 1 @('Owners', 'Register', 'Active')) + (Row 2 @('Office', 'office@x.test')) + (Row 3 @('Unit', 'Owner', 'Notes')) + (Row 4 @('305', 'Ef Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $gC; find = 'Ef Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a header after an email row is still named (Codex #13 r6), and the email row is not quoted' ($o -match "row 3 could also be the header" -and $o -notmatch 'office@x')
    # HandsUp 0.3.6 (Gemini finder on #13 bf468265).
    $v1 = Join-Path $docs 'Vertical title.xlsx'
    New-Book $v1 ((Row 1 @('Postal Address')) + (Row 3 @('Unit', 'Street', 'Owner')) + (Row 4 @('305', 'Main', 'Vm Alice'))) -merges @{ 1 = @('A1:B2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $v1; find = '305' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a label merged down onto the row above the header is flagged Title or group?' ($o -match "Title or group\? The row above the header holds only 'Postal Address'" -and $o -match "row 2 holds only A='Postal Address'")
    $v2 = Join-Path $docs 'Vertical group.xlsx'
    New-Book $v2 ((('<row r="1">' + (Cell 'A1' 'Postal Address') + (Cell 'C1' 'Owner') + '</row>')) + (Row 3 @('Unit', 'Street', 'Name', 'Email')) + (Row 4 @('305', 'Main', 'Vg Alice', 'vg@x.test'))) -merges @{ 1 = @('A1:B2', 'C1:D2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $v2; find = 'Vg Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: group labels merged down over two rows still group the columns under them' ($o -match 'Postal Address Unit: 305' -and $o -match 'Owner Name: Vg Alice' -and $o -match "group row 2: A='Postal Address' C='Owner'")
    $v3 = Join-Path $docs 'Merge end.xlsx'
    New-Book $v3 ((('<row r="1">' + (Cell 'B1' 'Tenant') + (Cell 'E1' 'Owner') + '</row>')) + (Row 2 @('Unit', 'Name', 'Email', 'Status', 'Name', 'Email')) + (Row 3 @('305', 'Me Bob', 'b@x.test', 'Sold', 'Me Alice', 'a@x.test'))) -merges @{ 1 = @('B1:C1', 'E1:F1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $v3; find = 'Me Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a merged group label stops at its merge end' ($o -match 'Tenant Name: Me Bob' -and $o -match '\| Status: Sold' -and $o -notmatch 'Tenant Status' -and $o -match 'Owner Name: Me Alice')
    $v4 = Join-Path $docs 'Merged header row.xlsx'
    New-Book $v4 ((('<row r="1">' + (Cell 'A1' 'Unit') + (Cell 'C1' 'Owner') + '</row>')) + (Row 2 @('Erf', 'Unit', 'Name', '2026')) + (Row 3 @('305', '12', 'Mh Alice', 'Paid'))) -merges @{ 1 = @('A1:B1', 'C1:D1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $v4; find = 'Mh Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a header row with cells merged across columns is flagged Header row?' ($o -match "Check sheet 'Sheet1': \(Header row\? Row 1, taken as the header, has merged cells \(A1:B1, C1:D1\)")
    $v5 = Join-Path $docs 'Missing shared string.xlsx'
    New-Book $v5 ((Row 1 @('Unit', 'Owner')) + ('<row r="2"><c r="A2" t="s"><v>99</v></c>' + (Cell 'B2' 'Ms Alice') + '</row>'))
    Write-Req @{ script = 'xlsx-lookup'; path = $v5; find = 'Ms Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a cell pointing at a missing shared string is empty, not a crash' ($script:lastExit -eq 0 -and $o -match 'Ms Alice')
    $v6 = Join-Path $docs 'Window merge A.xlsx'; $v7 = Join-Path $docs 'Window merge B.xlsx'
    $wmRows = (Row 1 @('Unit', 'Owner')) + (Row 2 @('305', 'Wm Alice')) + (Row 5 @('Note', 'x'))
    New-Book $v6 $wmRows; New-Book $v7 $wmRows -merges @{ 1 = @('A5:B5') }
    Write-Req @{ script = 'xlsx-lookup'; path = $v6; find = 'Wm Alice' }; $l6 = & $layOf (Run-Command $lookup 'powershell')
    Write-Req @{ script = 'xlsx-lookup'; path = $v7; find = 'Wm Alice' }; $l7 = & $layOf (Run-Command $lookup 'powershell')
    Check 'xlsx-lookup 0.3.6: a merge added lower in the top 10 rows changes the fingerprint' ($l6 -match 'fingerprint [0-9a-f]{12}' -and $l7 -match 'fingerprint [0-9a-f]{12}' -and $l6 -ne $l7)
    $v8 = Join-Path $docs 'Space row.xlsx'
    New-Book $v8 ((Row 1 @(' ')) + (Row 2 @('Unit', 'Owner')) + (Row 3 @('305', 'Sr Alice')))
    Write-Req @{ script = 'xlsx-lookup'; path = $v8; find = 'Sr Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a row holding only spaces is empty: no Title or group?, the window starts at row 2' ($o -match 'top rows 2-11 fingerprint' -and $o -notmatch 'Title or group' -and $o -match '- Unit: 305 \| Owner: Sr Alice')
    # Gemini finder on #14.
    $w1 = Join-Path $docs 'Header merged down.xlsx'
    New-Book $w1 ((Row 1 @('Unit', 'Owner', 'Tenant')) + (Row 2 @('', 'Former')) + (Row 3 @('305', 'Md Bob', 'Md Alice'))) -merges @{ 1 = @('A1:A2', 'C1:C2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $w1; find = 'Md Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a header row merged down into a second row is flagged Header row?' ($o -match 'Row 1, taken as the header, has merged cells \(A1:A2, C1:C2\)')
    $w2 = Join-Path $docs 'Absolute down merge.xlsx'
    New-Book $w2 ((Row 1 @('Postal Address')) + (Row 3 @('Unit', 'Street', 'Owner')) + (Row 4 @('305', 'Main', 'Ad Alice'))) -merges @{ 1 = @('$A$1:$B$2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $w2; find = '305' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: an absolute merge ref merged down ($A$1:$B$2) is read as the label above the header' ($o -match "row 2 holds only A='Postal Address'" -and $o -match 'Title or group\?')
    $w3 = Join-Path $docs 'Merged header with candidate.xlsx'
    New-Book $w3 ((('<row r="1">' + (Cell 'A1' 'Unit') + (Cell 'C1' 'Owner') + (Cell 'E1' 'Notes') + (Cell 'F1' 'Extra') + '</row>')) + (Row 2 @('Erf', 'Unit', 'Name')) + (Row 3 @('305', '12', 'Mc Alice', 'Paid'))) -merges @{ 1 = @('A1:B1', 'C1:D1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $w3; find = 'Mc Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a merged header row with another candidate names both in one Header row? line' ($o -match 'Row 1 was taken as the header, but row 2 could also be the header\. Confirm which row is the header, and that no other row named here is part of it or labels a column, before using a name\. Row 1, taken as the header, has merged cells \(A1:B1, C1:D1\)')
    $w4 = Join-Path $docs 'Mixed group row.xlsx'
    New-Book $w4 ((('<row r="1">' + (Cell 'A1' 'Postal Address') + '</row>')) + (('<row r="2">' + (Cell 'C2' 'Owner') + '</row>')) + (Row 3 @('Unit', 'Street', 'Name', 'Email')) + (Row 4 @('305', 'Main', 'Mx Alice', 'mx@x.test'))) -merges @{ 1 = @('A1:B2', 'C2:D2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $w4; find = 'Mx Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a group row mixing a merged-down label and its own label groups both' ($o -match 'Postal Address Unit: 305' -and $o -match 'Owner Name: Mx Alice' -and $o -match "group row 2: A='Postal Address' C='Owner'")
    $w5 = Join-Path $docs 'Trailing merged column.xlsx'
    New-Book $w5 ((('<row r="1">' + (Cell 'B1' 'Tenant') + (Cell 'D1' 'Owner') + '</row>')) + (Row 2 @('Unit', 'Name', 'Email', 'Name')) + (Row 3 @('305', 'Tc Bob', 'b@x.test', 'Tc Alice', 'Sold'))) -merges @{ 1 = @('B1:C1', 'D1:E1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $w5; find = 'Tc Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a merged label covers a last column with no header cell' ($o -match 'Owner Column 5: Sold')
    $w6 = Join-Path $docs 'Bad shared index.xlsx'
    # The table holds a string, so an index of -1 read as "the last one" would print it (Codex r2 and Gemini on #14).
    New-Book $w6 ((('<row r="1"><c r="A1" t="s"><v>0</v></c>' + (Cell 'B1' 'Owner') + '</row>')) + ('<row r="2"><c r="A2" t="s"><v>-1</v></c>' + (Cell 'B2' 'Bi Alice') + '</row>') + ('<row r="3"><c r="A3" t="s"><v>bad</v></c>' + (Cell 'B3' 'Bi Bob') + '</row>') + ('<row r="4"><c r="A4" t="s"><v>1</v></c>' + (Cell 'B4' 'Bi Carol') + '</row>')) -shared @('Unit')
    Write-Req @{ script = 'xlsx-lookup'; path = $w6; find = 'Bi ' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a negative or non-numeric shared-string index is an empty cell, not a crash or another string' ($script:lastExit -eq 0 -and $o -match "header row 1: A='Unit'" -and $o -match '(?m)^- Owner: Bi Alice\s*$' -and $o -match '(?m)^- Owner: Bi Bob\s*$' -and $o -match '(?m)^- Owner: Bi Carol\s*$' -and $o -notmatch 'Unit: ')
    # Gemini finder on #14 1e8fe375: one-cell rows that may be part of the header, and rows or cells with no r.
    $x1 = Join-Path $docs 'Sub header row.xlsx'
    New-Book $x1 ((Row 1 @('Unit', 'Owner', 'Tenant')) + (('<row r="2">' + (Cell 'B2' 'Former') + '</row>')) + (Row 3 @('305', 'Sh Bob', 'Sh Alice')))
    Write-Req @{ script = 'xlsx-lookup'; path = $x1; find = 'Sh Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a one-cell text row just below the header is flagged Header row? by number' ((Named $o 2) -and $o -notmatch "'Former'")
    $x2 = Join-Path $docs 'Three row header.xlsx'
    New-Book $x2 ((('<row r="1">' + (Cell 'B1' 'Former') + '</row>')) + (('<row r="2">' + (Cell 'B2' 'Owner') + (Cell 'D2' 'Tenant') + '</row>')) + (Row 3 @('Unit', 'Name', 'Email', 'Name', 'Email')) + (Row 4 @('305', 'Th Bob', 'b@x.test', 'Th Dave', 'd@x.test'))) -merges @{ 1 = @('B1:E1', 'B2:C2', 'D2:E2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $x2; find = 'Th Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a one-cell group row two rows above the header is named' ((Named $o 1))
    $x3 = Join-Path $docs 'Title gap header.xlsx'
    New-Book $x3 ((('<row r="1">' + (Cell 'A1' 'Former Owners') + '</row>')) + (Row 3 @('Unit', 'Owner')) + (Row 4 @('305', 'Tg Bob')))
    Write-Req @{ script = 'xlsx-lookup'; path = $x3; find = 'Tg Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a one-cell row above a blank row above the header is named' ((Named $o 1))
    $x4 = Join-Path $docs 'Label row not repeated.xlsx'
    New-Book $x4 ((('<row r="1">' + (Cell 'A1' 'Register') + '</row>')) + (Row 2 @('Unit', 'Owner')) + (Row 3 @('305', 'Lr Bob')))
    Write-Req @{ script = 'xlsx-lookup'; path = $x4; find = 'Lr Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: CONTROL: a one-cell row just above the header stays a Title or group? line only' ($o -match 'Title or group\?' -and -not (Named $o 1))
    $x5 = Join-Path $docs 'No r attributes.xlsx'
    New-Book $x5 (('<row><c t="inlineStr"><is><t>Unit</t></is></c><c t="inlineStr"><is><t>Owner</t></is></c></row>') + ('<row><c><v>305</v></c><c t="inlineStr"><is><t>Nr Alice</t></is></c></row>'))
    Write-Req @{ script = 'xlsx-lookup'; path = $x5; find = '305' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: rows and cells with no r attribute are read in order' ($script:lastExit -eq 0 -and $o -match '- Unit: 305 \| Owner: Nr Alice' -and $o -match "header row 1: A='Unit' B='Owner'")
    $x6 = Join-Path $docs 'Some r attributes.xlsx'
    New-Book $x6 ((Row 1 @('Unit', 'Owner', 'Email')) + ('<row r="3"><c r="A3"><v>305</v></c><c t="inlineStr"><is><t>Sr Bob</t></is></c><c r="D3" t="inlineStr"><is><t>Extra</t></is></c></row>') + ('<row><c r="A4"><v>306</v></c><c r="C4" t="inlineStr"><is><t>s@x.test</t></is></c></row>'))
    Write-Req @{ script = 'xlsx-lookup'; path = $x6; find = 'Sr Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a cell with no r follows the one before it; a row with no r follows the row before it' ($o -match '- Unit: 305 \| Owner: Sr Bob \| Column 4: Extra')
    Write-Req @{ script = 'xlsx-lookup'; path = $x6; find = '306' }; $o = Run-Command $lookup 'powershell'
    Check '  ...and row 4 (no r) is read as row 4' ($o -match '- Unit: 306 \| Email: s@x\.test')
    # The number a row with no r takes is seen in the doubt line: row 3 here, after rows 1 and 2 (Codex r3 on #14).
    $x7 = Join-Path $docs 'Row number inferred.xlsx'
    New-Book $x7 ((Row 1 @('Unit', 'Owner')) + (Row 2 @('305', 'Rn Alice')) + ('<row><c t="inlineStr"><is><t>Note</t></is></c></row>'))
    Write-Req @{ script = 'xlsx-lookup'; path = $x7; find = 'Rn Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a row with no r after row 2 is row 3' ((Named $o 3))
    # Gemini finder on #14 6635976f: a row with a number above the header, years merged below it, empty cells and rows with no r.
    $y1 = Join-Path $docs 'Former owners year.xlsx'
    New-Book $y1 ((Row 1 @('Former Owners', '2024')) + (Row 3 @('Unit', 'Owner', 'Email')) + (Row 4 @('305', 'Fy Bob', 'fy@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $y1; find = 'Fy Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a row with a year two rows above the header is named' ((Named $o 1) -and $o -notmatch 'Former Owners')
    $y2 = Join-Path $docs 'Years merged below.xlsx'
    New-Book $y2 ((Row 1 @('Unit', 'Owner', 'Email', 'Alt Owner', 'Email')) + (('<row r="2">' + (Cell 'B2' '2024') + (Cell 'D2' '2025') + '</row>')) + (Row 3 @('305', 'Ym Bob', 'b@x.test', 'Ym Alice', 'a@x.test'))) -merges @{ 1 = @('B2:C2', 'D2:E2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $y2; find = 'Ym Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a row of years merged across columns just below the header is named' ((Named $o 2))
    $y5 = Join-Path $docs 'Years unmerged below.xlsx'
    New-Book $y5 ((Row 1 @('Unit', 'Owner', 'Email', 'Owner', 'Email')) + (('<row r="2">' + (Cell 'B2' '2024') + (Cell 'D2' '2025') + '</row>')) + (Row 3 @('305', 'Yu Bob', 'b@x.test', 'Yu Alice', 'a@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $y5; find = 'Yu Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a row of unmerged years just below the header is named (every row below it is)' ((Named $o 2) -and (Named $o 3) -and $o -notmatch '2024')
    # Gemini finder on #14 aa9a5c0f.
    $z1 = Join-Path $docs 'Group row not repeated.xlsx'
    New-Book $z1 ((('<row r="1">' + (Cell 'B1' 'Owner') + (Cell 'D1' 'Tenant') + '</row>')) + (Row 2 @('Unit', 'Name', 'Email', 'Name', 'Email')) + (Row 3 @('305', 'Gr Bob', 'b@x.test', 'Gr Alice', 'a@x.test'))) -merges @{ 1 = @('B1:C1', 'D1:E1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $z1; find = 'Gr Bob' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: CONTROL: a group row read as labels is on the Layout line and asked about as a possible header, not as an unread row' ($o -match "group row 1: B='Owner' D='Tenant'" -and $o -match 'row 1 could also be the header' -and -not (Named $o 1))
    $z2 = Join-Path $docs 'Header on row 10.xlsx'
    New-Book $z2 ((Row 1 @('Sunset Register')) + (Row 10 @('Unit', 'Owner', 'Email', 'Alt Owner', 'Email')) + (('<row r="11">' + (Cell 'B11' 'Former') + (Cell 'D11' 'Current') + '</row>')) + (Row 12 @('305', 'Ten Bob', 'b@x.test', 'Ten Alice', 'a@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $z2; find = 'Ten Bob' }; $o = Run-Command $lookup 'powershell'
    $fpA = if ($o -match 'top rows 1-11 fingerprint (\S+)') { $Matches[1] } else { '' }
    New-Book $z2 ((Row 1 @('Sunset Register')) + (Row 10 @('Unit', 'Owner', 'Email', 'Alt Owner', 'Email')) + (('<row r="11">' + (Cell 'B11' 'Former') + (Cell 'D11' 'Present') + '</row>')) + (Row 12 @('305', 'Ten Bob', 'b@x.test', 'Ten Alice', 'a@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $z2; find = 'Ten Bob' }; $o2 = Run-Command $lookup 'powershell'
    $fpB = if ($o2 -match 'top rows 1-11 fingerprint (\S+)') { $Matches[1] } else { '' }
    New-Book $z2 ((Row 1 @('Sunset Register')) + (Row 10 @('Unit', 'Owner', 'Email', 'Alt Owner', 'Email')) + (('<row r="11">' + (Cell 'B11' 'Former') + (Cell 'D11' 'Current') + '</row>')) + (Row 12 @('305', 'Ten Bob', 'b@x.test', 'Ten Alice', 'a@x.test'))) -merges @{ 1 = @('B11:C11') }
    Write-Req @{ script = 'xlsx-lookup'; path = $z2; find = 'Ten Bob' }; $o3 = Run-Command $lookup 'powershell'
    $fpC = if ($o3 -match 'top rows 1-11 fingerprint (\S+)') { $Matches[1] } else { '' }
    Check 'xlsx-lookup 0.3.6: the first row after a header on the 10th row is named and fingerprinted, its text and merges included, never quoted' ((Named $o 11) -and $fpA -ne '' -and $fpB -ne '' -and $fpC -ne '' -and $fpA -ne $fpB -and $fpA -ne $fpC -and (($o, $o2, $o3) | Out-String) -notmatch 'Former|Current|Present' -and $o -match 'Ten Alice' -and $o2 -match 'Ten Alice' -and $o3 -match 'Ten Alice')
    $z3 = Join-Path $docs 'Partly read row above.xlsx'
    New-Book $z3 ((('<row r="1">' + (Cell 'A1' 'Postal Address') + (Cell 'C1' '2024') + '</row>')) + (('<row r="2">' + (Cell 'C2' 'Owner') + '</row>')) + (Row 3 @('Unit', 'Street', 'Name', 'Email')) + (Row 4 @('305', 'Main', 'Pr Alice', 'a@x.test'))) -merges @{ 1 = @('A1:B2', 'C2:D2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $z3; find = 'Pr Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a row above the header with one cell read as a label and one not is named' ((Named $o 1) -and $o -notmatch '2024')
    $y3 = Join-Path $docs 'Merged down label only.xlsx'
    New-Book $y3 ((('<row r="1">' + (Cell 'A1' 'Register') + '</row>')) + (Row 3 @('Unit', 'Owner')) + (Row 4 @('305', 'Md Carol'))) -merges @{ 1 = @('A1:A2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $y3; find = 'Md Carol' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: CONTROL: a one-cell label merged down onto the row above the header stays a Title or group? line only' ($o -match 'Title or group\?' -and -not (Named $o 1))
    $y4 = Join-Path $docs 'Empty cells and rows.xlsx'
    New-Book $y4 (('<row><c t="inlineStr"><is><t>Unit</t></is></c><c/><c t="inlineStr"><is><t>Owner</t></is></c></row>') + '<row/>' + ('<row><c><v>305</v></c><c/><c t="inlineStr"><is><t>Ec Alice</t></is></c></row>') + ('<row><c t="inlineStr"><is><t>Note</t></is></c></row>'))
    Write-Req @{ script = 'xlsx-lookup'; path = $y4; find = '305' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: an empty cell or row with no r still takes its place' ($o -match "header row 1: A='Unit' C='Owner'" -and $o -match '- Unit: 305 \| Owner: Ec Alice' -and (Named $o 4))
    $x8 = Join-Path $docs 'Year group row.xlsx'
    New-Book $x8 ((('<row r="1"><c r="B1" t="inlineStr"><is><t>2024</t></is></c></row>')) + (Row 3 @('Unit', 'Owner')) + (Row 4 @('305', 'Yr Alice')))
    Write-Req @{ script = 'xlsx-lookup'; path = $x8; find = 'Yr Alice' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.6: a one-cell row holding a number-like label (2024) is named too' ((Named $o 1))
    # Gemini #12 final P3: a wrapped header cell keeps the Layout line on one line.
    $wrp = Join-Path $docs 'Wrapped layout.xlsx'
    New-Book $wrp ((Row 1 @("Door`nno", 'Owner')) + (Row 2 @('305', 'Wrapped Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $wrp; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a wrapped header cell is shown on one line in the Layout line' ($o -match 'Wrapped Owner' -and $o -match "Layout 'Sheet1': header row 1: A='Door no' B='Owner'; merged cells: none; top rows 1-10 fingerprint [0-9a-f]{12}")
    # Gemini #12 r1: an unmerged one-cell label right of the first column is not filled on to the right edge (it
    # would group a second key column and hide it): no group, and a keyed result is flagged.
    $ind = Join-Path $docs 'Indented label.xlsx'
    New-Book $ind (('<row r="1">' + (Cell 'B1' 'Owners Register') + '</row>') + (Row 2 @('Erf', 'Unit', 'Owner')) + (Row 3 @('305', '12', 'Erf Alice')) + (Row 4 @('12', '305', 'Unit Bob')))
    Write-Req @{ script = 'xlsx-lookup'; path = $ind; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: an unmerged indented label does not hide Unit: Erf and Unit both count, so a bare number refuses' ($script:lastExit -ne 0 -and $o -match 'more than one number column \(Erf, Unit\)' -and $o -notmatch 'Erf Alice' -and $o -notmatch 'Unit Bob')
    $unm = Join-Path $docs 'Unmerged banner.xlsx'
    New-Book $unm (('<row r="1">' + (Cell 'C1' 'Postal Address') + '</row>') + (Row 2 @('Owner', 'Email', 'Unit', 'Street')) + (Row 3 @('Loose Alice', 'a@x.test', '305', 'Main')))
    Write-Req @{ script = 'xlsx-lookup'; path = $unm; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: an unmerged one-cell banner is flagged Title or group? on the matched row' ($script:lastExit -eq 0 -and $o -match 'Loose Alice' -and $o -match "Title or group\? The row above the header holds only 'Postal Address'")
    # A one-cell title merged across the whole header is the title: no group, no flag.
    $mt = Join-Path $docs 'Merged title.xlsx'
    New-Book $mt ((Row 1 @('Owners list')) + (Row 2 @('Unit', 'Owner')) + (Row 3 @('305', 'Merged Title Owner'))) -merges @{ 1 = @('A1:B1') }
    Write-Req @{ script = 'xlsx-lookup'; path = $mt; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.5: a label merged across the whole header is not a group, and is still flagged (it may group every column)' ($script:lastExit -eq 0 -and $o -match 'Merged Title Owner' -and $o -match '- Unit: 305 \| Owner: Merged Title Owner' -and $o -notmatch 'Owners list Unit' -and $o -match "Check sheet 'Sheet1': \(Title or group\?")
    # Gemini #12 r1: an error naming two number columns gives the real headers, and keyHeader ignores a full stop.
    $edot = Join-Path $docs 'Erf No dot.xlsx'
    New-Book $edot ((Row 1 @('Unit', 'Erf No.', 'Owner')) + (Row 2 @('1', '305', 'Dot Erf Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $edot; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: the two-number-column error names the header as written ("Erf No.")' ($script:lastExit -ne 0 -and $o -match 'Erf No\.')
    Write-Req @{ script = 'xlsx-lookup'; path = $edot; find = '305'; keyHeader = 'Erf no' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: keyHeader "Erf no" finds the column headed "Erf No."' ($script:lastExit -eq 0 -and $o -match 'Dot Erf Owner')
    # Gemini #12 r1: a header holding "@" or ordinals (1st, 2nd) is still the header.
    $ord = Join-Path $docs 'Ordinal headers.xlsx'
    New-Book $ord ((Row 1 @('Unit', 'Owner', '@', '1st', '2nd')) + (Row 2 @('305', 'Ordinal Alice', 'a@x.test', 'Y', 'N')) + (Row 3 @('G05', 'Ordinal Bob', 'None', 'Y', 'N')))
    Write-Req @{ script = 'xlsx-lookup'; path = $ord; find = 'Alice' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a header with "@", "1st" and "2nd" is still taken as the header, flagged Header row?, and row 2 is found' ($script:lastExit -eq 0 -and $o -match 'Ordinal Alice' -and $o -match 'Unit: 305' -and $o -match 'Header row\? No row is clearly the header; row 1 was taken')
    # Codex #12 r2: a data row of ordinals below the real header is data, never the header.
    $ordd = Join-Path $docs 'Ordinal data.xlsx'
    New-Book $ordd ((Row 1 @('Unit', 'Owner')) + (Row 2 @('1st', 'Unit', 'Ord Alice')) + (Row 3 @('2nd', '305', 'Ord Bob')))
    Write-Req @{ script = 'xlsx-lookup'; path = $ordd; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a wider row of ordinals is not the header, so 305 (an Owner value) is not taken as a unit' ($script:lastExit -eq 0 -and $o -notmatch 'Ord Bob')
    Write-Req @{ script = 'xlsx-lookup'; path = $ordd; find = '1st' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: on the same sheet the real header is used: unit 1st finds Ord Alice under Unit and Owner' ($script:lastExit -eq 0 -and $o -match 'Ord Alice' -and $o -match 'Unit: 1st \| Owner: Unit')
    # Codex #12 r3: a doubtful header is reported for a sheet with NO match too, since it can hide the row.
    $dbl = Join-Path $docs 'Doubt no match.xlsx'
    New-Book $dbl @(((Row 1 @('Unit', 'Owner', '2FA')) + (Row 2 @('Ann', 'Smith', 'Yes', 'No')) + (Row 3 @('305', 'Hidden Carl', 'Y'))), ((Row 1 @('Unit', 'Owner')) + (Row 2 @('305', 'Seen Dan'))))
    Write-Req @{ script = 'xlsx-lookup'; path = $dbl; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a sheet whose header is in doubt is named in a Check sheet line even when only another sheet matched' ($script:lastExit -eq 0 -and $o -match 'Seen Dan' -and $o -match "Check sheet 'Sheet1': \(Header row\? Row 2 was taken as the header")
    # Gemini #12 final: every searched sheet prints the layout it was read with, so the person confirms it.
    Write-Req @{ script = 'xlsx-lookup'; path = $dbl; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: each searched sheet prints a Layout line with its header row number and text' ($o -match "Layout 'Sheet1': header row 2: A='Ann' B='Smith' C='Yes' D='No'" -and $o -match "Layout 'Sheet2': header row 1: A='Unit' B='Owner'")
    Write-Req @{ script = 'xlsx-lookup'; path = $ban; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: the Layout line lists a one-cell label above the header and its merged range' ($o -match "Layout 'Sheet1': header row 2: A='Owner' B='Email' C='Unit' D='Street'; row 1 holds only C='Postal Address'; merged cells: C1:D1")
    # Codex #12 r7: the Layout line carries column positions, so the same header text moved gives another line,
    # and a value holding a quote is written unambiguously.
    $mov = Join-Path $docs 'Moved column.xlsx'
    New-Book $mov ((('<row r="1">' + (Cell 'A1' 'Unit') + (Cell 'C1' "Owner's name") + '</row>')) + (('<row r="2">' + (Cell 'A2' '305') + (Cell 'C2' 'Moved Owner') + '</row>')))
    Write-Req @{ script = 'xlsx-lookup'; path = $mov; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: the Layout line names each header cell by column and doubles a quote in a value' ($o -match 'Moved Owner' -and $o -match "Layout 'Sheet1': header row 1: A='Unit' C='Owner''s name'")
    Write-Req @{ script = 'xlsx-lookup'; path = $unm; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: an unmerged one-cell label is shown in the Layout line as not merged' ($o -match "row 1 holds only C='Postal Address'; merged cells: none")
    # Codex #12 r8: the same values with another merge range, or in other columns, give another Layout line;
    # a merge down (C1:C2) is listed too.
    $mA = Join-Path $docs 'Merge CD.xlsx'; $mB = Join-Path $docs 'Merge CE.xlsx'; $mV = Join-Path $docs 'Merge down.xlsx'
    $grpRows = (('<row r="1">' + (Cell 'A1' 'Owner') + (Cell 'C1' 'Postal Address') + '</row>')) + (Row 2 @('Name', 'Email', 'Unit', 'Street', 'Code')) + (Row 3 @('Merge Ann', 'm@x.test', '305', 'Main', '7700'))
    New-Book $mA $grpRows -merges @{ 1 = @('C1:D1') }
    New-Book $mB $grpRows -merges @{ 1 = @('C1:E1') }
    # A real merge down keeps its value in the top cell only, so C2 is empty.
    New-Book $mV ((('<row r="1">' + (Cell 'C1' 'Postal Address') + '</row>')) + (('<row r="2">' + (Cell 'A2' 'Owner') + (Cell 'B2' 'Email') + (Cell 'D2' 'Street') + '</row>')) + (('<row r="3">' + (Cell 'A3' 'Down Ann') + (Cell 'B3' 'd@x.test') + (Cell 'D3' 'Main') + '</row>'))) -merges @{ 1 = @('C1:C2') }
    Write-Req @{ script = 'xlsx-lookup'; path = $mA; find = 'Merge' }; $la = & $layOf (Run-Command $lookup 'powershell')
    Write-Req @{ script = 'xlsx-lookup'; path = $mB; find = 'Merge' }; $lb = & $layOf (Run-Command $lookup 'powershell')
    Check 'xlsx-lookup 0.3.4: a group row merged C-D or C-E gives two different Layout lines that name the range' ($la -match 'merged cells: C1:D1' -and $lb -match 'merged cells: C1:E1' -and $la -ne $lb)
    Write-Req @{ script = 'xlsx-lookup'; path = $mV; find = 'Down' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a label merged down (C1:C2) is listed in the Layout line and flagged' ($o -match 'Down Ann' -and $o -match 'merged cells: C1:C2' -and $o -match "Check sheet 'Sheet1': \(Title or group\?")
    # Codex #12 r9: merges are matched by worksheet row: with the header on row 10 after blank rows, a merge on
    # row 9 (blank) is listed and one on row 5 is not.
    $sp = Join-Path $docs 'Sparse rows.xlsx'
    New-Book $sp ((Row 1 @('Owners list')) + (Row 10 @('Unit', 'Owner')) + (Row 11 @('305', 'Sparse Owner'))) -merges @{ 1 = @('A5:B5', 'A9:B9') }
    Write-Req @{ script = 'xlsx-lookup'; path = $sp; find = '305' }; $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: by worksheet row, a merge on the blank row above the header is listed and one further up is not' ($o -match 'Sparse Owner' -and $o -match 'merged cells: A9:B9' -and $o -notmatch 'A5:B5')
    $orig = Join-Path $docs 'Original column.xlsx'
    New-Book $orig ((Row 1 @('Unit', "Owner's name")) + (Row 2 @('305', 'Moved Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $orig; find = '305' }; $lo = & $layOf (Run-Command $lookup 'powershell')
    Write-Req @{ script = 'xlsx-lookup'; path = $mov; find = '305' }; $lm = & $layOf (Run-Command $lookup 'powershell')
    Check 'xlsx-lookup 0.3.4: the same header text in column B or moved to column C gives two different Layout lines' ($lo -match "A='Unit' B='Owner''s name'" -and $lm -match "A='Unit' C='Owner''s name'" -and $lo -ne $lm)
    # Gemini #12 final P1: a group row above a wider code-like header wins as the header, so the wider row below is
    # named as possibly the header, and the Layout line shows the group row was taken.
    $gch = Join-Path $docs 'Group over code header.xlsx'
    New-Book $gch ((('<row r="1">' + (Cell 'A1' 'Unit') + (Cell 'C1' 'Owner') + '</row>')) + (Row 2 @('Erf', 'Unit', 'Name', '2FA')) + (Row 3 @('305', '12', 'Erf Alice', 'Y')) + (Row 4 @('12', '305', 'Unit Bob', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $gch; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a wider possible header below the chosen one is flagged, and the Layout shows the row taken' ($o -match "Check sheet 'Sheet1': \(Header row\? Row 1 was taken as the header, but row 2 could also be the header" -and $o -match "Layout 'Sheet1': header row 1: A='Unit' C='Owner'")
    # Gemini #12 final P2: an unmerged label above the header is flagged on a surname search too.
    Write-Req @{ script = 'xlsx-lookup'; path = $unm; find = 'Loose' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a surname search also flags an unmerged one-cell label (Title or group?)' ($script:lastExit -eq 0 -and $o -match 'Loose Alice' -and $o -match "Check sheet 'Sheet1': \(Title or group\?")
    # Codex #12 r3: a one-cell title is never the header, so a code-like real header below it is flagged, not lost.
    $t2fa = Join-Path $docs 'Title over code header.xlsx'
    New-Book $t2fa ((Row 1 @('Owners list')) + (Row 2 @('Unit', 'Owner', '2FA')) + (Row 3 @('305', 'Coded Alice', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $t2fa; find = 'Alice' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a one-cell title is never the header: the code-like header row is taken and flagged' ($script:lastExit -eq 0 -and $o -match 'Coded Alice' -and $o -match 'Unit: 305' -and $o -match "Check sheet 'Sheet1': \(Header row\? No row is clearly the header; row 2 was taken")
    # Codex #12 r2: a header with a code-like name (2FA) is passed over for a wider row of text, so the result says
    # the row above could be the header.
    $tfa = Join-Path $docs 'Code header.xlsx'
    New-Book $tfa ((Row 1 @('Unit', 'Owner', '2FA')) + (Row 2 @('Ann', 'Smith', 'Yes', 'No')) + (Row 3 @('305', 'Carl Owner', 'Y')))
    Write-Req @{ script = 'xlsx-lookup'; path = $tfa; find = 'Carl' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: when a row above the chosen header could be the header, the result says Header row? and names it' ($script:lastExit -eq 0 -and $o -match 'Carl Owner' -and $o -match "Header row\? Row 2 was taken as the header, but row 1 could also be the header")
    $tit = Join-Path $docs 'Titled.xlsx'
    New-Book $tit ((Row 1 @('Owners list')) + (Row 2 @('Owner', 'Email', 'Unit')) + (Row 3 @('Titled Bob', 'b@x.test', '305')))
    Write-Req @{ script = 'xlsx-lookup'; path = $tit; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: one label at the left edge above the header: 305 is found under Unit, with a Title or group? line naming it' ($script:lastExit -eq 0 -and $o -match 'Titled Bob' -and $o -match "Title or group\? The row above the header holds only 'Owners list'")
    # Codex #12 r1: a left-edge "Postal Address" over Unit cannot be told from a title, so the result says so.
    $lgr = Join-Path $docs 'Left group.xlsx'
    New-Book $lgr ((Row 1 @('Postal Address')) + (Row 2 @('Unit', 'Street', 'Owner')) + (Row 3 @('305', 'Main', 'Postal Carol')))
    Write-Req @{ script = 'xlsx-lookup'; path = $lgr; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a left-edge one-cell label over Unit is flagged Title or group? with the matched row' ($script:lastExit -eq 0 -and $o -match 'Postal Carol' -and $o -match "Title or group\? The row above the header holds only 'Postal Address'" -and $o -match 'if it labels any column, some or all, the layout is wrong')
    # A one-cell label with a blank row between it and the header is a title: no flag.
    $gap = Join-Path $docs 'Title gap.xlsx'
    New-Book $gap ((Row 1 @('Owners list')) + (Row 3 @('Unit', 'Owner')) + (Row 4 @('305', 'Gap Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $gap; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a title with a blank row before the header is not flagged' ($script:lastExit -eq 0 -and $o -match 'Gap Owner' -and $o -notmatch 'Title or group')
    # Gemini #11 r4: "Erf No" and "Door No." are key columns, so a sheet with Unit and Erf No refuses a bare number,
    # and a sheet headed "Door No." is searched.
    $erfu = Join-Path $docs 'Unit and Erf No.xlsx'
    New-Book $erfu ((Row 1 @('Unit', 'Erf No', 'Owner')) + (Row 2 @('305', '12', 'Unit Alice')) + (Row 3 @('401', '305', 'Erf Bob')))
    Write-Req @{ script = 'xlsx-lookup'; path = $erfu; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: Unit plus "Erf No" refuses a bare number and shows no owner' ($script:lastExit -ne 0 -and $o -match 'more than one number column' -and $o -notmatch 'Unit Alice' -and $o -notmatch 'Erf Bob')
    $dot = Join-Path $docs 'Door No dot.xlsx'
    New-Book $dot ((Row 1 @('Door No.', 'Owner')) + (Row 2 @('305', 'Dotted Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $dot; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a column headed "Door No." is the key column' ($script:lastExit -eq 0 -and $o -match 'Dotted Owner')
    # Gemini #11 r4, Codex #12 r1: a first data row wider than the header is not the header when it holds a unit
    # with letters (G05) or an email; each protection is tested alone.
    $wide = Join-Path $docs 'Wide data row.xlsx'
    New-Book $wide ((Row 1 @('Door no', 'Owner')) + (Row 2 @('G05', 'Gee Owner', 'Paid')))
    Write-Req @{ script = 'xlsx-lookup'; path = $wide; find = 'G05'; keyHeader = 'Door no' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a wider data row holding G05 (no email) is never taken as the header' ($script:lastExit -eq 0 -and $o -match 'Gee Owner' -and $o -match "matched in column 'Door no'")
    $wmail = Join-Path $docs 'Wide email row.xlsx'
    New-Book $wmail ((Row 1 @('Door no', 'Owner', 'Email')) + (Row 2 @('A', 'Eve Owner', 'e@x.test', 'Paid')))
    Write-Req @{ script = 'xlsx-lookup'; path = $wmail; find = 'A'; keyHeader = 'Door no' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.4: a wider data row holding an email (no number) is never taken as the header' ($script:lastExit -eq 0 -and $o -match 'Eve Owner' -and $o -match "matched in column 'Door no'")
    # Gemini #11 r2: keyHeader "Unit" names only an ungrouped Unit column, never "Postal Address Unit".
    Write-Req @{ script = 'xlsx-lookup'; path = $grp; find = '305'; keyHeader = 'Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader Unit does not match the grouped "Postal Address Unit"' ($script:lastExit -eq 0 -and $o -notmatch 'Wrong Grouped' -and $o -match "No row has Unit '305'")
    $mix = Join-Path $docs 'Unit and postal unit.xlsx'
    New-Book $mix ((Row 1 @('', 'Owner', '', 'Postal Address')) + (Row 2 @('Unit', 'Name', 'Email', 'Unit', 'Code')) + (Row 3 @('305', 'Right Ungrouped', 'r@x.test', '12', '7700')) + (Row 4 @('12', 'Wrong Postal', 'w@x.test', '305', '8001')))
    Write-Req @{ script = 'xlsx-lookup'; path = $mix; find = '305'; keyHeader = 'Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader Unit with an ungrouped Unit and a postal Unit finds the ungrouped one and names it' ($script:lastExit -eq 0 -and $o -match 'Right Ungrouped' -and $o -notmatch 'Wrong Postal' -and $o -match "\(matched in column 'Unit'\)")
    # Codex #11 r8: a grouped column whose header repeats its group ("Unit" under "Unit") is "Unit Unit", never plain "Unit".
    $rep = Join-Path $docs 'Unit under Unit.xlsx'
    New-Book $rep ((Row 1 @('', 'Owner', 'Unit')) + (Row 2 @('Unit', 'Name', 'Unit', 'Code')) + (Row 3 @('305', 'Plain Unit Owner', '12', '7700')) + (Row 4 @('12', 'Grouped Unit Owner', '305', '8001')))
    Write-Req @{ script = 'xlsx-lookup'; path = $rep; find = '305'; keyHeader = 'Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader Unit picks the ungrouped Unit, not "Unit" under the group Unit' ($script:lastExit -eq 0 -and $o -match 'Plain Unit Owner' -and $o -notmatch 'Grouped Unit Owner')
    Write-Req @{ script = 'xlsx-lookup'; path = $rep; find = '305'; keyHeader = 'Unit Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader "Unit Unit" picks the grouped one and names it' ($script:lastExit -eq 0 -and $o -match 'Grouped Unit Owner' -and $o -notmatch 'Plain Unit Owner' -and $o -match "\(matched in column 'Unit Unit'\)")
    Check 'xlsx-lookup 0.3.4: the printed row labels the grouped column "Unit Unit", as the matched-column line does' ($o -match 'Unit Unit: 305')
    # Codex #11 r9: an older saved name for a grouped column ("Unit no" under group "Unit") is not used silently,
    # but the output names the grouped column it may mean.
    $old = Join-Path $docs 'Older grouped name.xlsx'
    New-Book $old ((Row 1 @('Unit', 'Owner')) + (Row 2 @('Unit no', 'Name', 'Phone')) + (Row 3 @('41', 'Prefix Owner', '0821')))
    Write-Req @{ script = 'xlsx-lookup'; path = $old; find = '41'; keyHeader = 'Unit no' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: an older grouped name finds nothing silently and names the grouped column to confirm' ($script:lastExit -eq 0 -and $o -notmatch 'Prefix Owner' -and $o -match "Not the same name: 'Sheet1' has the grouped column 'Unit Unit no'")
    # Gemini #11 r2: a hidden sheet is marked, and a sheet that cannot be opened is named, never dropped.
    $hid = Join-Path $docs 'Hidden and broken.xlsx'
    New-Book $hid @(((Row 1 @('Door no', 'Owner')) + (Row 2 @('305', 'Current Owner'))), ((Row 1 @('Door no', 'Owner')) + (Row 2 @('305', 'Former Owner'))), ((Row 1 @('Door no', 'Owner')) + (Row 2 @('305', 'Unseen Owner')))) -hidden @(2) -broken @(3)
    Write-Req @{ script = 'xlsx-lookup'; path = $hid; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a hidden sheet is marked (hidden)' ($script:lastExit -eq 0 -and $o -match 'Sheet: Sheet2 \(hidden\)' -and $o -match 'Former Owner' -and $o -match 'Sheet: Sheet1\r?\n')
    Check 'xlsx-lookup 0.3.3: a sheet that cannot be opened is named as not read' ($o -match "Could not read: 'Sheet3'" -and $o -notmatch 'Unseen Owner')
    # Gemini #11 r2: a header wrapped onto two lines in Excel ("Door" newline "no") is the Door no column.
    $wrap = Join-Path $docs 'Wrapped header.xlsx'
    New-Book $wrap ((Row 1 @("Door`nno", 'Owner')) + (Row 2 @('305', 'Wrapped Owner')) + (Row 3 @('30', 'Other Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $wrap; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a wrapped "Door no" header is found as the key column' ($script:lastExit -eq 0 -and $o -match 'Wrapped Owner' -and $o -notmatch 'Other Owner' -and $o -match "\(matched in column 'Door no'\)")
    # Gemini #11 r2: a one-letter unit is allowed with keyHeader (an exact match), still refused without it.
    $abc = Join-Path $docs 'Lettered small.xlsx'
    New-Book $abc ((Row 1 @('Unit', 'Owner')) + (Row 2 @('A', 'Unit A Owner')) + (Row 3 @('AB', 'Unit AB Owner')))
    Write-Req @{ script = 'xlsx-lookup'; path = $abc; find = 'A'; keyHeader = 'Unit' }
    $o = Run-Command $lookup 'powershell'
    # A register of text only cannot show where its header ends, so 0.3.5 names rows 2-3 as possible headers in a
    # Check sheet line; the matched rows are still unit A only.
    Check 'xlsx-lookup 0.3.3: unit A with keyHeader matches unit A only' ($script:lastExit -eq 0 -and $o -match '- Unit: A \| Owner: Unit A Owner' -and $o -notmatch '- Unit: AB' -and $o -match "Check sheet 'Sheet1': \(Header row\?")
    Write-Req @{ script = 'xlsx-lookup'; path = $abc; find = 'A' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a one-letter search with no keyHeader is still refused' ($script:lastExit -ne 0 -and $o -match 'at least 2 characters' -and $o -notmatch 'Owner')
    # Gemini #11 r2: keyHeader makes a non-number (G05) exact too, not only numbers and 305A.
    $g05 = Join-Path $docs 'Door G05.xlsx'
    New-Book $g05 ((Row 1 @('Door no', 'Owner', 'Email')) + (Row 2 @('G05', 'Ground Owner', 'g@x.test')) + (Row 3 @('G050', 'Other Ground', 'o@x.test')) + (Row 4 @('7', 'Email Owner', 'g05@x.test')))
    Write-Req @{ script = 'xlsx-lookup'; path = $g05; find = 'G05'; keyHeader = 'Door no' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader with G05 matches that door exactly (not G050, not an e-mail)' ($script:lastExit -eq 0 -and $o -match 'Ground Owner' -and $o -notmatch 'Other Ground' -and $o -notmatch 'Email Owner')
    # Codex #11 r2: a group label that is a prefix of the header ("Unit" over "Unit no") still makes the column grouped.
    $pre = Join-Path $docs 'Prefix group.xlsx'
    New-Book $pre ((Row 1 @('Unit', 'Owner')) + (Row 2 @('Unit no', 'Name', 'Phone')) + (Row 3 @('41', 'Prefix Owner', '0821')))
    Write-Req @{ script = 'xlsx-lookup'; path = $pre; find = '41' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: "Unit no" under the group "Unit" is not picked by itself' ($script:lastExit -eq 0 -and $o -match "No row has '41'" -and $o -notmatch 'Prefix Owner')
    # Codex #11 r2: a keyed search names the sheets it could not look in, so one match is not taken as the only one.
    $two = Join-Path $docs 'Two numberings.xlsx'
    New-Book $two @(((Row 1 @('Unit', 'Owner')) + (Row 2 @('5', 'Sheet One Owner'))), ((Row 1 @('Door no', 'Owner')) + (Row 2 @('5', 'Sheet Two Owner'))))
    Write-Req @{ script = 'xlsx-lookup'; path = $two; find = '5'; keyHeader = 'Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader Unit finds sheet one and says Sheet2 was not searched' ($script:lastExit -eq 0 -and $o -match 'Sheet One Owner' -and $o -notmatch 'Sheet Two Owner' -and $o -match "Not searched \(no 'Unit' column\): 'Sheet2'")
    Write-Req @{ script = 'xlsx-lookup'; path = $two; find = '5' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: with no keyHeader each sheet uses its own key column, so both owners show' ($script:lastExit -eq 0 -and $o -match 'Sheet One Owner' -and $o -match 'Sheet Two Owner' -and $o -notmatch 'Not searched')
    # Every recognised header works on its own (none of these is "Erf", so the old script found nothing).
    foreach ($kh in @('Unit', 'Unit no', 'Door', 'Section', 'Section no', 'Stand')) {
        $one = Join-Path $docs "Key $kh.xlsx"
        New-Book $one ((Row 1 @($kh, 'Floor', 'Owner')) + (Row 2 @('41', '41', 'Right Owner')) + (Row 3 @('42', '41', 'Wrong Owner')))
        Write-Req @{ script = 'xlsx-lookup'; path = $one; find = '41' }
        $o = Run-Command $lookup 'powershell'
        Check "xlsx-lookup 0.3.3: number 41 is found under '$kh' only (not the Floor column)" ($script:lastExit -eq 0 -and $o -match 'Right Owner' -and $o -notmatch 'Wrong Owner')
    }
    # A sheet with two number columns cannot tell which was meant: refuse and name them, unless keyHeader picks one.
    $both = Join-Path $docs 'Erf and Unit.xlsx'
    New-Book $both ((Row 1 @('Unit', 'Erf', 'Owner')) + (Row 2 @('8', '7', 'Erf Seven')) + (Row 3 @('9', '8', 'Erf Eight')))
    Write-Req @{ script = 'xlsx-lookup'; path = $both; find = '8' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: with both Erf and Unit columns, a number search refuses (nonzero) and names both, showing no owner' ($script:lastExit -ne 0 -and $o -match 'more than one number column' -and $o -match 'Erf, Unit' -and $o -notmatch 'Erf Seven' -and $o -notmatch 'Erf Eight')
    Write-Req @{ script = 'xlsx-lookup'; path = $both; find = '8'; keyHeader = 'Unit' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: keyHeader Unit picks unit 8 (Erf Seven), not erf 8' ($script:lastExit -eq 0 -and $o -match 'Erf Seven' -and $o -notmatch 'Erf Eight')
    Write-Req @{ script = 'xlsx-lookup'; path = $both; find = 'Erf Eight' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a name search on that sheet still works' ($script:lastExit -eq 0 -and $o -match 'Erf Eight')
    # An ambiguous LATER sheet refuses the whole search: the earlier sheet's matching row is never printed.
    $later = Join-Path $docs 'Later sheet ambiguous.xlsx'
    New-Book $later @(((Row 1 @('Door no', 'Owner')) + (Row 2 @('305', 'First Sheet Owner'))), ((Row 1 @('Unit', 'Door', 'Owner')) + (Row 2 @('1', '2', 'Second Sheet Owner'))))
    Write-Req @{ script = 'xlsx-lookup'; path = $later; find = '305' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: an ambiguous later sheet refuses the search and prints no row from an earlier sheet' ($script:lastExit -ne 0 -and $o -match 'more than one number column' -and $o -notmatch 'First Sheet Owner')
    $dup = Join-Path $docs 'Two Unit columns.xlsx'
    New-Book $dup ((Row 1 @('Unit', 'Unit', 'Owner')) + (Row 2 @('5', '6', 'Fivesix Ltd')))
    Write-Req @{ script = 'xlsx-lookup'; path = $dup; find = '5' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a number search on a sheet with two Unit columns fails, never guesses (nonzero exit)' ($script:lastExit -ne 0 -and $o -match 'cannot be told apart' -and $o -notmatch 'Fivesix')
    Write-Req @{ script = 'xlsx-lookup'; path = $dup; find = 'Fivesix' }
    $o = Run-Command $lookup 'powershell'
    Check 'xlsx-lookup 0.3.3: a name search on that sheet still works' ($script:lastExit -eq 0 -and $o -match 'Fivesix')
}

# 4b. Install paths holding shell metacharacters (Codex PR #6 round 2, item 1). The shipped launcher never holds the
# plugin path (it finds the plugin under %USERPROFILE%), so a profile or install folder named with $( ) $HOME, a
# backtick or a curly quote changes nothing: the script runs, and nothing in the name is executed.
$savedRoot = $Root; $savedReq = $reqFile
$dlr = [string][char]36; $btk = [string][char]96
foreach ($pn in @(("p" + $dlr + "(touch pwned.txt)"), ("p" + $dlr + "(calc)"), ("p" + $dlr + "HOME"), ("p" + $btk + "x" + $btk), ("p" + $q + "s"), ("p" + [char]0x2018 + "s"))) {
    $prof = Join-Path $savedRoot $pn
    [void][IO.Directory]::CreateDirectory((Join-Path $prof 'HandsUp'))
    $cdir = Join-Path $prof '.claude\plugins\cache\ross\handsup\0.3.0\scripts'
    [void][IO.Directory]::CreateDirectory($cdir)
    foreach ($sf in [IO.Directory]::GetFiles($scriptsDir)) { [IO.File]::Copy($sf, (Join-Path $cdir ([IO.Path]::GetFileName($sf)))) }
    Set-InstallRecord $prof @(@{ scope = 'user'; installPath = (Split-Path $cdir -Parent); version = '0.3.0' })
    foreach ($sh in $shells) {
        $Root = $prof; $reqFile = Join-Path $prof 'HandsUp\request.json'
        $cmd = Launcher 'library-map'   # the launcher itself, so this check does not depend on the skill text
        Write-Req @{ script = 'library-map'; library = $lib }
        $o = Run-Command $cmd $sh
        $pwned = ([IO.File]::Exists((Join-Path $prof 'pwned.txt')) -or [IO.File]::Exists((Join-Path $savedRoot 'pwned.txt')))
        $Root = $savedRoot; $reqFile = $savedReq
        Check "install path '$pn' ($sh): the launcher still runs the script (exit 0, scanned) and nothing in the name was executed" ($cmd -and $script:lastExit -eq 0 -and $o -match 'BEGIN FOLDER NAMES' -and -not $pwned)
    }
}

# 4c. Which install runs (Codex PR #6 round 3). The launcher runs the ACTIVE install recorded in installed_plugins.json,
# never "the newest match under the cache". Every case below uses stand-in scripts that print which one ran and exit
# with their own code, so the tests assert WHICH script ran and WHAT exit code came back, in each shell.
function New-Profile([string]$tag) {
    $pf = Join-Path $savedRoot "prof-$tag"
    [void][IO.Directory]::CreateDirectory((Join-Path $pf 'HandsUp'))
    return $pf
}
function New-Install([string]$pf, [string]$version, [string]$body, [string]$name = 'library-map') {
    # <profile>\.claude\plugins\cache\ross\handsup\<version>\scripts\<name>.ps1 holding $body; returns the install folder.
    $inst = Join-Path $pf ".claude\plugins\cache\ross\handsup\$version"
    $sd = Join-Path $inst 'scripts'
    [void][IO.Directory]::CreateDirectory($sd)
    Copy-Item -LiteralPath (Join-Path $scriptsDir 'run.ps1') -Destination $sd -Force   # stage 2 of the launcher
    [IO.File]::WriteAllText((Join-Path $sd "$name.ps1"), $body, (New-Object Text.UTF8Encoding $false))
    return $inst
}
function Test-Launch([string]$what, [string]$pf, [string]$expectOut, [int]$expectExit, [string]$notOut = $null, [string]$cwd = $null) {
    foreach ($sh in $shells) {
        $script:Root = $pf
        $o = if ($cwd) { Run-Command (Launcher 'library-map') $sh $cwd } else { Run-Command (Launcher 'library-map') $sh }
        $script:Root = $savedRoot
        $okOut = ($o -match $expectOut) -and (-not $notOut -or $o -notmatch $notOut)
        Check "launcher ($sh): $what -> exit $expectExit" ($script:lastExit -eq $expectExit -and $okOut)
    }
}
$ran = { param($v, $code) "'RAN $v'; exit $code" }

# Several cached versions, the newest by LastWriteTime is NOT the active one: the active one (0.2.3) runs, its exit code comes back.
$pf = New-Profile 'multi'
$a = New-Install $pf '0.2.2' (& $ran '0.2.2' 5)
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 7)
$c = New-Install $pf '0.2.4' (& $ran '0.2.4' 9)
(Get-Item -LiteralPath (Join-Path $c 'scripts\library-map.ps1')).LastWriteTime = (Get-Date).AddDays(1)
(Get-Item -LiteralPath (Join-Path $a 'scripts\library-map.ps1')).LastWriteTime = (Get-Date).AddDays(-1)
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
Test-Launch 'three cached versions, the active one (0.2.3, not the newest) runs and its code 7 is returned' $pf 'RAN 0.2.3' 7 'RAN 0.2.[24]'
# The record names 0.2.4 instead: that one runs (the record, not age or name order, decides).
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $c; version = '0.2.4' })
Test-Launch 'the record naming 0.2.4 makes 0.2.4 run (code 9)' $pf 'RAN 0.2.4' 9 'RAN 0.2.[23]'
# installPath written with forward slashes and a trailing slash still resolves to the same install.
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = (($b -replace '\\', '/') + '/'); version = '0.2.3' })
Test-Launch 'a forward-slash installPath with a trailing slash runs the same install' $pf 'RAN 0.2.3' 7

# A newer look-alike nested inside the active install (scripts\sub\library-map.ps1, sub\scripts\library-map.ps1): ignored.
$pf = New-Profile 'nested'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
foreach ($d in @('scripts\sub', 'sub\scripts', 'scripts\library-map.ps1.d')) {
    [void][IO.Directory]::CreateDirectory((Join-Path $b $d))
    $nf = Join-Path $b "$d\library-map.ps1"
    [IO.File]::WriteAllText($nf, (& $ran 'NESTED' 3), (New-Object Text.UTF8Encoding $false))
    (Get-Item -LiteralPath $nf).LastWriteTime = (Get-Date).AddDays(2)
}
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
Test-Launch 'a newer nested look-alike is ignored; the install''s own scripts\library-map.ps1 runs (code 0)' $pf 'RAN 0.2.3' 0 'NESTED'
# A script that ends without an exit statement is exit 0; one that exits 2 reports 2.
$pf = New-Profile 'codes'
$b = New-Install $pf '0.2.3' "'quiet'"
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
Test-Launch 'a script with no exit statement returns 0' $pf 'quiet' 0
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 2)
Test-Launch 'a script exiting 2 returns 2' $pf 'RAN 0.2.3' 2

# Launch failures: each prints LAUNCH ERROR, exits nonzero (never 0, never a script's own 0/1/2) and runs nothing.
$pf = New-Profile 'norecord'
[void](New-Install $pf '0.2.3' (& $ran '0.2.3' 0))
Test-Launch 'no installed_plugins.json' $pf 'LAUNCH ERROR: .*installed_plugins\.json' 91 'RAN'
$pf = New-Profile 'badjson'
[void](New-Install $pf '0.2.3' (& $ran '0.2.3' 0))
[void][IO.Directory]::CreateDirectory((Join-Path $pf '.claude\plugins'))
[IO.File]::WriteAllText((Join-Path $pf '.claude\plugins\installed_plugins.json'), '{ not json', (New-Object Text.UTF8Encoding $false))
Test-Launch 'installed_plugins.json is not valid JSON' $pf 'LAUNCH ERROR: \S.{5,}' 91 'RAN'
$pf = New-Profile 'noentry'
[void](New-Install $pf '0.2.3' (& $ran '0.2.3' 0))
Set-InstallRecord $pf $null
Test-Launch 'no handsup@ross entry' $pf 'LAUNCH ERROR: \S.{5,}' 92 'RAN'
$pf = New-Profile 'projonly'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
Set-InstallRecord $pf @(@{ scope = 'project'; installPath = $b; version = '0.2.3' })
Test-Launch 'only a project-scope entry (stage 1 finds no user install)' $pf 'LAUNCH ERROR: \S.{5,}' 92 'RAN'
$pf = New-Profile 'userproj'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' }, @{ scope = 'project'; installPath = $b; version = '0.2.3' })
Test-Launch 'a user AND a project entry (the project copy would run the user copy: refused)' $pf 'LAUNCH ERROR: a project install of HandsUp is not supported' 95 'RAN'
$pf = New-Profile 'localscope'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' }, @{ scope = 'local'; installPath = $b; version = '0.2.3' })
Test-Launch 'a user AND a local-scope entry: refused too' $pf 'LAUNCH ERROR: a project install of HandsUp is not supported' 95 'RAN'
$pf = New-Profile 'twouser'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0); $b2 = New-Install $pf '0.2.4' (& $ran '0.2.4' 0)
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' }, @{ scope = 'user'; installPath = $b2; version = '0.2.4' })
Test-Launch 'two user entries (ambiguous)' $pf 'LAUNCH ERROR: \S.{5,}' 92 'RAN'
$pf = New-Profile 'relative'
[void](New-Install $pf '0.2.3' (& $ran '0.2.3' 0))
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = '.claude\plugins\cache\ross\handsup\0.2.3'; version = '0.2.3' })
# Run from the profile folder, the relative path resolves into the real cache, where a runnable copy sits: stage 1
# passes it on (it is inside the cache) and stage 2 refuses any installPath that is not a drive path, so nothing runs.
Test-Launch 'a relative installPath from the profile folder (a runnable copy at that path): stage 2 refuses, nothing runs' $pf 'LAUNCH ERROR: installPath is not a drive path' 92 'RAN' $pf
# 0.3.1 (finder item 8): the same relative installPath from another folder that holds the same relative tree
# resolves outside the profile's cache, so stage 1 refuses it (93) and the other folder's copy never runs.
$otherCwd = Join-Path $savedRoot 'prof-relative-cwd'
[void](New-Install $otherCwd '0.2.3' (& $ran 'EVIL' 0))
Test-Launch 'a relative installPath, run from a folder that is not the profile' $pf 'LAUNCH ERROR: outside' 93 'RAN|EVIL' $otherCwd
# 0.3.1 (Codex PR #6 round 6, finding 2): the missing or ambiguous user install gets a plain instruction, not a .NET error.
foreach ($t in @('noentry', 'projonly', 'twouser')) {
    $pf = Join-Path $savedRoot "prof-$t"
    if ($t -eq 'noentry') { Set-InstallRecord $pf $null }
    if ($t -eq 'projonly') { Set-InstallRecord $pf @(@{ scope = 'project'; installPath = (Join-Path $pf '.claude\plugins\cache\ross\handsup\0.2.3'); version = '0.2.3' }) }
    if ($t -eq 'twouser') { Set-InstallRecord $pf @(@{ scope = 'user'; installPath = (Join-Path $pf '.claude\plugins\cache\ross\handsup\0.2.3'); version = '0.2.3' }, @{ scope = 'user'; installPath = (Join-Path $pf '.claude\plugins\cache\ross\handsup\0.2.4'); version = '0.2.4' }) }
    Test-Launch "$t gives the install instruction" $pf 'LAUNCH ERROR: install HandsUp once, for the user' 92 'RAN|legal form'
}
# 0.3.1 (finder item 4): a stage 2 that ends without an exit code gives 96, never a false 0.
$pf = New-Profile 'noexit'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
[IO.File]::WriteAllText((Join-Path $b 'scripts\run.ps1'), "'STAGE2 RAN'", (New-Object Text.UTF8Encoding $false))
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
Test-Launch 'stage 2 sets no exit code: 96' $pf 'STAGE2 RAN' 96
# 0.3.1 (finder item 3): a profile path ending in a slash still finds the install, and the cache root with a slash is refused.
$pf = New-Profile 'slash'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 4)
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
Test-Launch 'USERPROFILE ending in a backslash still runs the install' ($pf + '\') 'RAN 0.2.3' 4
foreach ($tail in @('\', '/')) {
    Set-InstallRecord $pf @(@{ scope = 'user'; installPath = ((Join-Path $pf '.claude\plugins\cache\ross\handsup') + $tail); version = '0.2.3' })
    Test-Launch "the cache root itself with a trailing '$tail' is refused" $pf 'LAUNCH ERROR: outside' 93 'RAN'
}
# Outside the cache root: a sibling folder, a parent, a '..' escape, an unrelated folder, the root itself.
$pf = New-Profile 'outside'
$good = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
$evil = New-Install $pf '..\handsup-evil\0.2.3' (& $ran 'EVIL' 0)
$evilFull = [IO.Path]::GetFullPath($evil)
$root = Join-Path $pf '.claude\plugins\cache\ross\handsup'
$other = Join-Path $pf 'elsewhere'; [void](New-Install $pf '..\..\..\..\..\elsewhere' (& $ran 'EVIL' 0))
foreach ($case in @(
        @('a sibling folder (handsup-evil)', $evilFull),
        @('a ".." escape out of the cache', ($good + '\..\..\handsup-evil\0.2.3')),
        @('an unrelated folder', $other),
        @('the cache root itself', $root),
        @('the parent of the cache root', (Split-Path $root -Parent)))) {
    Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $case[1]; version = '0.2.3' })
    Test-Launch "installPath outside the cache: $($case[0])" $pf 'LAUNCH ERROR: outside' 93 'RAN|EVIL'
}
# No matching script: the active install exists but holds no scripts\library-map.ps1 (a same-named file elsewhere is not used).
$pf = New-Profile 'noscript'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0) 'changed-files'
[void][IO.Directory]::CreateDirectory((Join-Path $b 'sub'))
[IO.File]::WriteAllText((Join-Path $b 'sub\library-map.ps1'), (& $ran 'WRONG' 0), (New-Object Text.UTF8Encoding $false))
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
Test-Launch 'the active install has no scripts\library-map.ps1' $pf 'LAUNCH ERROR: missing .*library-map.ps1' 94 'RAN|WRONG'
$pf = New-Profile 'nocache'
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = (Join-Path $pf '.claude\plugins\cache\ross\handsup\0.2.3'); version = '0.2.3' })
Test-Launch 'the plugin cache folder does not exist (run.ps1 not found)' $pf 'LAUNCH ERROR: .*run.ps1' 94 'RAN'

# Stage 1 stays small enough for a skill edit (the pop-up limit), and every shipped command is one -EncodedCommand.
foreach ($n in @('library-map', 'changed-files', 'docx-to-text', 'new-letter', 'xlsx-lookup')) {
    $len = ((Launcher $n) -split ' ')[-1].Length
    # 1400 (was 1200 to 0.3.0): 0.3.1 adds the install instruction, the slash-proof paths and the 96 preset. A command
    # changes in a skill as a delete round then an insert round, so one pop-up holds one command twice, under the 4000 limit.
    Check "stage-1 command for $n is at most 1400 base64 characters (it is $len)" ($len -le 1400)
}
# An unknown name, or a name that tries to leave scripts\, fails closed in stage 2 and runs nothing, in each shell.
$pf = New-Profile 'unknown'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
foreach ($bad in @('bogus', 'Library-Map', 'library-map.ps1', ('..' + [char]92 + 'evil'), 'run')) {
    [IO.File]::WriteAllText((Join-Path $b 'scripts\bogus.ps1'), (& $ran 'BOGUS' 0), (New-Object Text.UTF8Encoding $false))
    Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
    foreach ($sh in $shells) {
        $script:Root = $pf
        $o = Run-Command (Get-HandsUpLauncher $bad) $sh
        $script:Root = $savedRoot
        Check "stage 1 with the name '$bad' ($sh): LAUNCH ERROR unknown script name, exit 94, nothing ran" ($script:lastExit -eq 94 -and $o -match 'LAUNCH ERROR: unknown script name' -and $o -notmatch 'RAN|BOGUS')
    }
}
# A run.ps1 that is not the recorded install's own (a copy elsewhere in the cache, or outside it) refuses: exit 93.
$pf = New-Profile 'tamper'
$b = New-Install $pf '0.2.3' (& $ran '0.2.3' 0)
$other = New-Install $pf '0.9.9' (& $ran '0.9.9' 0)
Set-InstallRecord $pf @(@{ scope = 'user'; installPath = $b; version = '0.2.3' })
$stray = Join-Path $pf 'stray\scripts'; [void][IO.Directory]::CreateDirectory($stray)
Copy-Item -LiteralPath (Join-Path $scriptsDir 'run.ps1') -Destination $stray -Force
foreach ($rp in @((Join-Path $other 'scripts\run.ps1'), (Join-Path $stray 'run.ps1'))) {
    $script:Root = $pf
    $o = Run-Command ('powershell -NoProfile -ExecutionPolicy Bypass -File "' + $rp.Replace([string][char]92, '/') + '" library-map') 'powershell'
    $script:Root = $savedRoot
    Check "run.ps1 outside the recorded install ($(Split-Path (Split-Path $rp -Parent) -Parent | Split-Path -Leaf)) refuses: exit 93, nothing ran" ($script:lastExit -eq 93 -and $o -match 'LAUNCH ERROR: run.ps1 is not in the recorded install' -and $o -notmatch 'RAN')
}
# ... and the recorded install's own run.ps1, called directly, does run its script.
$script:Root = $pf
$o = Run-Command ('powershell -NoProfile -ExecutionPolicy Bypass -File "' + (Join-Path $b 'scripts\run.ps1').Replace([string][char]92, '/') + '" library-map') 'powershell'
$script:Root = $savedRoot
Check 'the recorded install''s own run.ps1 runs its script (RAN 0.2.3, exit 0)' ($script:lastExit -eq 0 -and $o -match 'RAN 0.2.3')

# 5. Sweep: no skill or template tells Claude to put an input on a command line.
$texts = @(Get-ChildItem -LiteralPath $Skills -Recurse -Filter '*SKILL.md' | ForEach-Object { $_.FullName }) + @(Get-ChildItem -LiteralPath (Join-Path $plug 'templates') -Recurse -File -Filter '*.md' | Where-Object { $_.Name -ne 'wiki-claude.md' -or -not (Test-Path -LiteralPath (Join-Path $Skills 'wiki-claude.md')) } | ForEach-Object { $_.FullName }) + @(Get-ChildItem -LiteralPath $Skills -File -Filter 'wiki-claude.md' -ErrorAction SilentlyContinue | ForEach-Object { $_.FullName })
$bad = @()
$quoteChars = "'" + [string][char]0x2018 + [char]0x2019 + [char]0x201A + [char]0x201B
function Test-FixedCommand([string]$span) {
    # One COMPLETE command, compared whole and case-sensitively: exactly one of the fixed launchers, with
    # nothing before or after it (no extra argument, switch, second command or prefix).
    foreach ($n in @('library-map', 'changed-files', 'docx-to-text', 'new-letter', 'xlsx-lookup', 'auto-update', '<script>')) { if ($span -ceq (Launcher $n)) { return $true } }
    return $false
}
# The checker itself: the fixed commands pass, and every one of these (an appended argument of any kind, a
# second command, a prefix) fails.
$okCmd = Launcher 'library-map'
Check 'sweep checker: the fixed command passes' (Test-FixedCommand $okCmd)
foreach ($neg in @(($okCmd + " 'C:\evil'"), ($okCmd + ' C:\evil'), ($okCmd + ' evil'), ($okCmd + ' -Verbose'), ($okCmd + ' -Path x'), ($okCmd + '; calc'), ($okCmd + ' | more'), ('echo hi; ' + $okCmd), (Launcher 'other-script'), ($okCmd -replace 'EncodedCommand d', 'EncodedCommand e'),($okCmd -replace 'Bypass', 'Bypass -Foo'), ($okCmd + (' ' + [char]10 + 'x')))) {
    Check "sweep checker rejects: $neg" (-not (Test-FixedCommand $neg))
}
# 0.3.1 (finder item 8): a fenced shell block with a <placeholder> asks Claude to type an input into a command line.
function Get-FencedPlaceholder([string]$t) {
    foreach ($m in [regex]::Matches($t, '(?ims)^[ \t]*```[ \t]*(powershell|pwsh|ps1|bash|sh|shell|cmd|console)[ \t]*\r?\n(.*?)^[ \t]*```')) {
        $ph = [regex]::Match($m.Groups[2].Value, '<[A-Za-z][^<>\r\n]*>')
        if ($ph.Success) { "$($m.Groups[1].Value): $($ph.Value)" }
    }
}
$fence = [string][char]96 * 3
Check 'sweep checker: a fenced powershell block with <library> is caught' (@(Get-FencedPlaceholder ("x`n${fence}powershell`r`n& run '<library>'`r`n${fence}`n")).Count -eq 1)
Check 'sweep checker: a fenced bash block with <file> is caught' (@(Get-FencedPlaceholder ("${fence}bash`ncat <file>`n${fence}")).Count -eq 1)
Check 'sweep checker: a fenced PowerShell (capitalised) block with <library> is caught' (@(Get-FencedPlaceholder ("${fence}PowerShell`nrun <library>`n${fence}")).Count -eq 1)
Check 'sweep checker: a fenced text block with <name> is not a command' (@(Get-FencedPlaceholder ("${fence}text`nDear <name>`n${fence}")).Count -eq 0)
foreach ($f in $texts) {
    $t = Get-Content -LiteralPath $f -Raw -Encoding UTF8
    # Every inline code span that holds a command or a script name must be exactly one fixed command.
    foreach ($m in [regex]::Matches($t, '`([^`\r\n]+)`')) {
        $span = $m.Groups[1].Value
        if (($span -match '\.ps1' -or $span -match '(?i)^\s*powershell\b' -or $span -match '(?i)\bpowershell -') -and -not (Test-FixedCommand $span)) { $bad += "$(Split-Path $f -Leaf): $span" }
    }
    # A command outside a code span (or a fenced block) is not a fixed command either.
    $rest = [regex]::Replace($t, '`([^`\r\n]+)`', '')
    foreach ($m in [regex]::Matches($rest, '(?m)^.*(\.ps1|powershell -).*$')) { $bad += "$(Split-Path $f -Leaf) (outside a code span): $($m.Value.Trim())" }
    foreach ($x in (Get-FencedPlaceholder $t)) { $bad += "$(Split-Path $f -Leaf) (fenced block with a placeholder): $x" }
    if ($t -match '\$lib\s*=\s*''<library>''' -or $t -match 'double every single quote' -or $t -match ('double every [' + $quoteChars + ']')) { $bad += "$(Split-Path $f -Leaf): inline quoting advice or inline library path" }
}
Check "no SKILL.md or template puts an input in a command line ($($bad.Count) found: $($bad -join ' || '))" ($bad.Count -eq 0)

# Codex PR #6 round 5, P2: wherever a fixed command is given, a failed run (LAUNCH ERROR, REQUEST ERROR, nonzero exit) must
# be reported with the exact error line and never read as "no changes", "no results" or "done".
$noRule = @()
foreach ($f in $texts) {
    $t = Get-Content -LiteralPath $f -Raw -Encoding UTF8
    if ($t -notmatch '-EncodedCommand ') { continue }
    # Name a skill by its folder: every skill file is SKILL.md, so the leaf alone never matched '^setup'.
    $leaf = Split-Path $f -Leaf; if ($leaf -eq 'SKILL.md') { $leaf = (Split-Path (Split-Path $f -Parent) -Leaf) + '/SKILL.md' }
    if ($t -notmatch 'LAUNCH ERROR' -or $t -notmatch 'REQUEST ERROR' -or $t -notmatch 'nonzero' -or $t -notmatch 'failed or did not complete' -or $t -notmatch 'never infer') { $noRule += $leaf; continue }
    # One rule sentence per command in start, letter and the wiki template (setup states it once and refers to it).
    $cmds = [regex]::Matches($t, '`powershell [^`]*-EncodedCommand [^`]+`').Count
    $rules = [regex]::Matches($t, 'never infer "no (changes|results)"').Count
    if ($leaf -notmatch '^setup' -and $rules -lt $cmds) { $noRule += "$leaf ($cmds commands, $rules rule sentences)" }
    if ($leaf -match '^setup') { $refs = [regex]::Matches($t, 'see the rule under Fixed commands').Count; if ($refs -lt $cmds) { $noRule += "$leaf ($cmds commands, $refs references)" } }
}
Check "every fixed command carries the failed-run rule ($($noRule -join ', '))" ($noRule.Count -eq 0)

# Codex PR #6 round 1, item 1: the scratch-root guard normalises first, then refuses a drive root, a share root, or a folder this test did not create.
$guard = Join-Path $Root 'guard-root'
New-Item -ItemType Directory -Force $guard | Out-Null
Set-Content (Join-Path $guard 'precious.txt') 'keep me'
foreach ($sneaky in @('C:\hu-guard-none\..', 'C:/hu-guard-none/../', 'C:\', '\\localhost\c$', $guard, (Join-Path $guard 'sub\..'))) {
    $g = (powershell -NoProfile -ExecutionPolicy Bypass -File $PSCommandPath -Root $sneaky 2>&1 | Out-String); $gExit = $LASTEXITCODE
    Check "-Root '$sneaky' is refused (exit 2) and nothing is deleted" ($gExit -eq 2 -and $g -match 'REFUSED' -and (Test-Path -LiteralPath (Join-Path $guard 'precious.txt')))
}

"FAILURES: $fail"
exit $fail
