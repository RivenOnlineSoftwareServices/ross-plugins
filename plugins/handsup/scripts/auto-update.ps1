# auto-update.ps1 - turns on automatic updates of HandsUp (0.3.8).
#
# Called by /handsup:setup through the fixed launcher, only after the person said yes in setup's pop-up.
# No inputs: it always does the same thing to the same file, %USERPROFILE%\.claude\settings.json (user settings).
#
# What it changes, and nothing else:
#   1. extraKnownMarketplaces.ross becomes the GitHub marketplace RivenOnlineSoftwareServices/ross-plugins with
#      "autoUpdate": true. A "ross" entry that is a copied folder (the zip install) is switched to GitHub: the next
#      time Claude starts it fetches the marketplace from GitHub and keeps the installed plugin (measured on Claude
#      Code 2.1.337, 2026-12-11). A folder counts only if it is a copy of this repository (its marketplace.json
#      is named "ross" and lists handsup). Any other "ross" source, or a malformed entry, is left alone: exit 2.
#   2. env.FORCE_AUTOUPDATE_PLUGINS becomes "1". The Claude desktop app runs Claude Code with its own updater off
#      (DISABLE_AUTOUPDATER=1), and then plugins update on start only with this variable set (measured the same day).
# Every other key and value in settings.json is kept.
#
# Refusals change nothing and say why:
#   exit 2 "GIT MISSING"   - Git for Windows is not installed; Claude Code needs it to fetch a GitHub marketplace.
#   exit 2 "OTHER SOURCE"  - the "ross" marketplace points somewhere this script does not recognise.
#   exit 1 "CANNOT READ"   - settings.json exists but is empty, not valid JSON, not an object, or has an
#                            extraKnownMarketplaces/env that is not an object (or cannot be read).
#   exit 1 "WRITE FAILED"  - the rewrite would change other settings, the backup could not be made, or the
#                            write/read-back failed and this run's own backup was put back (and checked).
#   exit 1 "RESTORE FAILED" - the write failed AND putting the backup back failed: the file may be damaged;
#                            settings.json.handsup-bak holds the copy from before this run.
# Success prints "AUTO-UPDATE ON" and one line saying what changed, exit 0.

$ErrorActionPreference = 'Stop'
$repo = 'RivenOnlineSoftwareServices/ross-plugins'
function Say([string]$s) { [Console]::Out.WriteLine($s) }

$dir = Join-Path $env:USERPROFILE '.claude'
$file = Join-Path $dir 'settings.json'
$bak = Join-Path $dir 'settings.json.handsup-bak'

# 1. Git must be there: without it, a GitHub marketplace cannot be fetched and the switch would break the install.
# A Git installed a moment ago is not on this window's PATH yet, so its usual install folders count too
# (Claude itself finds it on PATH once it is quit and opened again).
$gitHere = [bool](Get-Command git -ErrorAction SilentlyContinue)
$stdGit = @("$env:ProgramFiles\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe")
# Test seam only (Windows resets ProgramFiles for every new process, so a test cannot move it): the test suite
# sets this to look in its scratch folder instead. It can only make Git look present or missing.
if ($env:HANDSUP_TEST_GIT_DIR) { $stdGit = @((Join-Path $env:HANDSUP_TEST_GIT_DIR 'git.exe')) }
foreach ($g in $stdGit) { if (-not $gitHere -and $g -notmatch '^\\' -and [IO.File]::Exists($g)) { $gitHere = $true } }
if (-not $gitHere) {
    Say 'GIT MISSING: Git for Windows is not installed, so automatic updates cannot be turned on. Nothing was changed.'
    exit 2
}

# 2. Read user settings. Only a MISSING file counts as empty settings; an existing file must be a JSON object.
# -NoEnumerate: a returned array must stay an array (an empty one would otherwise come back as nothing).
function Get-Prop($o, [string]$n) { if ($null -ne $o -and $o.PSObject.Properties[$n]) { Write-Output -NoEnumerate $o.PSObject.Properties[$n].Value; return } return $null }
function Has-Prop($o, [string]$n) { return ($null -ne $o -and $null -ne $o.PSObject.Properties[$n]) }
# (-is [pscustomobject] is true for almost anything PowerShell wraps, so the type name is compared.)
function Is-Obj($o) { return ($null -ne $o -and $o -isnot [array] -and $o.GetType().FullName -eq 'System.Management.Automation.PSCustomObject') }
function Refuse([int]$code, [string]$msg) { Say $msg; exit $code }

