# stop-check.ps1 - HandsUp Stop hook.
# Replaces the person having to type "end". When Claude is about to finish a
# reply in a HandsUp Project, this looks at THIS chat's own transcript: if
# Claude did work after its last successful edit of log.md (changed any other file,
# the private wiki and tasks.md included, ran a shell command that writes, or
# sent a ROSS Bridge message), it sends Claude back to log the work, update
# tasks.md and the private wiki. /handsup:end writes log.md LAST, so it needs
# no exemption.
#
# 0.3.1 design (Rule #28 "rewrite", after Codex PR #7 and PR #8): the hook is stateless and
# reads nothing but the transcript's records, and its loop guard is Claude Code's own
# stop_hook_active flag ALONE:
#   - stop_hook_active true (Claude is continuing after a Stop hook blocked): pass at once.
#     So the hook can never loop, and it never has to tell its own blocks from another hook's
#     (current Claude Code labels Stop-hook feedback "[command hook <n>]", measured in real
#     transcripts, so no text in the transcript can prove which hook blocked).
#   - otherwise: one nudge when there is unlogged work. That is at most one nudge per stop, and
#     Claude's next stop is a continuation (stop_hook_active true), so at most one per turn.
#   - a transcript that cannot be read whole (missing, locked, over 100 MB, a blank line or a
#     line that is not a JSON object, one line over 12 million characters or too large to parse inside the
#     walk limit, or past the 8-second walk limit): one nudge (not proof that no work happened).
#     Such a line stays in the chat, so every later stop there nudges too; Claude Code keeps tool
#     output far below that size, so this is accepted.
# Named residuals, accepted for a nudge:
#   - if ANOTHER Stop hook blocked first, the continuation passes here, so unlogged work from
#     that stop is not asked for (it is asked for at the next stop that has it);
#   - one read that stalls past Claude Code's 15 seconds ends the hook with no answer: one missed
#     nudge, never a loop and never a broken chat (the walk stops at 8 seconds, a transcript over
#     100 MB is not read, and 100 MB takes about 2 seconds on Windows PowerShell 5.1);
#   - when the Project's setup is wrong or ambiguous the nudge is "fix the setup", asked per turn
#     (work since the person's last prompt): if another Stop hook blocked and the person then
#     typed a new prompt, the earlier turn's work is not asked for again, but the setup nudge
#     itself repeats at the next turn that does any work (Codex PR #9 round 1, P1 #2).
# The two exempt files (below) count only when named by their own paths on a plain local disk
# with no link: a junction, symlink, subst drive or HARD link (more than one name) makes the edit
# count as work (Codex PR #9 round 1, P1 #1). Named residual: the disk is looked at when the hook
# runs, not at each edit, so a link made, used and removed again within one turn is not seen
# (Codex PR #9 round 2, P1, accepted: recording each edit needs state, which this design removed).
# It always exits 0 and is silent outside HandsUp work. Reads the transcript only for Claude's
# own tool calls (names, file paths, shell commands).

$ErrorActionPreference = 'SilentlyContinue'
# The transcript walk gives up at $walkLimit seconds counted from the PROCESS start, so
# PowerShell's own start-up is inside the budget (Gemini PR #8 item 3).
$hookClock = [Diagnostics.Stopwatch]::StartNew()
$startedAgo = 0
try { $startedAgo = [Math]::Max(0, ((Get-Date) - (Get-Process -Id $PID).StartTime).TotalSeconds) } catch { $startedAgo = 0 }
$walkLimit = 8 - $startedAgo
# Tests may only LOWER the budget (to force the fallback); nothing can raise it.
$testBudget = $env:HANDSUP_TEST_BUDGET_MS -as [double]
if ($testBudget -gt 0 -and ($testBudget / 1000) -lt $walkLimit) { $walkLimit = $testBudget / 1000 }
. (Join-Path $PSScriptRoot 'handsup-find.ps1')
. (Join-Path $PSScriptRoot 'launcher.ps1')   # the fixed launcher commands the skills ship (the read-only exception below)
$tok = 'HandsUp stop-check:'
function Send-Block([string]$reason) {
    # Block reasons are fixed text only: nothing from handsup.json, a path or a file name is ever put into one.
    @{ decision = 'block'; reason = "$tok $reason" } | ConvertTo-Json -Compress | Write-Output
    exit 0
}

