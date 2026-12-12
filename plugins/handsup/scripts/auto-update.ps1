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
# Every other byte of settings.json is kept exactly.
#
# Refusals change nothing and say why:
#   exit 2 "GIT MISSING"   - Git for Windows is not installed; Claude Code needs it to fetch a GitHub marketplace.
#   exit 2 "OTHER SOURCE"  - the "ross" marketplace points somewhere this script does not recognise.
#   exit 1 "CANNOT READ"   - settings.json exists but is empty, not valid JSON, not an object, or has an
#                            extraKnownMarketplaces/env that is not an object (or cannot be read).
#   exit 1 "WRITE FAILED"  - the new settings could not be prepared, written or swapped in, or settings.json
#                            changed while this ran; settings.json is exactly as it was (checked, or put back).
#   exit 1 "CHECK NEEDED"  - anything after the swap could not be confirmed: the swap failed half-way, another
#                            program saved settings.json at the same moment, or the read-back failed. Nothing is
#                            undone automatically; the message names the earlier copy. Do not run again; tell Riaan.
# How it writes (v2): only the two values are edited, in the original text; the result goes to a temp file, is
# checked, and replaces settings.json in one step (File.Replace, keeping this run's own backup
# settings.json.handsup-bak-<date>-<id>), so settings.json is never half-written.
# Success prints "AUTO-UPDATE ON" and one line saying what changed, exit 0.

$ErrorActionPreference = 'Stop'
$repo = 'RivenOnlineSoftwareServices/ross-plugins'
function Say([string]$s) { [Console]::Out.WriteLine($s) }

