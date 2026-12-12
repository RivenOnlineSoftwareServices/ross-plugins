# Tests for scripts\auto-update.ps1 (HandsUp 0.3.8) and the release version rule.
# Runs the script with USERPROFILE pointed at a scratch folder, so the real settings.json is never touched.
#   powershell -NoProfile -ExecutionPolicy Bypass -File tests\autoupdate-test.ps1 -Root <scratch folder>
param([Parameter(Mandatory = $true)][string]$Root)
$ErrorActionPreference = 'Stop'
$fail = 0
function Check($name, $cond) { if ($cond) { "PASS $name" } else { "FAIL $name"; $script:fail++ } }

# Same scratch guard as the other suites: only a missing, empty or marked folder is wiped.
$rootMarker = '.handsup-test-scratch'
if (-not $Root -or $Root -notmatch '^([A-Za-z]:[\\/]|\\\\)') { 'REFUSED: -Root must be a full path to a scratch folder.'; exit 2 }
try { $Root = [IO.Path]::GetFullPath($Root) } catch { 'REFUSED: -Root is not a valid path.'; exit 2 }
if ($Root.TrimEnd('\') -eq [IO.Path]::GetPathRoot($Root).TrimEnd('\')) { 'REFUSED: -Root is a drive root or share root.'; exit 2 }
$Root = $Root.TrimEnd('\')
if ((Test-Path -LiteralPath $Root) -and (@(Get-ChildItem -LiteralPath $Root -Force).Count -gt 0) -and -not (Test-Path -LiteralPath (Join-Path $Root $rootMarker))) {
    "REFUSED: $Root is not empty and is not a HandsUp test scratch folder; nothing was deleted."; exit 2
}
if (Test-Path -LiteralPath $Root) { Remove-Item -LiteralPath $Root -Recurse -Force }
New-Item -ItemType Directory -Force $Root | Out-Null
Set-Content -LiteralPath (Join-Path $Root $rootMarker) 'HandsUp auto-update tests: this folder is wiped on every run.'

$script = Join-Path $PSScriptRoot '..\scripts\auto-update.ps1'
$realProfile = $env:USERPROFILE; $realPath = $env:Path
$dir = Join-Path $Root '.claude'; $file = Join-Path $dir 'settings.json'; $bak = $null
# Each run makes its own backup, settings.json.handsup-bak-<date>-<id> (Codex r7). The newest, or a path that does not exist.
function Get-Bak { $b = @(Get-ChildItem -LiteralPath $dir -Force -Filter 'settings.json.handsup-bak-*' -ErrorAction SilentlyContinue | Where-Object { $_.Name -ne $staleName } | Sort-Object LastWriteTimeUtc); if ($b.Count) { return $b[-1].FullName } return (Join-Path $dir 'no-backup') }
$staleName = 'settings.json.handsup-bak-20200101-000000-aaaaaaaa'
$known = Join-Path $dir 'plugins\known_marketplaces.json'
$utf8 = New-Object Text.UTF8Encoding $false

# Untyped on purpose: a [string] parameter turns $null into '' and would write an empty file for "no file".
function Reset($settings, $knownJson = $null) {
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    New-Item -ItemType Directory -Force (Join-Path $dir 'plugins') | Out-Null
    if ($null -ne $settings) { [IO.File]::WriteAllText($file, $settings, $utf8) }
    if ($knownJson) { [IO.File]::WriteAllText($known, $knownJson, $utf8) }
}
$realPF = $env:ProgramFiles; $realLocal = $env:LOCALAPPDATA
# -NoGit: Git is neither on PATH nor in its usual install folders (those point into the scratch folder).
# -GitInstalledNotOnPath: as -NoGit, but a git.exe sits in the scratch "Program Files\Git\cmd" (just installed).
function Run([switch]$NoGit, [switch]$GitInstalledNotOnPath, [string]$With = $script) {
    $env:USERPROFILE = $Root
    if ($NoGit -or $GitInstalledNotOnPath) {
        $env:Path = (($realPath -split ';') | Where-Object { $_ -and -not (Test-Path -LiteralPath (Join-Path $_ 'git.exe')) -and -not (Test-Path -LiteralPath (Join-Path $_ 'git.cmd')) }) -join ';'
        $pf = Join-Path $Root 'pf'
        $With = New-SeamCopy 'git' ("`$stdGit = @('" + (Join-Path $pf 'Git\cmd\git.exe') + "')") $With
        if (Test-Path -LiteralPath $pf) { Remove-Item -LiteralPath $pf -Recurse -Force }
        if ($GitInstalledNotOnPath) { New-Item -ItemType Directory -Force (Join-Path $pf 'Git\cmd') | Out-Null; Set-Content (Join-Path $pf 'Git\cmd\git.exe') 'x' }
    }
    try { $o = powershell -NoProfile -ExecutionPolicy Bypass -File $With 2>&1 | Out-String; $script:code = $LASTEXITCODE }
    finally { $env:USERPROFILE = $realProfile; $env:Path = $realPath }
    return $o
}
# Fault injection without anything in the shipped script: a copy in the scratch folder gets code at one of its
# "# <test-seam:NAME>" comment lines (Codex r3). The copy must differ from the script, or the test is void.
function New-SeamCopy([string]$seam, [string]$code, [string]$From = $script) {
    $t = [IO.File]::ReadAllText($From)
    $m = "# <test-seam:$seam>"
    if (([regex]::Matches($t, [regex]::Escape($m))).Count -ne 1) { throw "seam $seam not found exactly once" }
    $copy = Join-Path $Root ("seam-$seam-" + [guid]::NewGuid().ToString('N').Substring(0, 6) + '.ps1')
    [IO.File]::WriteAllText($copy, $t.Replace($m, $code), (New-Object Text.UTF8Encoding $false))
    if ([IO.File]::ReadAllText($copy) -eq $t) { throw "seam $seam did not apply" }
    return $copy
}
function Canon($o) { return ($o | ConvertTo-Json -Depth 100 -Compress) }
# The settings with the two expected changes taken out again, for comparing everything else.
function Without-Changes([string]$json) {
    $o = $json | ConvertFrom-Json
    if ($o.PSObject.Properties['extraKnownMarketplaces']) { $o.extraKnownMarketplaces.PSObject.Properties.Remove('ross'); if (-not @($o.extraKnownMarketplaces.PSObject.Properties).Count) { $o.PSObject.Properties.Remove('extraKnownMarketplaces') } }
    if ($o.PSObject.Properties['env']) { $o.env.PSObject.Properties.Remove('FORCE_AUTOUPDATE_PLUGINS'); if (-not @($o.env.PSObject.Properties).Count) { $o.PSObject.Properties.Remove('env') } }
    return (Canon $o)
}
function Is-On([string]$json) {
    $o = $json | ConvertFrom-Json; $e = $o.extraKnownMarketplaces.ross
    return ($e.source.source -eq 'github' -and $e.source.repo -eq 'RivenOnlineSoftwareServices/ross-plugins' -and $e.autoUpdate -eq $true -and -not $e.source.PSObject.Properties['ref'] -and $o.env.FORCE_AUTOUPDATE_PLUGINS -eq '1')
}

# A settings file shaped like a real one: hooks with Windows paths, unicode, empty and one-item arrays, numbers, nulls.
$zip = @'
{
  "model": "opus",
  "permissions": { "allow": ["Bash(git status)"], "deny": [], "additionalDirectories": ["C:\\Users\\Bernard\\Documents"] },
  "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "powershell -File \"C:\\x\\y.ps1\"", "timeout": 15 } ] } ] },
  "env": { "MY_VAR": "caf\u00e9 <b> & 'q'" },
  "cleanupPeriodDays": 30, "ratio": 1.5, "nothing": null, "flag": false,
  "when": "2026-12-11T10:00:00Z", "msDate": "\\/Date(1700000000000)\\/", "big": 9007199254740993, "msDate2": "\/Date(1700000000000)\/",
  "deep": { "a": { "b": { "c": { "d": { "e": [ [ 1 ], [ ], { "f": "g" } ] } } } } },
  "extraKnownMarketplaces": {
    "ross": { "source": { "source": "directory", "path": "__ZIP__" } },
    "other": { "source": { "source": "github", "repo": "someone/else" }, "autoUpdate": false }
  },
  "enabledPlugins": { "handsup@ross": true }
}
'@
# A real copy of this repository, as Bernard's unzipped folder is (the script checks the folder is HandsUp's).
$zipDir = Join-Path $Root 'ross-plugins-main'
New-Item -ItemType Directory -Force (Join-Path $zipDir '.claude-plugin'), (Join-Path $zipDir 'plugins\handsup\.claude-plugin') | Out-Null
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\..\..\.claude-plugin\marketplace.json') -Destination (Join-Path $zipDir '.claude-plugin\marketplace.json')
Copy-Item -LiteralPath (Join-Path $PSScriptRoot '..\.claude-plugin\plugin.json') -Destination (Join-Path $zipDir 'plugins\handsup\.claude-plugin\plugin.json')
$zip = $zip.Replace('__ZIP__', $zipDir.Replace('\', '\\'))
# Another folder registered under the same name is NOT HandsUp's.
$strange = Join-Path $Root 'strange'; New-Item -ItemType Directory -Force (Join-Path $strange '.claude-plugin') | Out-Null
Set-Content (Join-Path $strange '.claude-plugin\marketplace.json') '{ "name": "ross", "plugins": [ { "name": "other", "source": "./x" } ] }'

# 1. The zip install (a copied folder) is switched to GitHub with auto-update; everything else is kept.
Reset $zip
$o = Run
$after = [IO.File]::ReadAllText($file)
Check 'zip install: exit 0, AUTO-UPDATE ON, says it switched and to restart Claude' ($code -eq 0 -and $o -match 'AUTO-UPDATE ON' -and $o -match 'Switched HandsUp from a copied folder' -and $o -match 'quit and opened again')
Check 'zip install: ross is GitHub with autoUpdate true and FORCE_AUTOUPDATE_PLUGINS is 1' (Is-On $after)
Check 'zip install: every other setting is unchanged (hooks, arrays, unicode, numbers, null, other marketplace, env var)' ((Without-Changes $after) -eq (Without-Changes $zip))
Check 'zip install: the other marketplace keeps autoUpdate false' ((($after | ConvertFrom-Json).extraKnownMarketplaces.other.autoUpdate) -eq $false)
Check 'zip install: a backup of the old file exists and equals it' ((Test-Path -LiteralPath (Get-Bak)) -and ([IO.File]::ReadAllText((Get-Bak)) -eq $zip))
Check 'zip install: the file has no byte-order mark' ([IO.File]::ReadAllBytes($file)[0] -ne 0xEF)

# 2. Running it again changes nothing.
$before = [IO.File]::ReadAllBytes($file)
$o = Run
Check 'second run: exit 0, says already on, file bytes unchanged' ($code -eq 0 -and $o -match 'Already on' -and ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -eq [Convert]::ToBase64String($before)))

# 3. No Git: refuse and change nothing.
Reset $zip
$o = Run -NoGit
Check 'no Git: exit 2, GIT MISSING, file unchanged, no backup' ($code -eq 2 -and $o -match 'GIT MISSING' -and ([IO.File]::ReadAllText($file) -eq $zip) -and -not (Test-Path -LiteralPath (Get-Bak)))
Reset $zip
$o = Run -GitInstalledNotOnPath
Check 'Git just installed (not on this window''s PATH yet, but in Program Files\Git\cmd): goes ahead, exit 0' ($code -eq 0 -and $o -match 'AUTO-UPDATE ON' -and (Is-On ([IO.File]::ReadAllText($file))))

# 3b. Codex r1: date-like strings, big numbers and deep nesting survive as text, not only as parsed values.
Reset $zip
$o = Run
$raw = [IO.File]::ReadAllText($file)
Check 'date-like strings, a 16-digit number and deep nesting come back unchanged in the file text' ($code -eq 0 -and $raw.Contains('2026-12-11T10:00:00Z') -and $raw.Contains('9007199254740993') -and $raw.Contains('Date(1700000000000)') -and (($raw | ConvertFrom-Json).deep.a.b.c.d.e.Count -eq 3))

# 3c. v2 write path: a temp file, checked, then swapped in with File.Replace; this run's own backup is the old file.
function Get-Temps { return @(Get-ChildItem -LiteralPath $dir -Force -Filter 'settings.json.handsup-new-*') }
Reset $zip
$stale = Join-Path $dir $staleName
[IO.File]::WriteAllText($stale, '{ "stale": "backup from an earlier run" }')
$o = Run
Check 'an old backup is left alone; this run''s backup is the old file; no temp file left' ($code -eq 0 -and ([IO.File]::ReadAllText($stale) -eq '{ "stale": "backup from an earlier run" }') -and ([IO.File]::ReadAllText((Get-Bak)) -eq $zip) -and (Is-On ([IO.File]::ReadAllText($file))) -and (Get-Temps).Count -eq 0)
# Codex r7: two runs never share a backup: each keeps its own original.
Reset '{ "model": "first" }'
$o1 = Run
$b1 = Get-Bak
[IO.File]::WriteAllText($file, '{ "model": "second" }')
$o2 = Run
$b2 = Get-Bak
Check 'two runs make two different backups, each holding its own original' ($b1 -ne $b2 -and ([IO.File]::ReadAllText($b1) -eq '{ "model": "first" }') -and ([IO.File]::ReadAllText($b2) -eq '{ "model": "second" }'))

# 3d. Failures before the swap change nothing and leave no temp file.
Reset $zip
$o = Run -With (New-SeamCopy 'after-tmp' "throw 'test: the temp file fails'")
Check 'temp file fails: exit 1, WRITE FAILED, nothing changed, no temp left' ($code -eq 1 -and $o -match 'WRITE FAILED: the new settings could not be written' -and $o -match 'Nothing was changed' -and ([IO.File]::ReadAllText($file) -eq $zip) -and (Get-Temps).Count -eq 0)
Reset $zip
$o = Run -With (New-SeamCopy 'before-replace' "`$bak = Join-Path `$dir 'no-such-folder\x'")
Check 'the swap itself fails (backup path unusable): exit 1, WRITE FAILED, nothing changed, no temp left' ($code -eq 1 -and $o -match 'WRITE FAILED' -and ([IO.File]::ReadAllText($file) -eq $zip) -and (Get-Temps).Count -eq 0)
# Rung 2: the process dies just before the swap (a crash, a power cut): settings.json is untouched.
Reset $zip
$o = Run -With (New-SeamCopy 'before-replace' '[Environment]::Exit(9)')
Check 'process killed just before the swap: settings.json is exactly the old file' ($code -eq 9 -and ([IO.File]::ReadAllText($file) -eq $zip))
Reset $zip
$o = Run -With (New-SeamCopy 'after-tmp' '[Environment]::Exit(9)')
Check 'process killed after writing the temp file: settings.json is exactly the old file' ($code -eq 9 -and ([IO.File]::ReadAllText($file) -eq $zip))
# A read-only settings.json, or one held open by another program, cannot be replaced: nothing changes.
Reset $zip
(Get-Item -LiteralPath $file).IsReadOnly = $true
try { $o = Run } finally { (Get-Item -LiteralPath $file).IsReadOnly = $false }
Check 'read-only settings.json: exit 1, WRITE FAILED, nothing changed, no temp left' ($code -eq 1 -and $o -match 'WRITE FAILED' -and $o -match 'Nothing was changed' -and ([IO.File]::ReadAllText($file) -eq $zip) -and (Get-Temps).Count -eq 0)
Reset $zip
$hold = New-Object IO.FileStream($file, [IO.FileMode]::Open, [IO.FileAccess]::Read, [IO.FileShare]::Read)
try { $o = Run } finally { $hold.Dispose() }
Check 'settings.json held open by another program: exit 1, WRITE FAILED, unchanged' ($code -eq 1 -and $o -match 'WRITE FAILED' -and ([IO.File]::ReadAllText($file) -eq $zip))

# 3d2. Another program saves settings.json while this runs: its version is never lost.
Reset $zip
$o = Run -With (New-SeamCopy 'after-tmp' "[IO.File]::AppendAllText(`$file, ' ')")
Check 'changed before the swap: exit 1, WRITE FAILED, caught by the compare (not the swap-back), the other version kept, no temp left' ($code -eq 1 -and $o -match 'changed while this ran. Nothing was changed; run this again' -and $o -notmatch 'put back' -and ([IO.File]::ReadAllText($file) -eq ($zip + ' ')) -and (Get-Temps).Count -eq 0)
Reset $zip
$o = Run -With (New-SeamCopy 'before-replace' "[IO.File]::AppendAllText(`$file, ' ')")
Check 'changed in the gap just before the swap: exit 1, CHECK NEEDED naming the file that holds the other version, nothing swapped back' ($code -eq 1 -and $o -match 'CHECK NEEDED: another program saved' -and $o -notmatch 'is now in place' -and $o.Contains((Split-Path (Get-Bak) -Leaf)) -and ([IO.File]::ReadAllText((Get-Bak)) -eq ($zip + ' ')) -and (Is-On ([IO.File]::ReadAllText($file))))
# Codex PR 17 r2: a backup that cannot be read after the swap is reported as unchecked, never as another program's save.
Reset $zip
$o = Run -With (New-SeamCopy 'after-replace' "[IO.File]::Delete(`$bak)")
Check 'backup unreadable after the swap: exit 1, CHECK NEEDED saying the copy could not be checked (not "another program saved")' ($code -eq 1 -and $o -match 'CHECK NEEDED: the copy of the earlier settings, settings.json.handsup-bak-' -and $o -match 'could not be checked' -and $o -notmatch 'another program saved')
# Codex PR 17 r1: the swap fails half-way (the old file already moved to the backup name): moved back only when safe.
Reset $zip
$o = Run -With (New-SeamCopy 'before-replace' "[IO.File]::Move(`$file, `$bak); `$tmp = 'C:/no-such-folder-handsup/x'")
Check 'swap fails half-way: exit 1, WRITE FAILED, settings put back exactly' ($code -eq 1 -and $o -match 'WRITE FAILED' -and $o -match 'put back as they were' -and ([IO.File]::ReadAllText($file) -eq $zip))
Reset $zip
$o = Run -With (New-SeamCopy 'before-replace' "[IO.File]::Move(`$file, `$bak); [IO.File]::WriteAllText(`$file, '{ `"theirs`": 1 }'); `$tmp = 'C:/no-such-folder-handsup/x'")
Check 'swap fails and settings.json is not the old file: exit 1, CHECK NEEDED naming the backup, nothing overwritten' ($code -eq 1 -and $o -match 'CHECK NEEDED' -and $o -notmatch 'Nothing was changed' -and $o.Contains((Split-Path (Get-Bak) -Leaf)) -and ([IO.File]::ReadAllText($file) -eq '{ "theirs": 1 }') -and ([IO.File]::ReadAllText((Get-Bak)) -eq $zip))
# Codex PR 17 r1: a failure after the swap is never reported as "nothing changed".
Reset $zip
$o = Run -With (New-SeamCopy 'before-readback' "[IO.File]::WriteAllText(`$file, '{')")
Check 'read-back after the swap fails: exit 1, CHECK NEEDED naming the backup, never "nothing changed"' ($code -eq 1 -and $o -match 'CHECK NEEDED: Claude''s settings file could not be checked' -and $o -notmatch 'Nothing was changed' -and $o.Contains((Split-Path (Get-Bak) -Leaf)) -and ([IO.File]::ReadAllText((Get-Bak)) -eq $zip))
Reset $zip
$o = Run -With (New-SeamCopy 'before-readback' "[IO.File]::Delete(`$file)")
Check 'settings.json gone right after the swap: exit 1, CHECK NEEDED' ($code -eq 1 -and $o -match 'CHECK NEEDED' -and $o -notmatch 'Nothing was changed')
Reset $null
$o = Run -With (New-SeamCopy 'before-readback' "[IO.File]::WriteAllText(`$file, '{')")
Check 'no settings.json before, read-back fails: exit 1, CHECK NEEDED saying there was none before' ($code -eq 1 -and $o -match 'CHECK NEEDED' -and $o -match 'no settings file before')
# Codex PR 17 r1: a UTF-8 byte-order mark is kept, so no byte outside the two values changes.
Reset $null
[IO.File]::WriteAllBytes($file, [byte[]](@([byte]0xEF, [byte]0xBB, [byte]0xBF) + $utf8.GetBytes('{ "model": "opus" }')))
$o = Run
$nb = [IO.File]::ReadAllBytes($file)
Check 'settings.json with a byte-order mark: on, and the mark is kept' ($code -eq 0 -and $nb.Length -gt 4 -and $nb[0] -eq 0xEF -and $nb[1] -eq 0xBB -and $nb[2] -eq 0xBF -and $nb[3] -eq 0x7B -and (Is-On ($utf8.GetString($nb, 3, $nb.Length - 3))))

# Codex r4: with no settings.json, it is never created in place: a temp file is written, checked, then moved in.
Reset $null
$o = Run -With (New-SeamCopy 'after-tmp' "throw 'test: fails after the write'")
Check 'no settings.json before, write fails: exit 1, WRITE FAILED, no settings.json and no temp file left' ($code -eq 1 -and $o -match 'WRITE FAILED: the new settings could not be written' -and -not (Test-Path -LiteralPath $file) -and (Get-Temps).Count -eq 0)
Reset $null
$o = Run -With (New-SeamCopy 'before-move' "[IO.File]::WriteAllText(`$file, '{ `"theirs`": true }')")
Check 'no settings.json before, another program makes one meanwhile: exit 1, theirs kept, no temp file left' ($code -eq 1 -and $o -match 'changed while this ran' -and ([IO.File]::ReadAllText($file) -eq '{ "theirs": true }') -and (Get-Temps).Count -eq 0)
Reset $null
$o = Run
Check 'no settings.json before: created through the temp file, on, no temp file left' ($code -eq 0 -and (Is-On ([IO.File]::ReadAllText($file))) -and (Get-Temps).Count -eq 0)
Check 'the shipped script reads no HANDSUP_TEST_ variable at all (every fault seam is a comment line)' (-not ([IO.File]::ReadAllText($script) -match 'HANDSUP_TEST_'))

# 3e. Codex r1 P1: a folder registered as "ross" that is not a copy of this repository is left alone.
$strangeJson = '{ "extraKnownMarketplaces": { "ross": { "source": { "source": "directory", "path": "' + $strange.Replace('\', '\\') + '" } } } }'
Reset $strangeJson
$o = Run
Check 'a folder named ross that is not HandsUp''s: exit 2, OTHER SOURCE, file unchanged' ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq $strangeJson))
$gone = '{ "extraKnownMarketplaces": { "ross": { "source": { "source": "directory", "path": "C:\\no\\such\\folder" } } } }'
Reset $gone
$o = Run
Check 'a folder source that no longer exists: exit 2, OTHER SOURCE, file unchanged' ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq $gone))

# 3f. Codex r1 P1: a present but malformed "ross" entry is refused, never treated as absent.
foreach ($bad in @('{ "extraKnownMarketplaces": { "ross": { "source": null, "custom": "keep" } } }', '{ "extraKnownMarketplaces": { "ross": { "custom": "keep" } } }', '{ "extraKnownMarketplaces": { "ross": "github" } }', '{ "extraKnownMarketplaces": { "ross": null } }')) {
    Reset $bad '{ "ross": { "source": { "source": "github", "repo": "RivenOnlineSoftwareServices/ross-plugins" } } }'
    $o = Run
    Check "malformed ross entry $bad : exit 2, OTHER SOURCE, file unchanged" ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq $bad))
}

# 3g. Codex r1 P2: an existing empty file is not "no settings"; null blocks are absent; other shapes are refused.
foreach ($empty in @('', '   ')) {
    Reset $empty
    $o = Run
    Check "settings.json that exists but is '$empty': exit 1, CANNOT READ, file unchanged" ($code -eq 1 -and $o -match 'CANNOT READ' -and ([IO.File]::ReadAllText($file) -eq $empty))
}
$nulls = '{ "model": "opus", "extraKnownMarketplaces": null, "env": null }'
Reset $nulls
$o = Run
$after = [IO.File]::ReadAllText($file)
Check 'extraKnownMarketplaces and env set to null: treated as absent, auto-update on, model kept' ($code -eq 0 -and (Is-On $after) -and (($after | ConvertFrom-Json).model -eq 'opus'))
foreach ($odd in @('{ "env": "x" }', '{ "env": [1] }', '{ "extraKnownMarketplaces": 5 }', '{ "extraKnownMarketplaces": [] }')) {
    Reset $odd
    $o = Run
    Check "block of the wrong shape $odd : exit 1, CANNOT READ, file unchanged" ($code -eq 1 -and $o -match 'CANNOT READ' -and ([IO.File]::ReadAllText($file) -eq $odd))
}

# 4. An unknown "ross" source is left alone.
$otherRepo = '{ "extraKnownMarketplaces": { "ross": { "source": { "source": "github", "repo": "evil/ross-plugins" } } } }'
Reset $otherRepo
$o = Run
Check 'other repository under the name ross: exit 2, OTHER SOURCE, file unchanged' ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq $otherRepo))
$gitUrl = '{ "extraKnownMarketplaces": { "ross": { "source": { "source": "git", "url": "https://example.com/x.git" } } } }'
Reset $gitUrl
$o = Run
Check 'a git URL source under the name ross: exit 2, OTHER SOURCE, file unchanged' ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq $gitUrl))
Reset '{}' '{ "ross": { "source": { "source": "url", "url": "https://example.com/m.json" } } }'
$o = Run
Check 'no settings entry, but the installed record is another source: exit 2, OTHER SOURCE' ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq '{}'))

# 5. Invalid JSON is never overwritten.
$broken = '{ "model": "opus", '
Reset $broken
$o = Run
Check 'invalid settings.json: exit 1, CANNOT READ, file unchanged' ($code -eq 1 -and $o -match 'CANNOT READ' -and ([IO.File]::ReadAllText($file) -eq $broken))
# Codex r6: JSON that ConvertFrom-Json tolerates but is not JSON is refused too.
foreach ($bad in @('{ "model": "opus", }', "{ // a comment`n `"model`": `"opus`" }", '{ "a": [1, 2, ] }', '{ "a": 1, "a": 2 }', "{ 'a': 1 }")) {
    Reset $bad
    $o = Run
    Check "not strict JSON ($($bad.Replace("`n", ' '))): exit 1, CANNOT READ, file unchanged" ($code -eq 1 -and $o -match 'CANNOT READ' -and ([IO.File]::ReadAllText($file) -eq $bad))
}
# v2: only the two values are edited in the text, so values PowerShell would rewrite are kept byte for byte.
foreach ($v in @('{ "ratio": 1.234567890123456789, "model": "opus" }', '{ "big": 1e5, "model": "opus" }', '{"compact":true,"n":-0.0,"e":1E+2}')) {
    Reset $v
    $o = Run
    $now = [IO.File]::ReadAllText($file)
    Check "values kept as written ($v): exit 0, on, and the original text is still there up to its last brace" ($code -eq 0 -and (Is-On $now) -and $now.StartsWith($v.Substring(0, $v.LastIndexOf('}')).TrimEnd()))
}
$bs = [string][char]92
$dates = '{ "when": "2026-12-11T10:00:00+02:00", "esc": "a' + $bs + 'u00e9' + $bs + 'n' + $bs + '"q' + $bs + '"' + $bs + '/", "model": "opus" }'
if (-not $dates.Contains($bs + 'u00e9')) { throw 'fixture lost its backslashes' }
Reset $dates
$o = Run
$now = [IO.File]::ReadAllText($file)
Check 'a date with an offset and escapes: exit 0 and the escapes are still written exactly as before' ($code -eq 0 -and $now.StartsWith($dates.Substring(0, $dates.LastIndexOf('}')).TrimEnd()))
# The zip fixture: everything outside the two edits is the same text (hooks, unicode escapes, spacing).
Reset $zip
$o = Run
$now = [IO.File]::ReadAllText($file)
$lines = @($zip -split "`n" | Where-Object { $_ -match '"(permissions|hooks|cleanupPeriodDays|when|deep|other)"' })
Check 'zip fixture: the untouched lines are byte for byte the same' ($code -eq 0 -and $lines.Count -eq 6 -and @($lines | Where-Object { -not $now.Contains($_.TrimEnd()) }).Count -eq 0)
# Codex r7: fields the script does not know, on the ross entry or its source, are refused, never dropped.
foreach ($extra in @('"autoUpdate": false, "custom": 1', '"autoUpdate": false')) {
    foreach ($srcExtra in @(', "branch": "x"', ', "path": "sub"', '')) {
        if (-not $extra.Contains('custom') -and -not $srcExtra) { continue }
        $j = '{ "extraKnownMarketplaces": { "ross": { "source": { "source": "github", "repo": "RivenOnlineSoftwareServices/ross-plugins"' + $srcExtra + ' }, ' + $extra + ' } } }'
        Reset $j
        $o = Run
        Check "unknown field on the ross entry or its source ($extra$srcExtra): exit 2, OTHER SOURCE, unchanged" ($code -eq 2 -and $o -match 'OTHER SOURCE' -and ([IO.File]::ReadAllText($file) -eq $j))
    }
}
# Codex r7: malformed UTF-8 is refused, never replaced and written back.
Reset $null
$badBytes = [byte[]](0x7B, 0x22, 0x6E, 0x22, 0x3A, 0x22, 0x61, 0xFF, 0x62, 0x22, 0x7D)   # {"n":"a<FF>b"}
[IO.File]::WriteAllBytes($file, $badBytes)
$o = Run
Check 'malformed UTF-8 byte in a string: exit 1, CANNOT READ, bytes unchanged' ($code -eq 1 -and $o -match 'CANNOT READ' -and ([Convert]::ToBase64String([IO.File]::ReadAllBytes($file)) -eq [Convert]::ToBase64String($badBytes)))
# Rung 2: with no ross entry in settings.json, Claude's own marketplace record must be a clean JSON object.
foreach ($kj in @('[1, 2]', '"x"', '{ "ross": { "source": { "source": "github", "repo": "a/b" } }, }', '{ "ross": 1, "ross": 2 }', '{ "ross": 5 }', '{ "other": 1, }', '{ "other": [1, 2, ] }', '{ "other": 1, "other": 2 }', '{ "ross": { "source": { "source": "github", "repo": "RivenOnlineSoftwareServices/ross-plugins", "path": "sub" } } }')) {
    Reset '{ "model": "opus" }' $kj
    $o = Run
    Check "marketplace record not usable ($kj): refused, settings.json unchanged" ($code -ne 0 -and ($o -match 'CANNOT READ' -or $o -match 'OTHER SOURCE') -and ([IO.File]::ReadAllText($file) -eq '{ "model": "opus" }'))
}
# Codex r6: "already on" needs the right TYPES: the number 1 is not the string "1", and 1 is not true.
foreach ($pair in @(@('FORCE_AUTOUPDATE_PLUGINS as the number 1', '"autoUpdate": true', '1'), @('FORCE_AUTOUPDATE_PLUGINS as true', '"autoUpdate": true', 'true'), @('autoUpdate as the number 1', '"autoUpdate": 1', '"1"'))) {
    $j = '{ "extraKnownMarketplaces": { "ross": { "source": { "source": "github", "repo": "RivenOnlineSoftwareServices/ross-plugins" }, ' + $pair[1] + ' } }, "env": { "FORCE_AUTOUPDATE_PLUGINS": ' + $pair[2] + ' } }'
    Reset $j
    $o = Run
    $p = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    Check "$($pair[0]): not taken as already on; rewritten with true and the string 1" ($code -eq 0 -and $o -notmatch 'Already on' -and (Is-On ([IO.File]::ReadAllText($file))) -and $p.env.FORCE_AUTOUPDATE_PLUGINS -is [string] -and $p.extraKnownMarketplaces.ross.autoUpdate -is [bool])
}
Reset '[1,2]'
$o = Run
Check 'settings.json that is not an object: exit 1, CANNOT READ, file unchanged' ($code -eq 1 -and $o -match 'CANNOT READ' -and ([IO.File]::ReadAllText($file) -eq '[1,2]'))

# 6. No settings.json at all, marketplace added the older way (recorded only in known_marketplaces.json).
Reset $null '{ "ross": { "source": { "source": "github", "repo": "RivenOnlineSoftwareServices/ross-plugins" }, "installLocation": "x" } }'
Check 'fixture: there really is no settings.json before this run' (-not (Test-Path -LiteralPath $file))
$o = Run
Check 'no settings.json, GitHub install: file created with auto-update on, exit 0' ($code -eq 0 -and (Test-Path -LiteralPath $file) -and (Is-On ([IO.File]::ReadAllText($file))) -and $o -match 'Automatic updates are on')
Reset $null
$o = Run
Check 'no settings.json and no marketplace record: file created with auto-update on, exit 0' ($code -eq 0 -and (Is-On ([IO.File]::ReadAllText($file))) -and $o -match 'Automatic updates from GitHub are on')

# 7. A GitHub entry pinned to a branch loses the pin (a pin stops updates); FORCE "0" becomes "1"; other env kept.
$pinned = '{ "env": { "FORCE_AUTOUPDATE_PLUGINS": "0", "KEEP": "me" }, "extraKnownMarketplaces": { "ross": { "source": { "source": "github", "repo": "RivenOnlineSoftwareServices/ross-plugins", "ref": "old-branch" }, "autoUpdate": false } } }'
Reset $pinned
$o = Run
$after = [IO.File]::ReadAllText($file)
Check 'pinned GitHub entry: ref dropped, autoUpdate true, FORCE 1, KEEP kept' ($code -eq 0 -and (Is-On $after) -and (($after | ConvertFrom-Json).env.KEEP -eq 'me'))

# 8. Release rule: the plugin version must go up whenever anything under plugins\handsup changed from origin/main,
#    or installed copies with auto-update on never notice the release.
$plugin = Join-Path $PSScriptRoot '..'
$repoRoot = (Resolve-Path (Join-Path $plugin '..\..')).Path
$here = [version]((Get-Content -LiteralPath (Join-Path $plugin '.claude-plugin\plugin.json') -Raw | ConvertFrom-Json).version)
$baseText = $null
if (Get-Command git -ErrorAction SilentlyContinue) {
    $baseText = (& git -C $repoRoot show 'origin/main:plugins/handsup/.claude-plugin/plugin.json' 2>$null) -join "`n"
    $changed = @(& git -C $repoRoot diff --name-only origin/main -- plugins/handsup 2>$null) + @(& git -C $repoRoot ls-files --others --exclude-standard -- plugins/handsup 2>$null)
}
if ($baseText) {
    $base = [version](($baseText | ConvertFrom-Json).version)
    if (@($changed | Where-Object { $_ }).Count) { Check "plugin changed since origin/main, so its version went up ($base -> $here)" ($here -gt $base) }
    else { Check "nothing changed since origin/main, version equals it ($here)" ($here -eq $base) }
} else { Check 'release rule: the base version on origin/main could be read (git and origin/main are required)' $false }

# 9. Texts: bridgeSend (0.3.8, Riaan 2026-12-11 "Settings should decide. but auto by default") and auto-update.
$texts = @(Get-ChildItem -LiteralPath (Join-Path $plugin 'skills'), (Join-Path $plugin 'templates'), (Join-Path $plugin 'scripts') -Recurse -File -Include *.md, *.ps1)
$old = @($texts | Where-Object { (Get-Content -LiteralPath $_.FullName -Raw -Encoding UTF8) -match "(?s)unless (the person|<name>) approves the exact text in the Bridge's own prompt|send nothing from them unless the person approves|nothing in it is sent without their yes|whose exact text <name> has approved in the Bridge's own prompt" } | ForEach-Object { $_.Name })
Check "no text still says every Bridge message needs approval in the Bridge's prompt ($($old -join ', '))" ($old.Count -eq 0)
$setup = Get-Content -LiteralPath (Join-Path $plugin 'skills\setup\SKILL.md') -Raw -Encoding UTF8
$settingsSkill = Get-Content -LiteralPath (Join-Path $plugin 'skills\settings\SKILL.md') -Raw -Encoding UTF8
Check 'setup asks once about Bridge sending, auto recommended first' ($setup -match 'has no `bridgeSend`' -and $setup -match '"Send questions, updates and answers by themselves \(Recommended\)" \(stored as `"auto"`\) and "Ask me before every message" \(stored as `"ask"`\)')
Check 'setup keeps an existing settings block but adds a missing bridgeSend' ($setup -match 'except that a missing `bridgeSend` is added')
Check 'setup CLAUDE.md block: auto by default, its exceptions, ask, and the never-send list' ($setup -match 'with `"auto"` \(also when it is missing or any other value\)' -and $setup -match 'commits <name> to something, reports a decision or shares a link or document' -and $setup -match 'With `"ask"`, show the exact text of every message' -and $setup -match "never send residents' personal details, ID numbers, bank details, passwords, codes")
Check 'settings skill lists bridgeSend with default auto and keeps the never-send list' ($settingsSkill -match '\| `bridgeSend` \| `"auto"`, `"ask"` \| `"auto"` \|' -and $settingsSkill -match 'never sent' -and $settingsSkill -match 'all four defaults')
Check 'setup turns on auto-update only after a pop-up yes, through the fixed command' ($setup -match '## 6\. Keep HandsUp up to date' -and $setup -match 'Keep HandsUp up to date by itself\? \(Recommended\)' -and $setup -match '\*\*auto-update\*\*\r?\n`powershell -NoProfile -ExecutionPolicy Bypass -EncodedCommand ')
. (Join-Path $plugin 'scripts\launcher.ps1')
Check 'the auto-update command in setup is exactly the launcher for auto-update' ($setup.Contains('`' + (Get-HandsUpLauncher 'auto-update') + '`'))
# Codex r1: every Bridge send path names the whole never-send list, keys and tokens included.
$startSkill = Get-Content -LiteralPath (Join-Path $plugin 'skills\start\SKILL.md') -Raw -Encoding UTF8
$brief = Get-Content -LiteralPath (Join-Path $plugin 'scripts\session-brief.ps1') -Raw -Encoding UTF8
$readme = Get-Content -LiteralPath (Join-Path $repoRoot 'README.md') -Raw -Encoding UTF8
# Codex r2: each check is scoped to the one line that carries the rule, not the whole file.
function Get-RuleLine([string]$text, [string]$anchor) {
    $hits = @(($text -split "`n") | Where-Object { $_.Contains($anchor) })
    if ($hits.Count -ne 1) { return '' }
    return $hits[0]
}
function Test-NeverList([string]$t) { return ($t -match 'personal details' -and $t -match 'ID numbers' -and $t -match 'bank details' -and $t -match 'passwords' -and $t -match 'codes' -and $t -match 'keys' -and $t -match 'tokens') }
$ruleLines = @(
    @('setup Bridge question', $setup, '- only when there is a channel and the existing `handsup.json` `settings` has no `bridgeSend`', $true),
    @('setup CLAUDE.md Bridge bullet', $setup, '- The ROSS Bridge, when connected', $true),
    @('settings table row', $settingsSkill, '| `bridgeSend` |', $true),
    @('start step 5', $startSkill, '5. **ROSS Bridge.**', $true),
    @('session-brief $bridgeNever', $brief, '$bridgeNever = ', $false),
    @('README settings bullet', $readme, '- **`/handsup:settings`**', $true))
foreach ($r in $ruleLines) {
    $line = Get-RuleLine ([string]$r[1]) ([string]$r[2])
    Check "never-send list is complete in the $($r[0]) line (personal details, ID numbers, bank details, passwords, codes, keys, tokens)" (Test-NeverList $line)
    if ($r[3]) { Check "the $($r[0]) line keeps private notes and the private wiki behind a yes" ($line -match 'private notes' -and $line -match 'private wiki') }
}
# The scoped check must fail when one item is missing (shows it is not matching the whole file).
$cut = (Get-RuleLine $settingsSkill '| `bridgeSend` |').Replace('tokens', 'x')
Check 'Test-NeverList fails when tokens is removed from the settings row' (-not (Test-NeverList $cut))
Check 'session-brief auto rule keeps private notes and wiki behind a yes' ($brief -match "passes on anything from their private notes or private wiki")
Check 'Codex r6: a bridgeSend change later in the chat replaces the start-of-chat rule (briefing and settings skill)' ($brief -match 'their new choice replaces this one from then on' -and $settingsSkill -match 'replaces the send setting the briefing named at the start of this chat' -and $settingsSkill -match 'a change to "ask" means every later message in this chat waits for their yes')
Check 'start step 2 points outbox sending at step 5 (no blanket "without their yes")' ($startSkill -match 'nothing in it is sent unless they pick it in step 5')
Check 'setup handles CHECK NEEDED: do not run again, tell Riaan' ($setup -match '`CHECK NEEDED`: .*Do not run the command again' -and $setup -match '`CHECK NEEDED`: .*do not edit the file yourself, give the exact line and tell them to send it to Riaan now')
Check 'Codex PR 17 r1: every outbox line needs a yes to its exact text, whatever bridgeSend says' ($startSkill -match 'every line goes only after their yes to its exact text, whatever `bridgeSend` says')
Check 'library-chat working rules exempt Bridge messages from the general no-send rule' ($brief -match 'except ROSS Bridge messages, which follow the Bridge rule below')
$runPs1 = Get-Content -LiteralPath (Join-Path $plugin 'scripts\run.ps1') -Raw
Check 'run.ps1 knows the auto-update script name' ($runPs1 -match "'auto-update'")

"FAILURES: $fail"
exit $fail
