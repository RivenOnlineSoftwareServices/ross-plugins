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
    try { return Get-Content -LiteralPath $file -Raw -Encoding UTF8 | ConvertFrom-Json } catch { return $null }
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

function Find-HandsUpWorkspace([string]$cwd) {
    $c = Get-NormalPath $cwd
    if (-not $c) { return $null }

    # 1. The chat runs in the workspace itself. Only a folder directly inside
    # %USERPROFILE%\HandsUp counts: a handsup.json anywhere else (a shared
    # library folder others can write to) is never trusted.
    $root = Join-Path $env:USERPROFILE 'HandsUp'
    $own = Join-Path $cwd 'handsup.json'
    if ((Get-NormalPath (Split-Path -Parent $c)) -eq (Get-NormalPath $root) -and (Test-Path -LiteralPath $own)) {
        $j = Read-HandsUpJson $own
        if ($j) { return [pscustomobject]@{ Path = $cwd.TrimEnd('\'); Config = $j; InWorkspace = $true } }
    }

    # 2. The chat runs in (or under) a scheme library that a workspace names.
    if (-not (Test-Path -LiteralPath $root)) { return $null }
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
            $isParent = ($parent -and $c -eq $parent -and $c -ne (Get-NormalPath $env:USERPROFILE))
            if ($c -eq $lib -or $c.StartsWith($lib + '\') -or $isParent) {
                return [pscustomobject]@{ Path = $d.FullName; Config = $j; InWorkspace = $false }
            }
        } catch { continue }
    }
    return $null
}
