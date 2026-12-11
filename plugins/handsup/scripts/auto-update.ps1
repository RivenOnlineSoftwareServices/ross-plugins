# auto-update.ps1 - turns on automatic updates of HandsUp (0.3.8).
#
# Called by /handsup:setup through the fixed launcher, only after the person said yes in setup's pop-up.
# No inputs: it always does the same thing to the same file, %USERPROFILE%\.claude\settings.json (user settings).
#
# What it changes, and nothing else:
#   1. extraKnownMarketplaces.ross becomes the GitHub marketplace RivenOnlineSoftwareServices/ross-plugins with
#      "autoUpdate": true. A "ross" entry that is a copied folder (the zip install) is switched to GitHub: the next
#      time Claude starts it fetches the marketplace from GitHub and keeps the installed plugin (measured on Claude
#      Code 2.1.337, 2026-12-11). Any other "ross" source (another repository, a git URL) is left alone: exit 2.
#   2. env.FORCE_AUTOUPDATE_PLUGINS becomes "1". The Claude desktop app runs Claude Code with its own updater off
#      (DISABLE_AUTOUPDATER=1), and then plugins update on start only with this variable set (measured the same day).
# Every other key and value in settings.json is kept.
#
# Refusals change nothing and say why:
#   exit 2 "GIT MISSING"   - Git for Windows is not installed; Claude Code needs it to fetch a GitHub marketplace.
#   exit 2 "OTHER SOURCE"  - the "ross" marketplace points somewhere this script does not recognise.
#   exit 1 "CANNOT READ"   - settings.json is not valid JSON (or cannot be read).
#   exit 1 "WRITE FAILED"  - writing or the read-back failed; the backup is put back.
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

# 2. Read user settings (a missing file is an empty one).
$text = ''
if ([IO.File]::Exists($file)) {
    try { $text = [IO.File]::ReadAllText($file) } catch { Say "CANNOT READ: settings.json could not be read ($($_.Exception.Message)). Nothing was changed."; exit 1 }
}
if ($text.Trim()) {
    try { $s = $text | ConvertFrom-Json } catch { Say 'CANNOT READ: settings.json is not valid JSON. Nothing was changed.'; exit 1 }
    # (-is [pscustomobject] is true for almost anything wrapped by PowerShell, so the type name is compared.)
    if ($null -eq $s -or $s -is [array] -or $s.GetType().FullName -ne 'System.Management.Automation.PSCustomObject') { Say 'CANNOT READ: settings.json does not hold a JSON object. Nothing was changed.'; exit 1 }
} else { $s = New-Object pscustomobject }

# 3. Which source "ross" has now: the settings entry first, else the record Claude Code keeps.
function Get-Prop($o, [string]$n) { if ($null -ne $o -and $o.PSObject.Properties[$n]) { return $o.PSObject.Properties[$n].Value } return $null }
$ekm = Get-Prop $s 'extraKnownMarketplaces'
$cur = Get-Prop (Get-Prop $ekm 'ross') 'source'
if ($null -eq $cur) {
    try { $cur = Get-Prop (Get-Prop ([IO.File]::ReadAllText((Join-Path $dir 'plugins\known_marketplaces.json')) | ConvertFrom-Json) 'ross') 'source' } catch { $cur = $null }
}
$kind = [string](Get-Prop $cur 'source')
$was = 'none'
if ($null -eq $cur) { $was = 'none' }
elseif ($kind -eq 'directory') { $was = 'folder' }
elseif ($kind -eq 'github' -and [string](Get-Prop $cur 'repo') -eq $repo) { $was = 'github' }
else {
    Say 'OTHER SOURCE: the "ross" plugin marketplace on this computer points somewhere HandsUp does not recognise. Nothing was changed; tell Riaan.'
    exit 2
}

# 4. Already done? Then write nothing.
$entry = Get-Prop $ekm 'ross'
$envBlock = Get-Prop $s 'env'
if ($was -eq 'github' -and (Get-Prop $entry 'autoUpdate') -eq $true -and [string](Get-Prop $envBlock 'FORCE_AUTOUPDATE_PLUGINS') -eq '1' -and $null -eq (Get-Prop (Get-Prop $entry 'source') 'ref')) {
    Say 'AUTO-UPDATE ON'
    Say 'Already on: nothing needed changing.'
    exit 0
}

# 5. Change only the two values. (A "ref" pin on the GitHub source is dropped: it would stop updates.)
if ($null -eq $ekm) { $ekm = New-Object pscustomobject; $s | Add-Member -NotePropertyName 'extraKnownMarketplaces' -NotePropertyValue $ekm }
$new = [pscustomobject][ordered]@{ source = [pscustomobject][ordered]@{ source = 'github'; repo = $repo }; autoUpdate = $true }
$ekm | Add-Member -NotePropertyName 'ross' -NotePropertyValue $new -Force
if ($null -eq $envBlock) { $envBlock = New-Object pscustomobject; $s | Add-Member -NotePropertyName 'env' -NotePropertyValue $envBlock }
$envBlock | Add-Member -NotePropertyName 'FORCE_AUTOUPDATE_PLUGINS' -NotePropertyValue '1' -Force

# 6. Back up, write (UTF-8, no BOM), read back and check; on any doubt put the backup back.
$hadFile = [IO.File]::Exists($file)
try {
    if ($hadFile) { [IO.File]::Copy($file, $bak, $true) }
    $json = $s | ConvertTo-Json -Depth 100
    [IO.File]::WriteAllText($file, $json, (New-Object Text.UTF8Encoding $false))
    $chk = [IO.File]::ReadAllText($file) | ConvertFrom-Json
    $e = $chk.extraKnownMarketplaces.ross
    if ($e.source.source -ne 'github' -or $e.source.repo -ne $repo -or $e.autoUpdate -ne $true -or [string]$chk.env.FORCE_AUTOUPDATE_PLUGINS -ne '1') { throw 'read-back does not match' }
    # Every top-level key that was there is still there.
    if ($text.Trim()) {
        foreach ($p in @(($text | ConvertFrom-Json).PSObject.Properties)) {
            if (-not $chk.PSObject.Properties[$p.Name]) { throw "key $($p.Name) went missing" }
        }
    }
} catch {
    $why = $_.Exception.Message
    try { if ($hadFile) { [IO.File]::Copy($bak, $file, $true) } elseif ([IO.File]::Exists($file)) { [IO.File]::Delete($file) } } catch { }
    Say "WRITE FAILED: $why. Your settings were put back as they were."
    exit 1
}

Say 'AUTO-UPDATE ON'
switch ($was) {
    'folder' { Say 'Switched HandsUp from a copied folder to GitHub with automatic updates. It takes effect after Claude is fully quit and opened again.' }
    'none'   { Say 'Automatic updates from GitHub are on. They take effect after Claude is fully quit and opened again.' }
    default  { Say 'Automatic updates are on. They take effect after Claude is fully quit and opened again.' }
}
exit 0