$dir = Join-Path $env:USERPROFILE '.claude'
$file = Join-Path $dir 'settings.json'
$bakName = 'settings.json.handsup-bak-' + (Get-Date -Format 'yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
$bak = Join-Path $dir $bakName

# 1. Git must be there: without it, a GitHub marketplace cannot be fetched and the switch would break the install.
# A Git installed a moment ago is not on this window's PATH yet, so its usual install folders count too
# (Claude itself finds it on PATH once it is quit and opened again).
$gitHere = [bool](Get-Command git -ErrorAction SilentlyContinue)
$stdGit = @("$env:ProgramFiles\Git\cmd\git.exe", "$env:LOCALAPPDATA\Programs\Git\cmd\git.exe")
# (The test suite's own copy of this script points the list at its scratch folder at the line below.)
# <test-seam:git>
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

# Bytes to text: UTF-8, with or without its byte-order mark. Malformed UTF-8 (or any other encoding) throws instead
# of being replaced silently, so the run refuses rather than writing back a changed character (Codex r7).
function Get-Text([byte[]]$bytes) {
    $start = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $start = 3 }
    return (New-Object Text.UTF8Encoding($false, $true)).GetString($bytes, $start, $bytes.Length - $start)
}
# A strict JSON reader (RFC 8259: no comments, no trailing commas, no duplicate keys) that loses nothing: each
# number is kept as the exact text it was written with and each string exactly. ConvertFrom-Json accepts more than
# JSON and can round numbers, so it alone cannot prove the rewrite kept every other setting (Codex r6).
# Objects become ordered dictionaries, arrays lists, scalars their canonical JSON text.
$sjNum = New-Object regex '\G-?(?:0|[1-9][0-9]*)(?:\.[0-9]+)?(?:[eE][+-]?[0-9]+)?'
function Skip-SjWs { while ($script:sjI -lt $script:sjT.Length -and ' ', "`t", "`n", "`r" -contains [string]$script:sjT[$script:sjI]) { $script:sjI++ } }
function Get-SjStr([string]$v) {
    $b = New-Object Text.StringBuilder; [void]$b.Append('"')
    foreach ($ch in $v.ToCharArray()) {
        if ($ch -eq '"' -or $ch -eq [char]92) { [void]$b.Append([char]92).Append($ch) }
        elseif ([int]$ch -lt 32) { [void]$b.Append([char]92).Append('u').Append(([int]$ch).ToString('x4')) }
        else { [void]$b.Append($ch) }
    }
    [void]$b.Append('"'); return $b.ToString()
}
function Read-SjString {
    $t = $script:sjT
    if ($script:sjI -ge $t.Length -or $t[$script:sjI] -ne '"') { throw 'a string was expected' }
    $script:sjI++
    $b = New-Object Text.StringBuilder
    while ($true) {
        if ($script:sjI -ge $t.Length) { throw 'a string is not closed' }
        $ch = $t[$script:sjI]; $script:sjI++
        if ($ch -eq '"') { return $b.ToString() }
        if ([int]$ch -lt 32) { throw 'a control character inside a string' }
        if ($ch -ne [char]92) { [void]$b.Append($ch); continue }
        if ($script:sjI -ge $t.Length) { throw 'a string is not closed' }
        $e = [string]$t[$script:sjI]; $script:sjI++
        switch -CaseSensitive ($e) {
            '"' { [void]$b.Append('"') } '/' { [void]$b.Append('/') } 'b' { [void]$b.Append([char]8) } 'f' { [void]$b.Append([char]12) }
            'n' { [void]$b.Append([char]10) } 'r' { [void]$b.Append([char]13) } 't' { [void]$b.Append([char]9) }
            'u' {
                if ($script:sjI + 4 -gt $t.Length -or $t.Substring($script:sjI, 4) -notmatch '^[0-9A-Fa-f]{4}$') { throw 'a bad \u escape' }
                [void]$b.Append([char][Convert]::ToInt32($t.Substring($script:sjI, 4), 16)); $script:sjI += 4
            }
            default { if ($e -eq [string][char]92) { [void]$b.Append([char]92) } else { throw 'a bad escape in a string' } }
        }
    }
}
# The value read is left in $script:sjOut (never returned: PowerShell reshapes lists passed through output).
function Read-SjValue {
    Skip-SjWs
    $t = $script:sjT
    if ($script:sjI -ge $t.Length) { throw 'a value was expected' }
    $ch = $t[$script:sjI]
    if ($ch -eq '{') {
        # Where each object starts and where a new member could be inserted (after its last value, or after the
        # brace when empty), and where each member's value starts and ends, are recorded by path ("R", then each
        # key, joined by a NUL character, which a key may not contain), outside arrays only.
        $myPath = $script:sjPath
        $script:sjI++; $o = New-Object Collections.Specialized.OrderedDictionary; $insert = $script:sjI; Skip-SjWs
        if ($script:sjI -lt $t.Length -and $t[$script:sjI] -eq '}') {
            $script:sjI++; if ($null -ne $myPath) { $script:sjObj[$myPath] = @{ Insert = $insert; Count = 0 } }
            $script:sjOut = $o; return
        }
        while ($true) {
            Skip-SjWs; $k = Read-SjString; Skip-SjWs
            if ($k.Contains([string][char]0)) { throw 'a key holds a NUL character' }
            if ($script:sjI -ge $t.Length -or $t[$script:sjI] -ne ':') { throw 'a colon was expected' }
            $script:sjI++
            if ($o.Contains($k)) { throw "the key '$k' appears twice" }
            Skip-SjWs; $vs = $script:sjI
            $script:sjPath = if ($null -ne $myPath) { $myPath + [string][char]0 + $k } else { $null }
            Read-SjValue
            $script:sjPath = $myPath
            $o.Add($k, $script:sjOut); $insert = $script:sjI
            if ($null -ne $myPath) { $script:sjVal[$myPath + [string][char]0 + $k] = @($vs, $script:sjI) }
            Skip-SjWs
            if ($script:sjI -ge $t.Length) { throw 'an object is not closed' }
            if ($t[$script:sjI] -eq ',') { $script:sjI++; continue }
            if ($t[$script:sjI] -eq '}') {
                $script:sjI++; if ($null -ne $myPath) { $script:sjObj[$myPath] = @{ Insert = $insert; Count = $o.Count } }
                $script:sjOut = $o; return
            }
            throw 'a comma or } was expected'
        }
    }
    if ($ch -eq '[') {
        $myPath = $script:sjPath; $script:sjPath = $null
        $script:sjI++; $a = New-Object 'Collections.Generic.List[object]'; Skip-SjWs
        if ($script:sjI -lt $t.Length -and $t[$script:sjI] -eq ']') { $script:sjI++; $script:sjPath = $myPath; $script:sjOut = $a; return }
        while ($true) {
            Read-SjValue; $a.Add($script:sjOut); Skip-SjWs
            if ($script:sjI -ge $t.Length) { throw 'an array is not closed' }
            if ($t[$script:sjI] -eq ',') { $script:sjI++; continue }
            if ($t[$script:sjI] -eq ']') { $script:sjI++; $script:sjPath = $myPath; $script:sjOut = $a; return }
            throw 'a comma or ] was expected'
        }
    }
    if ($ch -eq '"') { $script:sjOut = Get-SjStr (Read-SjString); return }
    foreach ($lit in 'true', 'false', 'null') {
        if ($script:sjI + $lit.Length -le $t.Length -and $t.Substring($script:sjI, $lit.Length) -ceq $lit) { $script:sjI += $lit.Length; $script:sjOut = $lit; return }
    }
    $m = $sjNum.Match($t, $script:sjI)
    if ($m.Success -and $m.Length -gt 0) { $script:sjI += $m.Length; $script:sjOut = $m.Value; return }
    throw 'not valid JSON'
}
function Read-StrictJson([string]$t) {
    $script:sjT = $t; $script:sjI = 0; $script:sjPath = 'R'
    $script:sjObj = New-Object 'Collections.Generic.Dictionary[string,object]'
    $script:sjVal = New-Object 'Collections.Generic.Dictionary[string,object]'
    Read-SjValue; $v = $script:sjOut; Skip-SjWs
    if ($script:sjI -ne $t.Length) { throw 'more text after the JSON value' }
    return , $v
}
function Get-SjCanon($v) {
    # Plain loops: in Windows PowerShell 5.1, @() around a generic List throws "Argument types do not match".
    $parts = New-Object 'Collections.Generic.List[string]'
    if ($v -is [Collections.Specialized.OrderedDictionary]) {
        foreach ($k in $v.Keys) { $parts.Add((Get-SjStr ([string]$k)) + ':' + (Get-SjCanon $v[[object]$k])) }
        return '{' + [string]::Join(',', $parts.ToArray()) + '}'
    }
    if ($v -is [Collections.Generic.List[object]]) {
        for ($i = 0; $i -lt $v.Count; $i++) { $parts.Add((Get-SjCanon $v[$i])) }
        return '[' + [string]::Join(',', $parts.ToArray()) + ']'
    }
    return [string]$v
}
# Everything except the two values this script sets, as lossless canonical text.
function Get-RestLossless([string]$t) {
    $tree = Read-StrictJson $t
    if ($tree -isnot [Collections.Specialized.OrderedDictionary]) { throw 'not a JSON object' }
    if ($tree.Contains('extraKnownMarketplaces') -and $tree['extraKnownMarketplaces'] -is [Collections.Specialized.OrderedDictionary]) { $tree['extraKnownMarketplaces'].Remove('ross') }
    if ($tree.Contains('env') -and $tree['env'] -is [Collections.Specialized.OrderedDictionary]) { $tree['env'].Remove('FORCE_AUTOUPDATE_PLUGINS') }
    foreach ($blk in 'extraKnownMarketplaces', 'env') {
        if ($tree.Contains($blk) -and ($tree[$blk] -ceq 'null' -or ($tree[$blk] -is [Collections.Specialized.OrderedDictionary] -and $tree[$blk].Count -eq 0))) { $tree.Remove($blk) }
    }
    return (Get-SjCanon $tree)
}

