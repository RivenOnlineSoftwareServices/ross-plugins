# stop-check.ps1 - HandsUp Stop hook.
# Replaces the person having to type "end". When Claude is about to finish a
# reply in a HandsUp Project, this looks at THIS chat's own transcript: if
# Claude did work after its last edit of log.md (changed a file in the
# workspace or the scheme library, ran a shell command that writes there, or
# sent a ROSS Bridge message), it sends Claude back once to log the work,
# update tasks.md and the private wiki. It never blocks twice in a row
# (stop_hook_active), and it is silent outside HandsUp work.
# Reads the transcript only for Claude's own tool calls (names, file paths,
# shell commands).

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'handsup-find.ps1')

$inp = $null
try { $inp = (New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))).ReadToEnd() | ConvertFrom-Json } catch { exit 0 }
if (-not $inp) { exit 0 }
# Never block while stop_hook_active is true: that is the reply to an earlier
# block, and blocking again would loop. Anything that could not be logged then is
# remembered in a "log owed" marker (see below) and asked for on a later stop.
if ($inp.stop_hook_active) { exit 0 }

$cwd = if ($inp.cwd) { [string]$inp.cwd } else { (Get-Location).Path }
$found = @(Find-HandsUpMatches $cwd)
if ($found.Count -eq 0) { exit 0 }
# More than one scheme matches (several workspaces name this library): which one
# the work belongs to is unknown, so any work gets one nudge to move the chat.
$ambiguous = ($found.Count -gt 1)
$ws = if ($ambiguous) { $null } else { $found[0] }
# Setting autoLog (handsup.json "settings", changed with /handsup:settings): false = no check.
$logOn = $false
foreach ($f in $found) { if ((Get-HandsUpSetting $f.Config 'autoLog' $true) -ne $false) { $logOn = $true } }
if (-not $logOn) { exit 0 }

# A missing or unreadable transcript is unknown work, not proof of none: it is
# handled like a read failure further down (one nudge).
$tp = [string]$inp.transcript_path
$unreadable = (-not $tp -or -not (Test-Path -LiteralPath $tp))

$sid = [string]$inp.session_id
if (-not $sid) { $sid = 'nosession' }