# Bytes to text as ReadAllText does it (a byte-order mark is honoured; otherwise UTF-8).
function Get-Text([byte[]]$bytes) {
    $sr = New-Object IO.StreamReader((New-Object IO.MemoryStream(, $bytes)), (New-Object Text.UTF8Encoding $false), $true)
    try { return $sr.ReadToEnd() } finally { $sr.Dispose() }
}
$exists = [IO.File]::Exists($file)
$text = $null
if ($exists) {
    # Read ONCE: the text parsed below, the backup and the locked comparison all come from these same bytes.
    try { $origBytes = [IO.File]::ReadAllBytes($file); $text = Get-Text $origBytes } catch { Refuse 1 "CANNOT READ: settings.json could not be read ($($_.Exception.Message)). Nothing was changed." }
    if (-not $text.Trim()) { Refuse 1 'CANNOT READ: settings.json is empty, which is not valid JSON. Nothing was changed.' }
    try { $s = $text | ConvertFrom-Json } catch { Refuse 1 'CANNOT READ: settings.json is not valid JSON. Nothing was changed.' }
    if (-not (Is-Obj $s)) { Refuse 1 'CANNOT READ: settings.json does not hold a JSON object. Nothing was changed.' }
} else { $s = New-Object pscustomobject }

# The two blocks this script writes into must be objects when present; null counts as absent.
foreach ($blk in 'extraKnownMarketplaces', 'env') {
    if ((Has-Prop $s $blk) -and $null -ne (Get-Prop $s $blk) -and -not (Is-Obj (Get-Prop $s $blk))) {
        Refuse 1 "CANNOT READ: settings.json has a '$blk' that is not a JSON object. Nothing was changed."
    }
}
$ekm = Get-Prop $s 'extraKnownMarketplaces'
$envBlock = Get-Prop $s 'env'

# 3. Which "ross" this is. A "ross" settings entry that is present must be a recognised source; only when there is
#    no entry at all is the record Claude Code keeps (known_marketplaces.json) consulted.
function Test-HandsUpFolder([string]$path) {
    # A copied folder counts only if it is a copy of this repository: its marketplace is named "ross" and lists
    # handsup at ./plugins/handsup, and plugins\handsup\.claude-plugin\plugin.json names handsup.
    try {
        if (-not $path -or $path -notmatch '^[A-Za-z]:[\\/]') { return $false }
        $m = [IO.File]::ReadAllText((Join-Path $path '.claude-plugin\marketplace.json')) | ConvertFrom-Json
        if ([string]$m.name -ne 'ross') { return $false }
        $h = @($m.plugins | Where-Object { $_.name -eq 'handsup' })
        if ($h.Count -ne 1 -or [string]$h[0].source -ne './plugins/handsup') { return $false }
        $p = [IO.File]::ReadAllText((Join-Path $path 'plugins\handsup\.claude-plugin\plugin.json')) | ConvertFrom-Json
        return ([string]$p.name -eq 'handsup')
    } catch { return $false }
}
$other = 'OTHER SOURCE: the "ross" plugin marketplace on this computer points somewhere HandsUp does not recognise. Nothing was changed; tell Riaan.'
if (Has-Prop $ekm 'ross') {
    $entry = Get-Prop $ekm 'ross'
    if (-not (Is-Obj $entry) -or -not (Is-Obj (Get-Prop $entry 'source'))) { Refuse 2 $other }
    $cur = Get-Prop $entry 'source'
} else {
    $entry = $null; $cur = $null
    $kf = Join-Path $dir 'plugins\known_marketplaces.json'
    if ([IO.File]::Exists($kf)) {
        try { $k = [IO.File]::ReadAllText($kf) | ConvertFrom-Json } catch { Refuse 1 'CANNOT READ: Claude''s list of plugin marketplaces could not be read. Nothing was changed.' }
        if (Has-Prop $k 'ross') {
            $cur = Get-Prop (Get-Prop $k 'ross') 'source'
            if (-not (Is-Obj $cur)) { Refuse 2 $other }
        }
    }
}
$kind = [string](Get-Prop $cur 'source')
if ($null -eq $cur) { $was = 'none' }
elseif ($kind -eq 'directory' -and (Test-HandsUpFolder ([string](Get-Prop $cur 'path')))) { $was = 'folder' }
elseif ($kind -eq 'github' -and [string](Get-Prop $cur 'repo') -eq $repo) { $was = 'github' }
else { Refuse 2 $other }

