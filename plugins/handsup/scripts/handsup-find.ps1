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
    if ($cfg -and $cfg.settings -and ($cfg.settings.PSObject.Properties.Name -contains $name)) {
        $v = $cfg.settings.$name
        if ($null -ne $v) { return $v }
    }
    return $default
}

function Find-HandsUpWorkspace([string]$cwd) {
    $c = Get-NormalPath $cwd
    if (-not $c) { return $null }

    # 1. The chat runs in the workspace itself.
    $own = Join-Path $cwd 'handsup.json'
    if (Test-Path -LiteralPath $own) {
        $j = Read-HandsUpJson $own
        if ($j) { return [pscustomobject]@{ Path = $cwd.TrimEnd('\'); Config = $j; InWorkspace = $true } }
    }

    # 2. The chat runs in (or under) a scheme library that a workspace names.
    $root = Join-Path $env:USERPROFILE 'HandsUp'
    if (-not (Test-Path -LiteralPath $root)) { return $null }
    foreach ($d in Get-ChildItem -LiteralPath $root -Directory -ErrorAction SilentlyContinue) {
        $f = Join-Path $d.FullName 'handsup.json'
        if (-not (Test-Path -LiteralPath $f)) { continue }
        $j = Read-HandsUpJson $f
        if (-not $j -or -not $j.library) { continue }
        $lib = Get-NormalPath ([string]$j.library)
        # Also the folder directly above the library (the synced organisation
        # folder, which can hold several of the scheme's libraries), but never
        # the user's home folder itself, which sits above everything.
        $parent = Get-NormalPath (Split-Path -Parent ([string]$j.library))
        $isParent = ($c -eq $parent -and $c -ne (Get-NormalPath $env:USERPROFILE))
        if ($c -eq $lib -or $c.StartsWith($lib + '\') -or $isParent) {
            return [pscustomobject]@{ Path = $d.FullName; Config = $j; InWorkspace = $false }
        }
    }
    return $null
}