$wsKey = if ($ws) { Get-NormalPath $ws.Path } else { '' }
$libKey = if ($ws) { Get-NormalPath ([string]$ws.Config.library) } else { '' }
$logKey = if ($ws) { Get-NormalPath (Join-Path $ws.Path 'log.md') } else { '' }
# Only the workspace's own tasks.md is exempt (a nested tasks.md is a real file).
$tasksKey = if ($ws) { Get-NormalPath (Join-Path $ws.Path 'tasks.md') } else { '' }
# The private wiki: only the bookkeeping files the logging step itself writes
# (log.md, state.md, index.md, tasks.md directly in it, and anything under its
# memory folder) are exempt from counting as work. Any other edit there (a real
# page such as projects\plan.md) is work. If the wiki path equals, contains or
# sits inside the library path, nothing is exempt: every edit counts.
$wikiKey = if ($ws) { Get-NormalPath $(if ($ws.Config.privateWiki) { [string]$ws.Config.privateWiki } else { Join-Path $ws.Path 'Wiki' }) } else { '' }
$wikiExempt = [bool]$wikiKey
if ($wikiKey -and $libKey -and ($wikiKey -eq $libKey -or $wikiKey.StartsWith($libKey + '\') -or $libKey.StartsWith($wikiKey + '\'))) { $wikiExempt = $false }
$wikiBook = @('log.md', 'state.md', 'index.md', 'tasks.md')
function Test-WikiBookkeeping([string]$p) {
    # True for a bookkeeping file of the private wiki (see above); false for everything else.
    if (-not $wikiExempt -or -not $p.StartsWith($wikiKey + '\')) { return $false }
    $rel = $p.Substring($wikiKey.Length + 1)
    return ($wikiBook -contains $rel) -or $rel.StartsWith('memory\')
}
$editTools = @('Write', 'Edit', 'MultiEdit', 'NotebookEdit')
$shellTools = @('Bash', 'PowerShell')
# What a shell command does cannot be read reliably from its text, so the rule
# is conservative: a shell command is work UNLESS every part of it is a known
# read-only command and nothing is redirected to a file. Guessing wrong only
# costs one extra nudge. Logging itself counts only through the Edit or Write
# tools on log.md (what the CLAUDE.md block tells Claude to use); a shell
# write to log.md is treated as work, so Claude is nudged once to log properly.
$readOnly = @('get-content', 'gc', 'cat', 'type', 'get-childitem', 'gci', 'ls', 'dir', 'test-path', 'get-item', 'gi',
    'select-string', 'sls', 'grep', 'findstr', 'head', 'tail', 'where-object', 'where', '?', 'select-object', 'select',
    'sort-object', 'measure-object', 'measure', 'format-table', 'ft', 'format-list', 'fl', 'out-string',
    'write-output', 'echo', 'write-host', 'get-date', 'get-location', 'pwd', 'resolve-path', 'split-path', 'join-path',
    'convertfrom-json', 'convertto-json', 'wc', 'cd', 'set-location', 'get-process')
function Test-ReadOnly([string]$cmd) {
    # True only when every segment starts with a read-only command and no output
    # goes to a file. Subexpressions and script blocks hide what runs: not read-only.
    # Any parenthesis (a PowerShell sub-command such as Write-Output (Set-Content ...)
    # or Bash process substitution <( )), any redirection (even 2>$null: telling a
    # harmless one from a real file target by text is what kept failing), script
    # block or backtick can run or write something else: not read-only.
    $c = $cmd.ToLowerInvariant()
    if ($c -match '[<>(){}`]') { return $false }
    # A single & also separates commands in Bash (ls & rm x), so it splits too.
    foreach ($seg in ($c -split '&&|\|\||[;|&\r\n]')) {
        $s = $seg.Trim() -replace '^\$[a-z_][a-z0-9_]*\s*=\s*', ''
        if (-not $s) { continue }
        $word = ($s -split '\s+')[0]
        if ($readOnly -notcontains $word) { return $false }
    }
    return $true
}

# Walk the transcript in order, numbering every tool call (several can sit in
# one transcript line, so the count is per call, not per line). Remember the
# last log.md edit and the last piece of work. Work is: an edit of a file in
# the workspace or the scheme library; any shell command that is not plainly
# read-only; or a ROSS Bridge or mail send. A chat that only answered
# questions is not logged (there is nothing to log). A log.md edit counts only
# once its tool result arrives without an error (a failed Edit logged nothing).
# Only lines holding a tool call or a tool result are parsed, to keep this fast
# on long chats.
$k = 0; $lastLog = -1; $lastWork = -1
$pendingLog = @{}
# The /handsup:end flow writes log.md first and then files wiki pages (private
# wiki, shared wiki). Those wiki edits are the end flow's own filing, not new
# work, when the flow started in the SAME chat turn (a user prompt starts a new
# turn) and a log entry was written after it started. Anything else after it
# (a letter, a shell command, an edit outside a wiki) still counts.
$turn = 0; $endTurn = -1; $endAt = -1
function Test-EndFiling([string]$p) {
    if ($ws.Misconfigured -or $endAt -lt 0 -or $endTurn -ne $turn -or $lastLog -le $endAt) { return $false }
    if ($wikiExempt -and $p.StartsWith($wikiKey + '\')) { return $true }
    if ($libKey -and $p.StartsWith($libKey + '\')) {
        $rest = $p.Substring($libKey.Length + 1)
        $first = $rest.Split('\')[0]
        return ($rest.Contains('\') -and $first.EndsWith(' wiki'))
    }
    return $false
}
# Opening or reading the transcript can fail even after Test-Path succeeded (a
# lock, an access change, the file removed). That is not proof that no work
# happened, so it is treated as work (one nudge) and never as an error exit.
try {
if (-not $unreadable) {
foreach ($line in [IO.File]::ReadLines($tp)) {
    if ($line.IndexOf('"type":"user"') -ge 0 -and $line.IndexOf('"tool_result"') -lt 0 -and $line.IndexOf('"tool_use"') -lt 0) {
        # A user prompt starts a new turn; the /handsup:end command is recognised here.
        $u = $null; try { $u = $line | ConvertFrom-Json } catch { }
        if ($u) {
            $turn++
            $ct = $u.message.content
            $ut = if ($ct -is [string]) { $ct } else { (@($ct) | ForEach-Object { [string]$_.text }) -join ' ' }
            if ($ut -match '<command-name>/?handsup:end</command-name>') { $endAt = $k; $endTurn = $turn }
        }
        continue
    }
    if ($line.IndexOf('"tool_use"') -lt 0) {
        # A line with only tool results is parsed only when it may answer a
        # pending log.md edit: results can be megabytes (file reads), and
        # parsing every one could run past the hook's time limit.
        if ($line.IndexOf('"tool_result"') -lt 0 -or $pendingLog.Count -eq 0) { continue }
        $hit = $false
        foreach ($id in $pendingLog.Keys) { if ($line.IndexOf($id) -ge 0) { $hit = $true; break } }
        if (-not $hit) { continue }
    }
    $o = $null; try { $o = $line | ConvertFrom-Json } catch { continue }
    foreach ($c in @($o.message.content)) {
        if ($c.type -eq 'tool_result') {
            $id = [string]$c.tool_use_id
            if ($id -and $pendingLog.ContainsKey($id)) {
                if ($c.is_error -ne $true -and $pendingLog[$id] -gt $lastLog) { $lastLog = $pendingLog[$id] }
                $pendingLog.Remove($id)
            }
            continue
        }
        if ($c.type -ne 'tool_use') { continue }
        $k++
        $tool = [string]$c.name
        if ($tool -eq 'Skill' -and [string]$c.input.skill -eq 'handsup:end') { $endAt = $k; $endTurn = $turn }
        if ($ambiguous) {
            # No workspace to compare paths with: any edit, any shell command that
            # is not read-only, or any send is work.
            if ($editTools -contains $tool -or ($tool -like 'mcp__*' -and $tool -like '*__send') -or ($shellTools -contains $tool -and -not (Test-ReadOnly ([string]$c.input.command)))) { $lastWork = $k }
        } elseif ($editTools -contains $tool) {
            # NotebookEdit names its file in notebook_path, the others in file_path.
            $p = Get-NormalPath $(if ($c.input.file_path) { [string]$c.input.file_path } else { [string]$c.input.notebook_path })
            if (-not $p) { continue }
            if (Test-EndFiling $p) { continue }
            # Inside the library is decided FIRST: any edit there is work, even the
            # workspace log.md when the library is (or contains) the workspace.
            # Only then do the log and bookkeeping exemptions apply.
            if ($libKey -and ($p -eq $libKey -or $p.StartsWith($libKey + '\'))) { $lastWork = $k }
            elseif ($p -eq $logKey) { if ($c.id) { $pendingLog[[string]$c.id] = $k } }
            elseif (Test-WikiBookkeeping $p) { continue }
            elseif (($p.StartsWith($wsKey + '\') -and $p -ne $tasksKey) -or ($libKey -and $p.StartsWith($libKey + '\')) -or ($wikiKey -and $p.StartsWith($wikiKey + '\'))) { $lastWork = $k }
        } elseif ($shellTools -contains $tool) {
            # This is a HandsUp chat: any shell command that is not plainly
            # read-only counts as work (see Test-ReadOnly).
            if (-not (Test-ReadOnly ([string]$c.input.command))) { $lastWork = $k }
        } elseif ($tool -like 'mcp__*' -and $tool -like '*__send') {
            $lastWork = $k
        }
    }
}
}
} catch { $unreadable = $true }
if ($unreadable) { $k++; $lastWork = $k }

# "Log owed" marker: when work cannot be logged right now (the library overlaps
# the workspace, or the transcript is unknown) the hook remembers that, per
# workspace and chat, in the user's local app data (never in the library, never
# synced). On a later stop it is asked for again, once per turn, as soon as the
# config is fine, until a log entry has been written after the marker was made.
function Get-MarkerFile {
    if (-not $ws) { return $null }
    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { $env:TEMP }
    if (-not $base) { return $null }
    $dir = Join-Path $base 'HandsUp\state'
    $dk = Get-NormalPath $dir
    if ($libKey -and ($dk -eq $libKey -or $dk.StartsWith($libKey + '\'))) { return $null }
    $sha = [Security.Cryptography.SHA256]::Create()
    $h = ($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($wsKey + '|' + $sid)) | ForEach-Object { $_.ToString('x2') }) -join ''
    return Join-Path $dir ('log-owed-' + $h.Substring(0, 24) + '.json')
}
function Read-Marker {
    try { $f = Get-MarkerFile; if ($f -and (Test-Path -LiteralPath $f)) { return (Get-Content -LiteralPath $f -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json) } } catch { }
    return $null
}
function Set-Marker([int]$k0, [int]$told) {
    # k0 = tool calls seen when the marker was first made (-1 unknown); told = tool
    # calls seen when the overlap message was last sent. The first k0 and time are kept.
    try {
        $f = Get-MarkerFile; if (-not $f) { return }
        $m = Read-Marker
        $time = [DateTime]::UtcNow.Ticks
        if ($m) { $k0 = [int]$m.k0; $time = [int64]$m.time }
        New-Item -ItemType Directory -Force (Split-Path -Parent $f) | Out-Null
        @{ time = $time; k0 = $k0; told = $told } | ConvertTo-Json -Compress | Set-Content -LiteralPath $f -Encoding UTF8
    } catch { }
}
function Test-MarkerOwed {
    # True while a marker exists and no log entry has been written since it was made.
    try {
        $f = Get-MarkerFile; if (-not $f -or -not (Test-Path -LiteralPath $f)) { return $false }
        $m = Get-Content -LiteralPath $f -Raw -Encoding UTF8 -ErrorAction Stop | ConvertFrom-Json
        # k0 = tool calls seen when the marker was made (-1: transcript unknown, then a
        # log entry later than any work in the now readable transcript is the best evidence).
        $logged = (($m.k0 -ge 0 -and $lastLog -gt $m.k0) -or ($m.k0 -lt 0 -and $lastLog -ge 0 -and $lastLog -gt $lastWork))
        $lf = Join-Path $ws.Path 'log.md'
        if (-not $logged -and (Test-Path -LiteralPath $lf)) { $logged = ((Get-Item -LiteralPath $lf -ErrorAction Stop).LastWriteTimeUtc.Ticks -gt [int64]$m.time) }
        if ($logged) { Remove-Item -LiteralPath $f -Force; return $false }
        return $true
    } catch { return $false }
}
function Send-Block([string]$reason) { @{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress | Write-Output }
# Block reasons are fixed text only: nothing from handsup.json, a path or a file
# name is ever put into one.
$logReason = "HandsUp: you changed files in the person's workspace after the last log.md entry. Before finishing: add one line per thing done to log.md (- <date>: <what>), update tasks.md, and file anything worth keeping in the private wiki (its log.md and state.md), as your working rules say. Do it quietly, then finish your reply with one short line saying it is logged."

if ($ambiguous) {
    if ($lastWork -ge 0) {
        Send-Block "HandsUp: more than one scheme matches this folder (the briefing lists them), so your work cannot be logged to the right workspace. Tell the person in one plain line to move this chat to the chosen scheme's own workspace folder (under HandsUp in their user folder) before doing more work, then finish your reply."
    }
    exit 0
}

if ($ws.Misconfigured) {
    # The library equals or contains the workspace, so the workspace log.md is
    # library work and can never count as logging. Say what is wrong instead of
    # asking for a log entry, and remember that the work is owed a log entry.
    # Only when there is unlogged work the person has not been told about yet.
    $mk = Read-Marker
    $told = if ($mk -and $null -ne $mk.told) { [int]$mk.told } else { -1 }
    if ($lastWork -gt $lastLog -and $lastWork -gt $told) {
        Set-Marker $(if ($unreadable) { -1 } else { $k }) $lastWork
        Send-Block "HandsUp: this workspace's handsup.json has a library folder that equals or contains the workspace folder, so your work cannot be logged automatically. Do not edit log.md for this. Tell the person in one plain line to fix library in handsup.json (it must be the shared SharePoint folder, separate from the workspace; /handsup:setup fixes it), then finish your reply."
    }
    exit 0
}

if ($lastWork -gt $lastLog) {
    if ($unreadable) { Set-Marker -1 -1 }
    Send-Block $logReason
} elseif (Test-MarkerOwed) {
    # Work from before a repair (or from a transcript that could not be read) is
    # still unlogged: ask for the entry.
    Send-Block $logReason
}
exit 0