# 4. Already done? Then write nothing.
if ($was -eq 'github' -and (Get-Prop $entry 'autoUpdate') -eq $true -and [string](Get-Prop $envBlock 'FORCE_AUTOUPDATE_PLUGINS') -eq '1' -and -not (Has-Prop $cur 'ref')) {
    Say 'AUTO-UPDATE ON'
    Say 'Already on: nothing needed changing.'
    exit 0
}

# 5. Change only the two values. (A "ref" pin on the GitHub source is dropped: it would stop updates.)
$before = if ($exists) { $text | ConvertFrom-Json } else { New-Object pscustomobject }
if ($null -eq $ekm) { $ekm = New-Object pscustomobject; $s | Add-Member -NotePropertyName 'extraKnownMarketplaces' -NotePropertyValue $ekm -Force }
$new = [pscustomobject][ordered]@{ source = [pscustomobject][ordered]@{ source = 'github'; repo = $repo }; autoUpdate = $true }
$ekm | Add-Member -NotePropertyName 'ross' -NotePropertyValue $new -Force
if ($null -eq $envBlock) { $envBlock = New-Object pscustomobject; $s | Add-Member -NotePropertyName 'env' -NotePropertyValue $envBlock -Force }
$envBlock | Add-Member -NotePropertyName 'FORCE_AUTOUPDATE_PLUGINS' -NotePropertyValue '1' -Force
try { $json = $s | ConvertTo-Json -Depth 100 } catch { Refuse 1 "WRITE FAILED: the new settings could not be prepared ($($_.Exception.Message)). Nothing was changed." }

# Everything except the two values must come back exactly as it was parsed (compared as canonical JSON).
function Get-Rest($o) {
    $c = ($o | ConvertTo-Json -Depth 100 -Compress) | ConvertFrom-Json
    if (Is-Obj (Get-Prop $c 'extraKnownMarketplaces')) { $c.extraKnownMarketplaces.PSObject.Properties.Remove('ross') }
    if (Is-Obj (Get-Prop $c 'env')) { $c.env.PSObject.Properties.Remove('FORCE_AUTOUPDATE_PLUGINS') }
    foreach ($blk in 'extraKnownMarketplaces', 'env') {
        if ((Has-Prop $c $blk) -and ($null -eq (Get-Prop $c $blk) -or @((Get-Prop $c $blk).PSObject.Properties).Count -eq 0)) { $c.PSObject.Properties.Remove($blk) }
    }
    return ($c | ConvertTo-Json -Depth 100 -Compress)
}
try { $same = ((Get-Rest $before) -ceq (Get-Rest ($json | ConvertFrom-Json))) } catch { $same = $false }
if (-not $same) { Refuse 1 'WRITE FAILED: rewriting settings.json would have changed other settings. Nothing was changed; tell Riaan.' }