$exists = [IO.File]::Exists($file)
$text = $null
if ($exists) {
    # Read ONCE: the text parsed below, the backup and the locked comparison all come from these same bytes.
    try { $origBytes = [IO.File]::ReadAllBytes($file); $text = Get-Text $origBytes } catch { Refuse 1 "CANNOT READ: settings.json could not be read ($($_.Exception.Message)). Nothing was changed." }
    if (-not $text.Trim()) { Refuse 1 'CANNOT READ: settings.json is empty, which is not valid JSON. Nothing was changed.' }
    try { $null = Read-StrictJson $text; $s = $text | ConvertFrom-Json } catch { Refuse 1 'CANNOT READ: settings.json is not valid JSON. Nothing was changed.' }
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
function Test-SourceFields($src) {
    $allowed = switch ([string](Get-Prop $src 'source')) { 'github' { @('source', 'repo', 'ref') } 'directory' { @('source', 'path') } default { @() } }
    foreach ($pn in $src.PSObject.Properties.Name) { if ($allowed -notcontains $pn) { Refuse 2 $other } }
}
$other = 'OTHER SOURCE: the "ross" plugin marketplace on this computer points somewhere HandsUp does not recognise. Nothing was changed; tell Riaan.'
if (Has-Prop $ekm 'ross') {
    $entry = Get-Prop $ekm 'ross'
    if (-not (Is-Obj $entry) -or -not (Is-Obj (Get-Prop $entry 'source'))) { Refuse 2 $other }
    $cur = Get-Prop $entry 'source'
    # Only the fields each source kind has are accepted; anything else (say a "path" on a GitHub source, which would
    # pick another marketplace inside the repository) is refused, never dropped or ignored (Codex r7, rung 2).
    foreach ($pn in $entry.PSObject.Properties.Name) { if ('source', 'autoUpdate' -notcontains $pn) { Refuse 2 $other } }
    Test-SourceFields $cur
} else {
    $entry = $null; $cur = $null
    $kf = Join-Path $dir 'plugins\known_marketplaces.json'
    if ([IO.File]::Exists($kf)) {
        # Its absence of "ross" is used as evidence, so it must be read as strictly as settings.json (rung 2).
        try { $kText = Get-Text ([IO.File]::ReadAllBytes($kf)); $kTree = Read-StrictJson $kText; $k = $kText | ConvertFrom-Json } catch { Refuse 1 'CANNOT READ: Claude''s list of plugin marketplaces could not be read. Nothing was changed.' }
        if ($kTree -isnot [Collections.Specialized.OrderedDictionary] -or -not (Is-Obj $k)) { Refuse 1 'CANNOT READ: Claude''s list of plugin marketplaces is not a JSON object. Nothing was changed.' }
        if ($kTree.Contains('ross')) {
            if (-not (Is-Obj (Get-Prop $k 'ross'))) { Refuse 2 $other }
            $cur = Get-Prop (Get-Prop $k 'ross') 'source'
            if (-not (Is-Obj $cur)) { Refuse 2 $other }
            Test-SourceFields $cur
        }
    }
}
$kind = [string](Get-Prop $cur 'source')
if ($null -eq $cur) { $was = 'none' }
elseif ($kind -eq 'directory' -and (Test-HandsUpFolder ([string](Get-Prop $cur 'path')))) { $was = 'folder' }
elseif ($kind -eq 'github' -and [string](Get-Prop $cur 'repo') -eq $repo) { $was = 'github' }
else { Refuse 2 $other }

# 4. Already done? Then write nothing.
# (Types are checked, not just values: PowerShell counts the number 1 as equal to $true and to "1"; Codex r6.)
$au = Get-Prop $entry 'autoUpdate'; $fv = Get-Prop $envBlock 'FORCE_AUTOUPDATE_PLUGINS'
if ($was -eq 'github' -and $au -is [bool] -and $au -and $fv -is [string] -and $fv -ceq '1' -and -not (Has-Prop $cur 'ref')) {
    Say 'AUTO-UPDATE ON'
    Say 'Already on: nothing needed changing.'
    exit 0
}

# 5. Change only the two values, as TEXT EDITS: the two value spans are replaced (or the two members inserted) in the
#    original text, and every other byte of settings.json stays exactly as it was (approach v2, after the review
#    ladder: no whole-file rewrite). A "ref" pin goes with the old ross value: it would stop updates.
$rossJson = '{ "source": { "source": "github", "repo": "' + $repo + '" }, "autoUpdate": true }'
$forceJson = '"1"'
$base = if ($exists) { $text } else { '{}' }
try { $null = Read-StrictJson $base } catch { Refuse 1 'CANNOT READ: settings.json is not valid JSON. Nothing was changed.' }
$sep = [string][char]0
$edits = New-Object 'Collections.Generic.List[object]'   # each: @(start, end, newText)
$rootAdds = New-Object 'Collections.Generic.List[string]'
foreach ($t in @(@('extraKnownMarketplaces', 'ross', $rossJson), @('env', 'FORCE_AUTOUPDATE_PLUGINS', $forceJson))) {
    $blk = $t[0]; $key = $t[1]; $val = $t[2]
    $blkPath = 'R' + $sep + $blk
    $member = (Get-SjStr $key) + ': ' + $val
    if ($script:sjVal.ContainsKey($blkPath + $sep + $key)) {
        $sp = $script:sjVal[$blkPath + $sep + $key]; $edits.Add(@($sp[0], $sp[1], $val))
    } elseif ($script:sjObj.ContainsKey($blkPath)) {
        $ob = $script:sjObj[$blkPath]; $edits.Add(@($ob.Insert, $ob.Insert, ($(if ($ob.Count -gt 0) { ', ' } else { '' }) + $member)))
    } elseif ($script:sjVal.ContainsKey($blkPath)) {
        # Present as null (checked above: any other non-object was refused).
        $sp = $script:sjVal[$blkPath]; $edits.Add(@($sp[0], $sp[1], ('{ ' + $member + ' }')))
    } else {
        $rootAdds.Add((Get-SjStr $blk) + ': { ' + $member + ' }')
    }
}
if ($rootAdds.Count) {
    $ob = $script:sjObj['R']
    $edits.Add(@($ob.Insert, $ob.Insert, ($(if ($ob.Count -gt 0) { ', ' } else { '' }) + [string]::Join(', ', $rootAdds.ToArray()))))
}
$json = $base
foreach ($e in @($edits.ToArray() | Sort-Object { [int]$_[0] } -Descending)) {
    if (@($e).Count -ne 3) { Refuse 1 'WRITE FAILED: the new settings could not be prepared (internal edit error). Nothing was changed; tell Riaan.' } $json = $json.Substring(0, [int]$e[0]) + [string]$e[2] + $json.Substring([int]$e[1]) }

# Check the result before anything is written: strict JSON, the two values exactly as intended, and everything else
# identical (compared losslessly; by construction it is the same text).
function Test-Result([string]$t) {
    $tree = Read-StrictJson $t
    if ($tree -isnot [Collections.Specialized.OrderedDictionary]) { return 'not a JSON object' }
    $ek = $tree['extraKnownMarketplaces']; $en = $tree['env']
    if ($ek -isnot [Collections.Specialized.OrderedDictionary] -or -not $ek.Contains('ross')) { return 'the ross entry is missing' }
    if ((Get-SjCanon $ek['ross']) -cne (Get-SjCanon (Read-StrictJson $rossJson))) { return 'the ross entry is not the intended one' }
    if ($en -isnot [Collections.Specialized.OrderedDictionary] -or $en['FORCE_AUTOUPDATE_PLUGINS'] -cne $forceJson) { return 'FORCE_AUTOUPDATE_PLUGINS is not "1"' }
    if ((Get-RestLossless $t) -cne $script:restBefore) { return 'other settings would change' }
    return ''
}
try { $script:restBefore = Get-RestLossless $base; $why = Test-Result $json } catch { $why = $_.Exception.Message }
if ($why) { Refuse 1 "WRITE FAILED: the new settings could not be prepared safely ($why). Nothing was changed; tell Riaan." }

# 6. Write. The new text goes to a private temp file beside settings.json, is read back and checked, and then takes
#    settings.json's place in one step: File.Replace for an existing file (the old file becomes this run's own backup,
#    settings.json.handsup-bak-<date>-<id>), File.Move (which never overwrites) for a new one. settings.json is never
#    truncated or half-written, so a crash or power cut at any point leaves either the old file or the new one.
#    (Lines "# <test-seam:...>" are comments; only the test suite's own copy of this script puts code there.)
function Get-B64($bytes) { if ($null -eq $bytes) { return '' } return [Convert]::ToBase64String([byte[]]$bytes) }
$newBytes = (New-Object Text.UTF8Encoding $false).GetBytes($json)
# A byte-order mark the file had is kept, so no byte outside the two values changes (Codex PR 17 r1).
if ($exists -and $origBytes.Length -ge 3 -and $origBytes[0] -eq 0xEF -and $origBytes[1] -eq 0xBB -and $origBytes[2] -eq 0xBF) { $newBytes = [byte[]](@([byte]0xEF, [byte]0xBB, [byte]0xBF) + $newBytes) }
$tmp = Join-Path $dir ('settings.json.handsup-new-' + [guid]::NewGuid().ToString('N'))
function Remove-Tmp { if ([IO.File]::Exists($tmp)) { try { [IO.File]::Delete($tmp) } catch { } } }
try {
    $fs = New-Object IO.FileStream($tmp, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try { $fs.Write($newBytes, 0, $newBytes.Length); $fs.Flush($true) } finally { $fs.Dispose() }
    # <test-seam:after-tmp>
    if ((Get-B64 ([IO.File]::ReadAllBytes($tmp))) -cne (Get-B64 $newBytes)) { throw 'the new file does not read back as written' }
} catch { Remove-Tmp; Refuse 1 "WRITE FAILED: the new settings could not be written ($($_.Exception.Message)). Nothing was changed." }

if (-not $exists) {
    # <test-seam:before-move>
    if ([IO.File]::Exists($file)) { Remove-Tmp; Refuse 1 'WRITE FAILED: settings.json changed while this ran. Nothing was changed; run this again.' }
    try { [IO.File]::Move($tmp, $file) } catch {
        Remove-Tmp
        if ([IO.File]::Exists($file)) { Refuse 1 'WRITE FAILED: settings.json changed while this ran. Nothing was changed; run this again.' }
        Refuse 1 "WRITE FAILED: the new settings could not be put in place ($($_.Exception.Message)). Nothing was changed."
    }
} else {
    # Still the bytes this run read? Then swap. (Anything saved in the short gap before the swap is caught below.)
    try { $nowBytes = [IO.File]::ReadAllBytes($file) } catch { Remove-Tmp; Refuse 1 "WRITE FAILED: settings.json could not be read again ($($_.Exception.Message)). Nothing was changed." }
    if ((Get-B64 $nowBytes) -cne (Get-B64 $origBytes)) { Remove-Tmp; Refuse 1 'WRITE FAILED: settings.json changed while this ran. Nothing was changed; run this again.' }
    # <test-seam:before-replace>
    try { [IO.File]::Replace($tmp, $file, $bak) } catch {
        $err = $_.Exception.Message
        Remove-Tmp
        # The swap failed. Look at what is actually there now, and say so; never guess (Codex PR 17 r1).
        $nowB64 = $null
        try { if ([IO.File]::Exists($file)) { $nowB64 = Get-B64 ([IO.File]::ReadAllBytes($file)) } } catch { }
        if ($nowB64 -ceq (Get-B64 $origBytes)) { Refuse 1 "WRITE FAILED: the new settings could not be put in place ($err). Nothing was changed." }
        # Replace can fail after moving the old file to the backup name. Then, and only then, the backup is moved
        # back: File.Move never overwrites, so a settings.json another program made meanwhile is never replaced.
        if (-not [IO.File]::Exists($file) -and [IO.File]::Exists($bak)) {
            try {
                if ((Get-B64 ([IO.File]::ReadAllBytes($bak))) -ceq (Get-B64 $origBytes)) {
                    [IO.File]::Move($bak, $file)
                    if ((Get-B64 ([IO.File]::ReadAllBytes($file))) -ceq (Get-B64 $origBytes)) { Refuse 1 "WRITE FAILED: the new settings could not be put in place ($err). Your settings were put back as they were." }
                }
            } catch [System.Management.Automation.ExitException] { throw } catch { }
        }
        Refuse 1 "CHECK NEEDED: the new settings could not be put in place ($err), and Claude's settings file is not as it was. The copy from before this run is $bakName in the .claude folder, if it is there. Do not run this again; tell Riaan."
    }
    # The backup is what settings.json held at the moment of the swap. If that is not what this run read, another
    # program saved settings.json in the gap. Nothing is swapped back (that could overwrite a still newer save); the
    # person is told only what was verified (Codex PR 17 r1, r2).
    # <test-seam:after-replace>
    $bakB64 = $null; $bakErr = ''
    try { $bakB64 = Get-B64 ([IO.File]::ReadAllBytes($bak)) } catch { $bakErr = $_.Exception.Message }
    if ($null -eq $bakB64) {
        Refuse 1 "CHECK NEEDED: the copy of the earlier settings, $bakName in the .claude folder, could not be checked after the change ($bakErr). Claude's settings file needs checking. Do not run this again; tell Riaan."
    }
    if ($bakB64 -cne (Get-B64 $origBytes)) {
        Refuse 1 "CHECK NEEDED: another program saved Claude's settings file at the same moment as this run; the version it had saved is $bakName in the .claude folder. Claude's settings file needs checking. Do not run this again; tell Riaan."
    }
}
# Read back what is now in place. A failure here comes after the swap, so it is never reported as "nothing changed".
# <test-seam:before-readback>
try { $why = Test-Result (Get-Text ([IO.File]::ReadAllBytes($file))) } catch { $why = $_.Exception.Message }
if ($why) {
    $prev = $(if ($exists) { "The copy from before this run is $bakName in the .claude folder." } else { 'There was no settings file before this run.' })
    Refuse 1 "CHECK NEEDED: Claude's settings file could not be checked after the change ($why). $prev Do not run this again; tell Riaan."
}

Say 'AUTO-UPDATE ON'
switch ($was) {
    'folder' { Say 'Switched HandsUp from a copied folder to GitHub with automatic updates. It takes effect after Claude is fully quit and opened again.' }
    'none'   { Say 'Automatic updates from GitHub are on. They take effect after Claude is fully quit and opened again.' }
    default  { Say 'Automatic updates are on. They take effect after Claude is fully quit and opened again.' }
}
exit 0