$inp = $null
try { $inp = (New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))).ReadToEnd() | ConvertFrom-Json } catch { exit 0 }
if (-not $inp) { exit 0 }
# The loop guard: a continuation after a Stop-hook block always passes.
if ([bool]$inp.stop_hook_active) { exit 0 }

$cwd = if ($inp.cwd) { [string]$inp.cwd } else { (Get-Location).Path }
# Relative tool paths are resolved from the chat's own folder (see Get-NormalPath).
$script:HandsUpBase = $cwd
$found = @(Find-HandsUpMatches $cwd)
if ($found.Count -eq 0) { exit 0 }
# More than one scheme matches (several workspaces name this library): which one
# the work belongs to is unknown, so any work in the turn gets a fixed nudge.
$ambiguous = ($found.Count -gt 1)
$ws = if ($ambiguous) { $null } else { $found[0] }
# Setting autoLog (handsup.json "settings", changed with /handsup:settings): false = no check.
$logOn = $false
foreach ($f in $found) { if ((Get-HandsUpSetting $f.Config 'autoLog' $true) -ne $false) { $logOn = $true } }
if (-not $logOn) { exit 0 }

# What the hook says when work is not logged, by kind of workspace.
if ($ambiguous) {
    # Which workspace the work belongs to is unknown.
    $nudge = "more than one scheme matches this folder (the briefing lists them), so your work cannot be logged to the right workspace. Tell the person in one plain line to move this chat to the chosen scheme's own workspace folder (under HandsUp in their user folder) before doing more work, then finish your reply."; $perTurn = $true
} elseif ($ws.Misconfigured) {
    # The library equals or contains the workspace, so the workspace log.md is library work and
    # can never count as logging. Say what is wrong instead of asking for a log entry.
    $nudge = "this workspace's handsup.json has a library folder that equals or contains the workspace folder, so your work cannot be logged automatically. Do not edit log.md for this. Tell the person in one plain line to fix library in handsup.json (it must be the shared SharePoint folder, separate from the workspace; /handsup:setup fixes it), then finish your reply."; $perTurn = $true
} else {
    $nudge = "you changed files in the person's workspace after the last log.md entry. Before finishing, in this order: first do all the filing (the private wiki, as your working rules say) and update tasks.md; then, as the very LAST write, add one line per thing done to the workspace log.md (- <date>: <what>). Write nothing after it. Do it quietly, then finish your reply with one short line saying it is logged."; $perTurn = $false
}
# Tests only: hold the hook here, to reach the time limit without a huge transcript.
$stall = $env:HANDSUP_TEST_STALL_MS -as [int]
if ($stall -gt 0) { Start-Sleep -Milliseconds $stall }

# A missing or unreadable transcript is unknown work, not proof of none: it is
# handled like a read failure further down (one nudge).
$tp = [string]$inp.transcript_path
$unreadable = (-not $tp -or -not (Test-Path -LiteralPath $tp))
# A transcript over 100 MB could not be read inside the budget on a slow laptop (about 20 ms
# per MB measured on Windows PowerShell 5.1): it is not read at all, and counts as unreadable.
if (-not $unreadable) { try { if ((Get-Item -LiteralPath $tp -ErrorAction Stop).Length -gt 100MB) { $unreadable = $true } } catch { $unreadable = $true } }

