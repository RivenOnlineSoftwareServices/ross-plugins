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
if (-not $inp -or $inp.stop_hook_active) { exit 0 }

$cwd = if ($inp.cwd) { [string]$inp.cwd } else { (Get-Location).Path }
$ws = Find-HandsUpWorkspace $cwd
if (-not $ws) { exit 0 }
# Setting autoLog (handsup.json "settings", changed with /handsup:settings): false = no check.
if ((Get-HandsUpSetting $ws.Config 'autoLog' $true) -eq $false) { exit 0 }

$tp = [string]$inp.transcript_path
if (-not $tp -or -not (Test-Path -LiteralPath $tp)) { exit 0 }

$wsKey = Get-NormalPath $ws.Path
$libKey = Get-NormalPath ([string]$ws.Config.library)
$logKey = Get-NormalPath (Join-Path $ws.Path 'log.md')
# Only the workspace's own tasks.md is exempt (a nested tasks.md is a real file).
$tasksKey = Get-NormalPath (Join-Path $ws.Path 'tasks.md')
# The private wiki: only the bookkeeping files the logging step itself writes
# (log.md, state.md, index.md, tasks.md directly in it, and anything under its
# memory folder) are exempt from counting as work. Any other edit there (a real
# page such as projects\plan.md) is work. If the wiki path equals, contains or
# sits inside the library path, nothing is exempt: every edit counts.
$wikiKey = Get-NormalPath $(if ($ws.Config.privateWiki) { [string]$ws.Config.privateWiki } else { Join-Path $ws.Path 'Wiki' })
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
$unreadable = $false
# Opening or reading the transcript can fail even after Test-Path succeeded (a
# lock, an access change, the file removed). That is not proof that no work
# happened, so it is treated as work (one nudge) and never as an error exit.
try {
foreach ($line in [IO.File]::ReadLines($tp)) {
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
        if ($editTools -contains $tool) {
            # NotebookEdit names its file in notebook_path, the others in file_path.
            $p = Get-NormalPath $(if ($c.input.file_path) { [string]$c.input.file_path } else { [string]$c.input.notebook_path })
            if (-not $p) { continue }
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
} catch { $unreadable = $true; $k++; $lastWork = $k }

if ($ws.Misconfigured) {
    # The library equals or contains the workspace, so the workspace log.md is
    # library work and can never count as logging: asking for a log entry would
    # loop. Say what is wrong instead (once: stop_hook_active ends it).
    if ($lastWork -ge 0) {
        $reason = "HandsUp: this workspace's handsup.json has a library folder that equals or contains the workspace folder, so your work cannot be logged automatically. Do not edit log.md for this. Tell the person in one plain line to fix library in handsup.json (it must be the shared SharePoint folder, separate from the workspace; /handsup:setup fixes it), then finish your reply."
        @{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress | Write-Output
    }
    exit 0
}

if ($lastWork -gt $lastLog) {
    $name = (([string]$ws.Config.person) -replace '[\r\n]+', ' ').Trim()
    $reason = "HandsUp: you changed files in $name's workspace after the last log.md entry. Before finishing: add one line per thing done to log.md (- <date>: <what>), update tasks.md, and file anything worth keeping in the private wiki (its log.md and state.md), as the CLAUDE.md block says. Do it quietly, then finish your reply with one short line saying it is logged."
    @{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress | Write-Output
}
exit 0