# 6. Back up (a failed backup stops here, before anything is written), then write (UTF-8, no BOM) while holding
#    settings.json open for this run alone, and only if it still holds exactly the bytes first read: Claude or another
#    program may have saved it while this ran, and that change must not be overwritten. The read-back, and putting
#    the old bytes back if anything fails, happen through the same exclusive handle, before it is let go.
#    (Lines "# <test-seam:...>" are comments; only the test suite's own copy of this script puts code there.)
function Get-B64($bytes) { if ($null -eq $bytes) { return '' } return [Convert]::ToBase64String([byte[]]$bytes) }
if ($exists) {
    try {
        [IO.File]::WriteAllBytes($bak, [byte[]]$origBytes)
        if ((Get-B64 ([IO.File]::ReadAllBytes($bak))) -cne (Get-B64 $origBytes)) { throw 'the backup copy does not match settings.json' }
    } catch { Refuse 1 "WRITE FAILED: the backup copy could not be made ($($_.Exception.Message)). Nothing was changed." }
}
$newBytes = (New-Object Text.UTF8Encoding $false).GetBytes($json)
$wantOld = if ($exists) { Get-B64 $origBytes } else { '' }
function Read-Handle($fs) { $m = New-Object IO.MemoryStream; $fs.Position = 0; $fs.CopyTo($m); return , $m.ToArray() }
function Invoke-LockedWrite {
    $fs = $null
    try {
        try {
            $fs = New-Object IO.FileStream($file, [IO.FileMode]::Open, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
        } catch { return "BUSY|$($_.Exception.Message)" }
        try { $same = ((Get-B64 (Read-Handle $fs)) -ceq $wantOld) } catch { return "READ|$($_.Exception.Message)" }
        if (-not $same) { return 'CHANGED|' }
        try {
            $fs.Position = 0; $fs.SetLength(0); $fs.Write($newBytes, 0, $newBytes.Length); $fs.Flush($true)
            # <test-seam:after-write>
            $chk = (Get-Text (Read-Handle $fs)) | ConvertFrom-Json
            $e = $chk.extraKnownMarketplaces.ross
            if ($e.source.source -ne 'github' -or $e.source.repo -ne $repo -or $e.autoUpdate -ne $true -or [string]$chk.env.FORCE_AUTOUPDATE_PLUGINS -ne '1') { throw 'the read-back does not match' }
            if ((Get-Rest $before) -cne (Get-Rest $chk)) { throw 'other settings changed on disk' }
            return 'OK|'
        } catch {
            $why = $_.Exception.Message
            try {
                # <test-seam:restore>
                $fs.Position = 0; $fs.SetLength(0)
                $fs.Write($origBytes, 0, $origBytes.Length)
                $fs.Flush($true)
                if ((Get-B64 (Read-Handle $fs)) -cne $wantOld) { throw 'the old settings did not come back' }
                return "RESTORED|$why"
            } catch { return "RESTOREFAIL|$why" }
        }
    } finally {
        if ($fs) { try { $fs.Dispose() } catch { } }
    }
}
# No settings.json yet: never create it in place (a failure would leave an empty, invalid file, and cleaning that up
# could remove a file another program made meanwhile; Codex r4). Write a private temp file next to it, check it
# through its own handle, then move it into place; the move refuses when a settings.json has appeared meanwhile.
function Invoke-NewWrite {
    $tmp = Join-Path $dir ('settings.json.handsup-new-' + [guid]::NewGuid().ToString('N'))
    $fs = $null; $moved = $false
    try {
        try {
            $fs = New-Object IO.FileStream($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::ReadWrite, [IO.FileShare]::None)
            $fs.Write($newBytes, 0, $newBytes.Length); $fs.Flush($true)
            # <test-seam:new-after-write>
            $chk = (Get-Text (Read-Handle $fs)) | ConvertFrom-Json
            $e = $chk.extraKnownMarketplaces.ross
            if ($e.source.source -ne 'github' -or $e.source.repo -ne $repo -or $e.autoUpdate -ne $true -or [string]$chk.env.FORCE_AUTOUPDATE_PLUGINS -ne '1') { throw 'the read-back does not match' }
            if ((Get-Rest $before) -cne (Get-Rest $chk)) { throw 'other settings changed in the new file' }
        } catch { return "NEWFAIL|$($_.Exception.Message)" }
        $fs.Dispose(); $fs = $null
        # <test-seam:before-move>
        if ([IO.File]::Exists($file)) { return 'CHANGED|' }
        try { [IO.File]::Move($tmp, $file); $moved = $true } catch { if ([IO.File]::Exists($file)) { return 'CHANGED|' } return "NEWFAIL|$($_.Exception.Message)" }
        return 'OK|'
    } finally {
        if ($fs) { try { $fs.Dispose() } catch { } }
        # Only this run's own temp file is ever removed; settings.json itself is never deleted.
        if (-not $moved -and [IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } }
    }
}
# <test-seam:before-lock>
$res = if ($exists) { [string](Invoke-LockedWrite) } else { [string](Invoke-NewWrite) }
$kindOut = $res.Split('|')[0]; $why = $res.Substring($kindOut.Length + 1)
switch ($kindOut) {
    'OK' { }
    'BUSY' { Refuse 1 "WRITE FAILED: settings.json is in use ($why). Nothing was changed; quit Claude and run this again." }
    'READ' { Refuse 1 "WRITE FAILED: settings.json could not be read again ($why). Nothing was changed." }
    'CHANGED' { Refuse 1 'WRITE FAILED: settings.json changed while this ran. Nothing was changed; run this again.' }
    'NEWFAIL' { Refuse 1 "WRITE FAILED: the new settings.json could not be written ($why). Nothing was changed." }
    'RESTORED' { Refuse 1 "WRITE FAILED: $why. Your settings were put back as they were." }
    default { Refuse 1 "RESTORE FAILED: $why, and putting the old settings back also failed. Claude's settings file may be damaged; the copy from before this run is settings.json.handsup-bak in the .claude folder. Do not run this again; tell Riaan." }
}

Say 'AUTO-UPDATE ON'
switch ($was) {
    'folder' { Say 'Switched HandsUp from a copied folder to GitHub with automatic updates. It takes effect after Claude is fully quit and opened again.' }
    'none'   { Say 'Automatic updates from GitHub are on. They take effect after Claude is fully quit and opened again.' }
    default  { Say 'Automatic updates are on. They take effect after Claude is fully quit and opened again.' }
}
exit 0