# Only TWO files are ever exempt, both in the person's own HandsUp folder: the workspace log.md
# (which IS the logging) and the skills' request file (writing it is part of running a read-only
# script). Every other edit is work, the private wiki and tasks.md included: the logging step
# writes those BEFORE log.md, so they never need an exemption, and where a wiki or library path
# really lands (a junction, subst or mapped drive, a share) decides nothing (Codex PR #8 round 3).
# An exempt file must also be reached by a plain path (Test-PlainPath: local fixed drive, not a
# subst drive, no link anywhere above it). A misconfigured workspace (the library equals or
# contains it) has no log exemption: its log.md is library work.
$logKey = if ($ws -and -not $ws.Misconfigured) { Get-NormalPath (Join-Path $ws.Path 'log.md') } else { '' }
$requestKey = Get-NormalPath (Join-Path (Join-Path $env:USERPROFILE 'HandsUp') 'request.json') ''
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
function Test-OwnInstall {
    # The launcher runs the USER-scope install recorded in installed_plugins.json. The exemption is only true when the
    # plugin running THIS hook (CLAUDE_PLUGIN_ROOT, else the folder above this script) is that same install: from any
    # other copy (a project install, an older folder) the launcher would run a script this hook has not vouched for.
    $root = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else { Split-Path -Parent $PSScriptRoot }
    $inst = Get-HandsUpUserInstall
    if (-not $inst) { return $false }
    # Both sides through the one canonicaliser (Gemini PR #7 class sweep B8); a "?" key never matches.
    $a = Get-NormalPath $root ''; $b = Get-NormalPath $inst ''
    return [bool]($a -and -not $a.StartsWith('?') -and $a -eq $b)
}
function Test-ReadOnly([string]$cmd) {
    # True only when every segment starts with a read-only command and no output
    # goes to a file. Subexpressions and script blocks hide what runs: not read-only.
    # Any parenthesis (a PowerShell sub-command such as Write-Output (Set-Content ...)
    # or Bash process substitution <( )), any redirection (even 2>$null: telling a
    # harmless one from a real file target by text is what kept failing), script
    # block or backtick can run or write something else: not read-only.
    $c = $cmd.ToLowerInvariant()
    # The plugin's own read-only scripts (library map, changed files, register lookup),
    # run exactly as the skills say, only read.
    # Only one of three EXACT fixed launcher commands (the skills' text), compared as whole
    # strings, case-sensitively. The launcher is base64 (no quoting to break), reads the active
    # install from installed_plugins.json and runs exactly that install's scripts\<name>.ps1.
    # Anything else (an extra argument, another script name, a chained command) is not
    # an exception and goes through the normal rules below.
    foreach ($n in @('library-map', 'changed-files', 'xlsx-lookup')) {
        if ($cmd.Trim() -ceq (Get-HandsUpLauncher $n) -and (Test-OwnInstall)) { return $true }
    }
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
# last successful log.md edit, the last piece of work and where the turn started.
# Work is: an edit of any file but the two exempt ones; any shell command that is
# not plainly read-only; or a ROSS Bridge or mail send. A chat that only answered
# questions is not logged (there is nothing to log). A log.md edit counts only once
# its tool result arrives without an error (a failed Edit logged nothing).
#
# EVERY line is parsed, and every decision is made on the parsed record: its own type
# ("user" or "assistant"), its content items' types, and a result's tool_use_id. No text
# test decides anything, so no JSON spelling (spacing, escapes, what else a record holds)
# can hide a prompt, a call or a result. The reader is .NET's JavaScriptSerializer with no
# length limit (ConvertFrom-Json in Windows PowerShell 5.1 refuses lines over 2 MB) and keys
# compared case-sensitively, as JSON's are. If the walk runs past $walkLimit seconds or any
# line is not JSON (even the last: it may be a call or a prompt cut short), the transcript
# is unreadable.
$k = 0; $lastLog = -1; $lastWork = -1; $turnStart = 0
# Tool ids are case-sensitive: an ordinal dictionary, not PowerShell's case-blind hashtable.
$pendingLog = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
$js = $null
try {
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
    $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $js.MaxJsonLength = [int]::MaxValue; $js.RecursionLimit = 1000
} catch { $js = $null }   # PowerShell 7 has no System.Web.Extensions: ConvertFrom-Json there (no 2 MB limit)
# Opening or reading the transcript can fail even after Test-Path succeeded (a
# lock, an access change, the file removed). That is not proof that no work
# happened, so it is treated as work (one nudge) and never as an error exit.
try {
if (-not $unreadable) {
foreach ($line in [IO.File]::ReadLines($tp)) {
    if ($hookClock.Elapsed.TotalSeconds -gt $walkLimit) { $unreadable = $true; break }
    # A blank line, whitespace only included, is not a record: the transcript is not whole (Codex PR #9
    # round 1, P2; Gemini PR #9 second pass: whitespace parses to nothing and was skipped).
    if ([string]::IsNullOrWhiteSpace($line)) { $unreadable = $true; break }
    # One line is parsed in one call that cannot be interrupted, so its cost is judged BEFORE the call (Gemini PR #9
    # finder P2-2): dense JSON (arrays, objects) took 0.21 s per million characters on Windows PowerShell 5.1,
    # measured (small objects were faster, 0.16 s); 0.25 s is used. A line that would end past the walk limit, or
    # any line over 12 million characters (about 2.5 s here, about 5 s on a laptop twice as slow, so the hook still
    # ends near 13 s at worst), makes the transcript unreadable: one nudge, never Claude Code's 15 s kill.
    if ($line.Length -gt 12000000 -or ($hookClock.Elapsed.TotalSeconds + $line.Length * 0.00000025) -gt $walkLimit) { $unreadable = $true; break }
    # The parsed value is assigned inside each branch, never through a pipeline or an if-expression, which
    # would unwrap a one-element array ("[{}]") into the object inside it (Codex PR #10 round 1, P2).
    $o = $null
    try { if ($js) { $o = $js.DeserializeObject($line) } else { $o = ConvertFrom-Json -InputObject $line -NoEnumerate } } catch { $unreadable = $true; break }
    # Every record is a JSON object. A line that parses to anything else (null, false, a number, a string) is
    # not a record: the transcript is not whole (Gemini PR #9 second pass).
    if ($null -eq $o -or -not ($o -is [Collections.IDictionary] -or $o -is [Management.Automation.PSCustomObject])) { $unreadable = $true; break }
    # Records other than Claude's calls and the person's side (progress, snapshots, summaries) are
    # skipped before anything else is read from them (Gemini PR #8 item 3: per-line cost).
    $rt = $o.type
    if ($rt -cne 'user' -and $rt -cne 'assistant') { continue }
    $mc = $o.message.content
    $items = @($mc)
    if ($rt -ceq 'user') {
        $results = New-Object System.Collections.Generic.List[object]
        if ($mc -isnot [string]) { foreach ($it in $items) { if ($it.type -ceq 'tool_result') { $results.Add($it) } } }
        if ($results.Count -eq 0) {
            # A prompt starts a new turn. A meta record (hook feedback and the like, isMeta true), a
            # compaction summary, a record shown only in the transcript, a subagent's (sidechain) prompt
            # and a record with no content are not the person's prompt and start nothing (Gemini PR #9
            # finder P2-1: treating one as a prompt would hide this turn's work in per-turn mode).
            if ($o.isMeta -ne $true -and $o.isCompactSummary -ne $true -and $o.isVisibleInTranscriptOnly -ne $true -and $o.isSidechain -ne $true -and $mc) { $turnStart = $k }
            continue
        }
        # A tool result: it never starts a turn. It may confirm a pending log.md edit.
        foreach ($c in $results) {
            $id = [string]$c.tool_use_id
            if ($id -and $pendingLog.ContainsKey($id)) {
                if ($c.is_error -ne $true -and $pendingLog[$id] -gt $lastLog) { $lastLog = $pendingLog[$id] }
                [void]$pendingLog.Remove($id)
            }
        }
        continue
    }
    # Only Claude's own (assistant) records hold its tool calls.
    foreach ($c in $items) {
        if ($c.type -cne 'tool_use') { continue }
        $k++
        $tool = [string]$c.name
        if ($ambiguous) {
            # No single workspace to compare paths with: any edit, any shell command that is not
            # read-only, or any send is work.
            if ($editTools -contains $tool -or ($tool -like 'mcp__*' -and $tool -like '*__send') -or ($shellTools -contains $tool -and -not (Test-ReadOnly ([string]$c.input.command)))) { $lastWork = $k }
        } elseif ($editTools -contains $tool) {
            # NotebookEdit names its file in notebook_path, the others in file_path: the field is chosen by
            # the tool's name, so an extra field cannot name another file (Gemini PR #9 finder P3-2).
            $p = Get-NormalPath $(if ($tool -eq 'NotebookEdit') { [string]$c.input.notebook_path } else { [string]$c.input.file_path })
            # An edit is WORK unless it is one of the two exempt files, named by a plain path. The
            # workspace log.md counts as logging once its result arrives without an error.
            if ($p -and -not $p.StartsWith('?') -and $p -eq $logKey -and $c.id -and (Test-PlainPath $p)) { $pendingLog[[string]$c.id] = $k }
            elseif ($p -and -not $p.StartsWith('?') -and $p -eq $requestKey -and (Test-PlainPath $p)) { continue }
            else { $lastWork = $k }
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
if ($hookClock.Elapsed.TotalSeconds -gt $walkLimit) { $unreadable = $true }
# The chat could not be read whole: what happened is unknown, so one nudge (never a silent pass).
if ($unreadable) { Send-Block $nudge }
# Ambiguous or misconfigured: any work in this turn. Otherwise: work after the last log entry.
$owed = if ($perTurn) { $lastWork -gt $turnStart } else { $lastWork -gt $lastLog }
if ($owed) { Send-Block $nudge }
exit 0
