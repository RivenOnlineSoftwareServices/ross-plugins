# handsup-find.ps1 - shared by the HandsUp hooks.
# Finds the HandsUp workspace for the folder a chat runs in, or returns $null.
# A chat belongs to HandsUp when its folder is the workspace itself
# (%USERPROFILE%\HandsUp\<short name>\, which holds handsup.json) or is the
# scheme's synced SharePoint library (a folder inside it, or the folder directly
# above it) that a workspace's handsup.json names as "library". Anything else returns $null, so the hooks
# stay silent in chats that are not HandsUp work.

function Get-NormalPath([string]$p) {
    # Lower-case, no trailing backslash, forward slashes turned back: a stable key
    # for comparing two folder paths on Windows (paths are case-insensitive here).
    if (-not $p) { return '' }
    return $p.Replace('/', '\').TrimEnd('\').ToLowerInvariant()
}

function Read-HandsUpJson([string]$file) {
    # $null when the file is missing or is not valid JSON: never throw from a hook.
    try { return Get-Content -LiteralPath $file -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json } catch { return $null }
}

function Get-HandsUpSetting($cfg, [string]$name, $default) {
    # One setting from handsup.json's "settings" block, or $default when the block
    # or the setting is missing (workspaces set up before settings existed).
    # Changed with /handsup:settings. Known settings and their defaults:
    #   autoStart  "greet" | "quiet" | "off"  (default "greet")
    #   autoLog    true | false                (default true)
    #   changedFilesDays  0-30, 0 = off        (default 7)
    # A value of the wrong type or outside its allowed values (for example
    # "autoLog": "false" as a string) is ignored and the default is used.
    if ($cfg -and $cfg.settings -and ($cfg.settings.PSObject.Properties.Name -contains $name)) {
        $v = $cfg.settings.$name
        if ($null -eq $v) { return $default }
        if ($default -is [bool]) { if ($v -is [bool]) { return $v }; return $default }
        if ($default -is [int]) {
            # changedFilesDays is documented as 0-30: anything outside uses the default.
            if ($name -eq 'changedFilesDays' -and $v -is [ValueType] -and ([double]$v -lt 0 -or [double]$v -gt 30)) { return $default }
            if (($v -is [int] -or $v -is [long] -or $v -is [double] -or $v -is [decimal]) -and [math]::Floor([double]$v) -eq [double]$v) {
                return [int][math]::Max(-1000, [math]::Min(1000, [double]$v))
            }
            return $default
        }
        if ($default -is [string]) {
            if ($v -is [string] -and $name -eq 'autoStart' -and @('greet', 'quiet', 'off') -notcontains $v.ToLowerInvariant()) { return $default }
            if ($v -is [string]) { return $v }
            return $default
        }
        return $v
    }
    return $default
}

function Test-LibraryOverlap([string]$wsPath, [string]$library) {
    # True when the scheme library equals the workspace or contains it. That is a
    # misconfiguration: every edit in the library counts as work, so the workspace
    # log.md could never count as logging. Text comparison only, no disk access.
    $wk = Get-NormalPath $wsPath; $lk = Get-NormalPath $library
    if (-not $wk -or -not $lk) { return $false }
    return ($lk -eq $wk -or $wk.StartsWith($lk + '\'))
}

function Get-Section([string]$file, [string]$heading, [int]$max) {
    # The lines under the first Markdown heading (# to ###### then exactly $heading,
    # optional closing #s) up to the next Markdown heading, blank lines skipped, at
    # most $max. Bold lines and lines that merely start with the words are not
    # headings. Returns @{ Ok; Found; Lines }. Ok is $false when
    # the file cannot be read, so a failed read is never reported as "none listed".
    $r = @{ Ok = $true; Found = $false; Lines = @() }
    $all = $null
    try { $all = [IO.File]::ReadAllLines($file, (New-Object Text.UTF8Encoding $false)) } catch { $r.Ok = $false; return $r }
    $res = New-Object System.Collections.Generic.List[string]
    $want = '^ {0,3}#{1,6}\s+' + [regex]::Escape($heading) + '\s*#*\s*$'
    $fence = ''
    foreach ($l in $all) {
        # Lines inside a fenced code block (``` or ~~~) are never headings.
        $fm = [regex]::Match($l, '^ {0,3}(`{3,}|~{3,})')
        if ($fm.Success) {
            $mark = $fm.Groups[1].Value
            if (-not $fence) { $fence = $mark.Substring(0, 1) * $mark.Length }
            elseif ($mark[0] -eq $fence[0] -and $mark.Length -ge $fence.Length) { $fence = '' }
        }
        $isHeading = (-not $fence) -and (-not $fm.Success)
        if (-not $r.Found) {
            if ($isHeading -and $l -match $want) { $r.Found = $true }
            continue
        }
        if ($isHeading -and $l -match '^ {0,3}#{1,6}(\s|$)') { break }
        if ($l.Trim()) { $res.Add($l); if ($res.Count -ge $max) { break } }
    }
    $r.Lines = $res.ToArray()
    return $r
}

function Find-HandsUpMatches([string]$cwd) {
    # Every workspace this folder belongs to (an array, possibly empty). A chat in
    # a workspace itself is always exactly that workspace. A chat in a library (or
    # the folder above libraries) can match several workspaces: the caller must
    # not pick one silently.
    $c = Get-NormalPath $cwd
    if (-not $c) { return @() }

    # 1. The chat runs in the workspace itself. Only a folder directly inside
    # %USERPROFILE%\HandsUp counts: a handsup.json anywhere else (a shared
    # library folder others can write to) is never trusted.
    $root = Join-Path $env:USERPROFILE 'HandsUp'
    $own = Join-Path $cwd 'handsup.json'
    if ((Get-NormalPath (Split-Path -Parent $c)) -eq (Get-NormalPath $root) -and (Test-Path -LiteralPath $own)) {
        $j = Read-HandsUpJson $own
        if ($j) {
            $wp = $cwd.TrimEnd('\')
            return @([pscustomobject]@{ Path = $wp; Config = $j; InWorkspace = $true; Misconfigured = (Test-LibraryOverlap $wp ([string]$j.library)) })
        }
    }

    # 2. The chat runs in (or under) a scheme library that a workspace names.
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    $found = @()
    foreach ($d in Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue) {
        # Each workspace on its own: a broken one (bad JSON, a library value that
        # is not a usable path) is skipped and the next one is still checked.
        try {
            $f = Join-Path $d.FullName 'handsup.json'
            if (-not (Test-Path -LiteralPath $f)) { continue }
            $j = Read-HandsUpJson $f
            if (-not $j -or -not ($j.library -is [string]) -or -not [IO.Path]::IsPathRooted($j.library)) { continue }
            $lib = Get-NormalPath $j.library
            if (-not $lib) { continue }
            # Also the folder directly above the library (the synced organisation
            # folder, which can hold several of the scheme's libraries), but never
            # the user's home folder itself, which sits above everything.
            $parent = Get-NormalPath ([IO.Path]::GetDirectoryName($j.library.TrimEnd('\', '/')))
            # A drive root (D:) or a UNC server or share root is never "the folder above
            # the library": that would claim every chat opened there.
            $rootLike = ($c -match '^[a-z]:$' -or $c -match '^\\\\[^\\]+(\\[^\\]+)?$')
            $isParent = ($parent -and $c -eq $parent -and $c -ne (Get-NormalPath $env:USERPROFILE) -and -not $rootLike)
            if ($c -eq $lib -or $c.StartsWith($lib + '\') -or $isParent) {
                $found += [pscustomobject]@{ Path = $d.FullName; Config = $j; InWorkspace = $false; Misconfigured = (Test-LibraryOverlap $d.FullName $j.library) }
            }
        } catch { continue }
    }
    return $found
}

function Find-HandsUpWorkspace([string]$cwd) {
    # The one workspace for this folder, or $null when there is none OR when more
    # than one matches (never silently choose: use Find-HandsUpMatches to tell).
    $m = @(Find-HandsUpMatches $cwd)
    if ($m.Count -eq 1) { return $m[0] }
    return $null
}
