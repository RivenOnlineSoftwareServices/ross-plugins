# handsup-find.ps1 - shared by the HandsUp hooks.
# Finds the HandsUp workspace for the folder a chat runs in, or returns $null.
# A chat belongs to HandsUp when its folder is the workspace itself
# (%USERPROFILE%\HandsUp\<short name>\, which holds handsup.json) or is the
# scheme's synced SharePoint library (a folder inside it, or the folder directly
# above it) that a workspace's handsup.json names as "library". Anything else returns $null, so the hooks
# stay silent in chats that are not HandsUp work.

function Get-NormalPath([string]$p, [string]$base = $script:HandsUpBase) {
    # A stable key for comparing paths on Windows: canonical, lower-case, no trailing backslash.
    # One canonicaliser for every path the hooks compare (Codex PR #7 rounds 3-4 and the Gemini
    # class sweep): any form it cannot key safely without the disk gets a fail-closed key, "?"
    # followed by the text, which never equals or sits under a folder key. The Stop hook counts
    # such an edit as work, and a "?" library or wiki setting as a broken setting.
    #   - "/" is turned to "\". Any extended or device path ("\\?\C:\x", "\\.\C:\x") fails closed.
    #   - A relative path is anchored on $base (the Stop hook passes the chat's folder for tool
    #     paths and the workspace for a private wiki setting; '' means "must already be full").
    #     "\x" takes the base's drive. "C:x" (a drive's own current folder), "~" and anything
    #     that cannot be anchored fail closed.
    #   - The default stream ("::$DATA") is dropped; any other ":stream" (also "x:$DATA", a named
    #     stream called $DATA) fails closed. Three or more leading slashes fail closed.
    #   - An 8.3 short name (SCHEME~1) cannot be matched to its long name without the disk: fails closed.
    #   - "." and ".." are resolved, and the trailing dots and spaces Windows drops from every
    #     name when it opens a file are dropped. Any error (a path too long) fails closed.
    if (-not $p) { return '' }
    $q = $p.Replace('/', '\')
    $fail = '?' + $q.ToLowerInvariant()
    # Extended and device paths keep their own rules (no trailing-dot trimming, no ".."), so
    # they cannot be reduced to ordinary paths safely (Codex PR #7 round 5): fail closed.
    if ($q -match '^\\\\[?.]' -or $q -match '^\\\\\\') { return $fail }
    if ($q.StartsWith('~') -or $q -match '^[A-Za-z]:(?!\\)') { return $fail }
    $b = ([string]$base).Replace('/', '\')
    if ($q -match '^\\(?!\\)') {
        if ($b -match '^[A-Za-z]:\\') { $q = $b.Substring(0, 2) + $q } else { return $fail }
    } elseif ($q -notmatch '^([A-Za-z]:\\|\\\\[^\\])') {
        if ($b -match '^([A-Za-z]:\\|\\\\[^\\])') { $q = $b.TrimEnd('\') + '\' + $q } else { return $fail }
    }
    $q = $q -replace '(?i)::\$DATA$', ''
    if ($q.IndexOf(':', 2) -ge 0) { return $fail }
    if ($q -match '~\d+(\.[^\\.]{1,3})?(\\|$)') { return $fail }
    try { $q = [IO.Path]::GetFullPath($q) } catch { return $fail }
    $segs = $q.Split('\')
    for ($i = 0; $i -lt $segs.Count; $i++) {
        if (-not $segs[$i]) { continue }
        $t = $segs[$i].TrimEnd('.', ' ')
        if (-not $t) { return $fail }
        $segs[$i] = $t
    }
    return ($segs -join '\').TrimEnd('\').ToLowerInvariant()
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
    #   bridgeSend "auto" | "ask"              (default "auto"; 0.3.8)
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
            if ($v -is [string] -and $name -eq 'bridgeSend' -and @('auto', 'ask') -notcontains $v.ToLowerInvariant()) { return $default }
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
    # Both must be full paths ('' base): the answer never depends on which folder a hook runs in.
    # A library that is not a full path is a broken setting the Stop hook reports on its own.
    $wk = Get-NormalPath $wsPath ''; $lk = Get-NormalPath $library ''
    if (-not $wk -or -not $lk -or $wk.StartsWith('?') -or $lk.StartsWith('?')) { return $false }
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
        # Lines inside a fenced code block (``` or ~~~) are never headings. A fence
        # closes only on a run of the same character, at least as long as the
        # opening run, followed by nothing but whitespace (CommonMark).
        $fm = [regex]::Match($l, '^ {0,3}(`{3,}|~{3,})(.*)$')
        $isFenceLine = $false
        if ($fm.Success) {
            $mark = $fm.Groups[1].Value
            if (-not $fence) { $fence = $mark; $isFenceLine = $true }
            elseif ($mark[0] -eq $fence[0] -and $mark.Length -ge $fence.Length -and -not $fm.Groups[2].Value.Trim()) { $fence = ''; $isFenceLine = $true }
        }
        $isHeading = (-not $fence) -and (-not $isFenceLine)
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

function Read-HandsUpRequest([string]$script) {
    # The scripts that take inputs (paths, names, search terms) never read them from
    # the command line: text typed into a command can break out of its quotes (and
    # Windows PowerShell 5.1 treats the curly quotes U+2018 to U+201B as quote marks).
    # Claude writes %USERPROFILE%\HandsUp\request.json with the Write tool; the script
    # reads it here. The file must name this script ("script"), be recent (15
    # minutes), parse as a JSON object, and is deleted once read. Returns @{ Ok; Error; Data }.
    $r = @{ Ok = $false; Error = ''; Data = $null }
    $f = Join-Path (Join-Path $env:USERPROFILE 'HandsUp') 'request.json'
    if (-not (Test-Path -LiteralPath $f)) { $r.Error = 'no request file (HandsUp\request.json) was written for this run'; return $r }
    try {
        $it = Get-Item -LiteralPath $f -ErrorAction Stop
        $age = ((Get-Date) - $it.LastWriteTime).TotalMinutes
        if ($age -gt 15) { $r.Error = 'the request file is older than 15 minutes: write it again'; return $r }
        if ($age -lt -2) { $r.Error = 'the request file is dated in the future: write it again'; return $r }
        $d = Get-Content -LiteralPath $f -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
    } catch { $r.Error = 'the request file could not be read'; return $r }
    if (-not $d -or $d -is [array] -or $d -is [string] -or $d.PSObject.TypeNames[0] -ne 'System.Management.Automation.PSCustomObject') { $r.Error = 'the request file is not a JSON object'; return $r }
    if ([string]$d.script -ne $script) { $r.Error = "the request file is for a different script (it must say ""script"": ""$script"")"; return $r }
    # The request is used once: removed now, so a later run can never act on an old
    # request (a request that cannot be removed is refused, not reused).
    try { Remove-Item -LiteralPath $f -Force -ErrorAction Stop } catch { $r.Error = 'the request file could not be removed after reading, so it was not used'; return $r }
    $r.Ok = $true; $r.Data = $d
    return $r
}

function Test-RequestPath([string]$p) {
    # A usable full path from a request file: non-empty, no control characters, rooted.
    if (-not $p -or $p -match '[\x00-\x1F]') { return $false }
    # Only a full path: a drive letter (C:\..) or a network share (\\server\share), with either
    # slash. A device or long-path prefix (\\?\, \\.\) is refused (Gemini PR #7 class sweep B10).
    $q = $p.Replace('/', '\')
    if ($q -match '^\\\\[?.](\\|$)') { return $false }
    return ($q -match '^[A-Za-z]:\\' -or $q -match '^\\\\[^\\]+\\[^\\]+')
}

function Find-HandsUpMatches([string]$cwd) {
    # Every workspace this folder belongs to (an array, possibly empty). A chat in
    # a workspace itself is always exactly that workspace. A chat in a library (or
    # the folder above libraries) can match several workspaces: the caller must
    # not pick one silently.
    # The hook's folder is always a full path ('' base); one that cannot be keyed is no HandsUp chat.
    $c = Get-NormalPath $cwd ''
    if (-not $c -or $c.StartsWith('?')) { return @() }

    # 1. The chat runs in the workspace itself. Only a folder directly inside
    # %USERPROFILE%\HandsUp counts: a handsup.json anywhere else (a shared
    # library folder others can write to) is never trusted.
    $root = Join-Path $env:USERPROFILE 'HandsUp'
    $own = Join-Path $cwd 'handsup.json'
    if ((Get-NormalPath (Split-Path -Parent $c) '') -eq (Get-NormalPath $root '') -and (Test-Path -LiteralPath $own)) {
        $j = Read-HandsUpJson $own
        if ($j) {
            # The workspace path in canonical form (a hook cwd of "C:/x/ws/" or "...\ws\." is the same
            # folder), keeping its spelling for messages (Gemini PR #7 class sweep B9).
            $wp = $cwd.Replace('/', '\')
            try { $wp = [IO.Path]::GetFullPath($wp) } catch { }
            $wp = $wp.TrimEnd('\')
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
            # Only a library that is a full path (no base: "C:lib", "\lib" or "lib" are broken settings).
            if (-not $j -or -not ($j.library -is [string])) { continue }
            $lib = Get-NormalPath $j.library ''
            if (-not $lib -or $lib.StartsWith('?')) { continue }
            # Also the folder directly above the library (the synced organisation
            # folder, which can hold several of the scheme's libraries), but never
            # the user's home folder itself, which sits above everything.
            # Taken from the canonical library key, so "...\Scheme\." or "...\sub\.." give the real
            # folder above it (Gemini PR #7 class sweep B9).
            $parent = ''
            try { $parent = ([string][IO.Path]::GetDirectoryName($lib)).TrimEnd('\') } catch { }
            # A drive root (D:) or a UNC server or share root is never "the folder above
            # the library": that would claim every chat opened there.
            $rootLike = ($c -match '^[a-z]:$' -or $c -match '^\\\\[^\\]+(\\[^\\]+)?$')
            $isParent = ($parent -and $c -eq $parent -and $c -ne (Get-NormalPath $env:USERPROFILE '') -and -not $rootLike)
            if ($c -eq $lib -or $c.StartsWith($lib + '\') -or $isParent) {
                $found += [pscustomobject]@{ Path = $d.FullName; Config = $j; InWorkspace = $false; Misconfigured = (Test-LibraryOverlap $d.FullName $j.library) }
            }
        } catch { continue }
    }
    return $found
}

function Get-SubstMap {
    # The drives made with subst in this logon session, as a map: drive letter -> the canonical key of
    # the folder it stands for (a subst target such as "UNC\server\share" becomes "\\server\share").
    # Read once per run from subst.exe. $null when it cannot be read: callers then fail closed.
    if ($script:HandsUpSubst -is [hashtable]) { return $script:HandsUpSubst }
    if ($script:HandsUpSubst -eq 'unknown') { return $null }
    $map = @{}
    try {
        $exe = Join-Path $env:SystemRoot 'System32\subst.exe'
        if (-not (Test-Path -LiteralPath $exe)) { throw 'no subst.exe' }
        $out = @(& $exe 2>$null)
        if ($LASTEXITCODE -ne 0) { throw 'subst failed' }
        foreach ($l in $out) {
            if ([string]$l -match '^([A-Za-z]):\\: => (.+)$') {
                $t = $Matches[2].Trim()
                if ($t.StartsWith('UNC\')) { $t = '\' + $t.Substring(3) }
                $map[$Matches[1].ToLowerInvariant()] = Get-NormalPath $t ''
            }
        }
    } catch { $script:HandsUpSubst = 'unknown'; return $null }
    $script:HandsUpSubst = $map
    return $map
}

function Test-PlainPath([string]$file) {
    # True only when a canonical key names a file that is provably reached WITHOUT an alias: it sits on a
    # local fixed drive (not a network, mapped or removable drive, not a UNC path), that drive is not a
    # subst drive, and neither the file nor ANY folder above it, up to the drive root, is a link (a
    # junction, symbolic link or mount point: a reparse point). A bookkeeping exemption is given only to
    # such a file, so no alias can make library work look like bookkeeping (Codex PR #8 rounds 1 and 2).
    # An existing file must also have exactly ONE name: a hard link would let an edit through this path
    # change another file too (Codex PR #9 round 1). fsutil lists every name of the file (no admin needed).
    # A path that does not exist yet has no link. Anything that cannot be checked is not plain.
    # The answer is kept for the run (log.md can be edited many times in one chat).
    if (-not ($script:HandsUpPlain -is [hashtable])) { $script:HandsUpPlain = @{} }
    if ($script:HandsUpPlain.ContainsKey($file)) { return $script:HandsUpPlain[$file] }
    $plain = Test-PlainPathOnce $file
    $script:HandsUpPlain[$file] = $plain
    return $plain
}

function Test-PlainPathOnce([string]$file) {
    # The check itself, for Test-PlainPath (above), which keeps its answer per run.
    if ($file -notmatch '^([a-z]):\\') { return $false }
    $letter = $Matches[1]
    try { if ((New-Object IO.DriveInfo ($letter + ':')).DriveType -ne [IO.DriveType]::Fixed) { return $false } } catch { return $false }
    $map = Get-SubstMap
    if ($null -eq $map -or $map.ContainsKey($letter)) { return $false }
    # The link walk runs first: it costs under a millisecond, and a file that is itself a link is refused
    # before fsutil could follow it somewhere slow (Gemini PR #9 second pass).
    $d = $file.TrimEnd('\')
    while ($d.Length -gt 2) {
        # GetAttributes is asked directly: File.Exists and Directory.Exists swallow every error (access
        # denied, a path too long) and answer "no", which would skip the check (Gemini PR #9 finder P3-1).
        # Only "not there (yet)" is let through; any other error means not plain.
        try {
            if (([IO.File]::GetAttributes($d) -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
        } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
        } catch { return $false }
        $up = [IO.Path]::GetDirectoryName($d)
        if (-not $up) { break }
        $d = $up.TrimEnd('\')
    }
    if ([IO.File]::Exists($file)) {
        # fsutil runs with a bounded wait (Codex PR #9 round 2, P2): if it has not answered in 2 seconds it is
        # stopped and the path is not plain, so a stalled check costs at most 2 s of Claude Code's 15. Its
        # output is read with a bounded wait too (Codex PR #9 round 3 note), and the process is always released.
        # Test seam: HANDSUP_TEST_LINK_STALL runs the fixed system ping (about 9 s) in its place.
        $proc = $null
        try {
            $psi = New-Object Diagnostics.ProcessStartInfo
            if ($env:HANDSUP_TEST_LINK_STALL) {
                $psi.FileName = Join-Path $env:SystemRoot 'System32\PING.EXE'; $psi.Arguments = '-n 10 127.0.0.1'
            } else {
                $psi.FileName = Join-Path $env:SystemRoot 'System32\fsutil.exe'; $psi.Arguments = 'hardlink list "' + $file + '"'
            }
            $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
            $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
            $proc = [Diagnostics.Process]::Start($psi)
            $proc.StandardInput.Close()   # nothing to answer a prompt with
            $outTask = $proc.StandardOutput.ReadToEndAsync(); $null = $proc.StandardError.ReadToEndAsync()
            if (-not $proc.WaitForExit(2000)) { try { $proc.Kill() } catch { }; return $false }
            if (-not $outTask.Wait(1000)) { return $false }
            $names = @($outTask.Result -split "`r?`n" | Where-Object { $_.Trim() })
            if ($proc.ExitCode -ne 0 -or $names.Count -ne 1) { return $false }
        } catch { return $false } finally { if ($proc) { $proc.Dispose() } }
    }
    return $true
}

function Find-HandsUpWorkspace([string]$cwd) {
    # The one workspace for this folder, or $null when there is none OR when more
    # than one matches (never silently choose: use Find-HandsUpMatches to tell).
    $m = @(Find-HandsUpMatches $cwd)
    if ($m.Count -eq 1) { return $m[0] }
    return $null
}
