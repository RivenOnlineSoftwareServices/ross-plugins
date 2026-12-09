# stop-check.ps1 - HandsUp Stop hook.
# Replaces the person having to type "end". When Claude is about to finish a
# reply in a HandsUp Project, this looks at THIS chat's own transcript: if
# Claude did work after its last successful edit of log.md (changed a file in
# the workspace or the scheme library, ran a shell command that writes there,
# or sent a ROSS Bridge message), it sends Claude back to log the work, update
# tasks.md and the private wiki. /handsup:end writes log.md LAST, so it needs
# no exemption.
#
# Stateless: nothing is remembered between runs (no marker or state files). The
# loop guard counts this hook's own blocks in the transcript since the last user
# prompt (every block reason starts with $tok):
#   - normal case: work after the last log entry is blocked up to 2 times a turn,
#     and the check also covers work done in the continuation after a block;
#   - library overlapping the workspace (misconfigured), a library or private wiki
#     setting that is not a full folder path, or more than one matching
#     scheme: one fixed nudge per turn, and it is not remembered across turns.
#     Named residual: work done in such a turn is not asked for again later
#     (setup refuses to save an overlapping library so the first case should not arise).
#   - a transcript that cannot be read whole (missing, locked, over 100 MB, a line
#     that is not JSON, or out of time): the turn and its blocks are unknown, so the
#     answer depends only on stop_hook_active (see the fallback after the walk).
# If the transcript does not record a block (stop_hook_active true but none
# counted) the hook passes, so it can never loop. It always exits 0 and is
# silent outside HandsUp work. Reads the transcript only for Claude's own tool
# calls (names, file paths, shell commands).
$ErrorActionPreference = 'SilentlyContinue'
# The whole hook runs on one budget (Claude Code stops it at 15 seconds): the transcript walk
# gives up at $walkLimit seconds, counted from the process start (Codex PR #8 round 1).
$hookClock = [Diagnostics.Stopwatch]::StartNew()
# Counted from the PROCESS start, so PowerShell's own start-up is inside the budget (Gemini PR #8
# item 3); 8 seconds leaves room for one last large line and the reply inside Claude Code's 15.
$startedAgo = 0
try { $startedAgo = [Math]::Max(0, ((Get-Date) - (Get-Process -Id $PID).StartTime).TotalSeconds) } catch { $startedAgo = 0 }
$walkLimit = 8 - $startedAgo
# Tests may only LOWER the budget (to force the fallback); nothing can raise it.
$testBudget = $env:HANDSUP_TEST_BUDGET_MS -as [double]
if ($testBudget -gt 0 -and ($testBudget / 1000) -lt $walkLimit) { $walkLimit = $testBudget / 1000 }
. (Join-Path $PSScriptRoot 'handsup-find.ps1')
. (Join-Path $PSScriptRoot 'launcher.ps1')   # the fixed launcher commands the skills ship (the read-only exception below)
$tok = 'HandsUp stop-check:'

$inp = $null
try { $inp = (New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))).ReadToEnd() | ConvertFrom-Json } catch { exit 0 }
if (-not $inp) { exit 0 }
$active = [bool]$inp.stop_hook_active

# A HARD deadline (Codex PR #8 round 2): the per-line time check above cannot interrupt one slow
# read or parse, so a watchdog on its own thread ends the hook 11 seconds after the process started,
# inside Claude Code's 15. Until the hook knows this is HandsUp work it ends silently (as for any
# other chat); from then on it gives the unreadable-transcript answer below ($guard.Reason). The main
# thread takes the same lock before it answers, so exactly one of the two answers, once. It ends the
# process with TerminateProcess (exit code 0): Environment.Exit waits for the busy main thread.
$deadlineMs = [Math]::Max(0, (11 - $startedAgo) * 1000)
$testDeadline = $env:HANDSUP_TEST_DEADLINE_MS -as [double]
if ($testDeadline -gt 0) { $testDeadline = [Math]::Max(0, $testDeadline - $startedAgo * 1000); if ($testDeadline -lt $deadlineMs) { $deadlineMs = $testDeadline } }
$guard = [hashtable]::Synchronized(@{ Done = $false; Reason = $null })
try {
    $watch = [powershell]::Create()
    [void]$watch.AddScript({
        param($g, $ms)
        Start-Sleep -Milliseconds $ms
        [Threading.Monitor]::Enter($g.SyncRoot)
        if ($g.Done) { [Threading.Monitor]::Exit($g.SyncRoot); return }
        $g.Done = $true
        if ($g.Reason) { [Console]::Out.Write($g.Reason); [Console]::Out.Flush() }
        $p = [Diagnostics.Process]::GetCurrentProcess()
        $nm = [Diagnostics.Process].Assembly.GetType('Microsoft.Win32.NativeMethods')
        $tp = if ($nm) { $nm.GetMethod('TerminateProcess', [Reflection.BindingFlags]'NonPublic,Public,Static') }
        if ($tp) { [void]$tp.Invoke($null, @($p.SafeHandle, 0)) }
        [Environment]::Exit(0)
    }).AddArgument($guard).AddArgument([int]$deadlineMs)
    [void]$watch.BeginInvoke()
} catch { }
function Stop-Hook([string]$reason) {
    # The one way the hook ends once the watchdog runs: take the lock, mark the answer given, then
    # print the block (if any). Block reasons are fixed text only: nothing from handsup.json, a path
    # or a file name is ever put into one.
    [Threading.Monitor]::Enter($guard.SyncRoot)
    if ($guard.Done) { [Threading.Monitor]::Exit($guard.SyncRoot); exit 0 }
    $guard.Done = $true
    [Threading.Monitor]::Exit($guard.SyncRoot)
    if ($reason) { @{ decision = 'block'; reason = "$tok $reason" } | ConvertTo-Json -Compress | Write-Output }
    exit 0
}
$cwd = if ($inp.cwd) { [string]$inp.cwd } else { (Get-Location).Path }
# Relative tool paths are resolved from the chat's own folder (see Get-NormalPath).
$script:HandsUpBase = $cwd
$found = @(Find-HandsUpMatches $cwd)
if ($found.Count -eq 0) { exit 0 }
# More than one scheme matches (several workspaces name this library): which one
# the work belongs to is unknown, so any work gets one fixed nudge per turn.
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
# A transcript over 100 MB could not be read inside the budget on a slow laptop (about 20 ms
# per MB measured on Windows PowerShell 5.1): it is not read at all, and counts as unreadable.
if (-not $unreadable) { try { if ((Get-Item -LiteralPath $tp -ErrorAction Stop).Length -gt 100MB) { $unreadable = $true } } catch { $unreadable = $true } }

$wsKey = if ($ws) { Get-NormalPath $ws.Path } else { '' }
# The library must be a full path ('' base): "C:lib", "\lib" or "lib" cannot be placed reliably.
$libKey = if ($ws -and $ws.Config.library) { Get-NormalPath ([string]$ws.Config.library) '' } else { '' }
# A library named through a subst drive is also compared as the folder that drive stands for, so a
# bookkeeping file under the real folder is library work too (Codex PR #8 round 2).
$libReal = if ($libKey -and -not $libKey.StartsWith('?')) { Resolve-SubstKey $libKey } else { '' }
$logKey = if ($ws) { Get-NormalPath (Join-Path $ws.Path 'log.md') } else { '' }
# Only the workspace's own tasks.md is exempt (a nested tasks.md is a real file).
$tasksKey = if ($ws) { Get-NormalPath (Join-Path $ws.Path 'tasks.md') } else { '' }
# The skills' request file (Read-HandsUpRequest): writing it is part of running a read-only script.
$requestKey = Get-NormalPath (Join-Path (Join-Path $env:USERPROFILE 'HandsUp') 'request.json') ''
# The private wiki: only the bookkeeping files the logging step itself writes
# (log.md, state.md, index.md, tasks.md directly in it, and anything under its
# memory folder) are exempt from counting as work. Any other edit there (a real
# page such as projects\plan.md) is work. If the wiki path equals, contains or
# sits inside the library path, nothing is exempt: every edit counts.
# A relative privateWiki setting belongs to the workspace, never to the folder the chat runs in.
# A setting that starts with a single slash ("\Wiki") names no drive and no workspace folder: it is
# a broken setting ('' base, so it fails closed), as session-brief also treats it (Gemini PR #8 item 2).
$pw = if ($ws -and $ws.Config.privateWiki) { [string]$ws.Config.privateWiki } else { '' }
$wikiBase = if ($pw -match '^[\\/](?![\\/])') { '' } else { [string]$ws.Path }
$wikiKey = if ($ws) { Get-NormalPath $(if ($pw) { $pw } else { Join-Path $ws.Path 'Wiki' }) $wikiBase } else { '' }
# A library or private wiki setting that cannot be keyed (Get-NormalPath's "?") is a broken
# setting: where work lands is unknown, so any edit counts as work and gets one fixed nudge
# per turn that names the setting (Codex PR #7 round 4, Gemini class sweep B6).
# A library that reaches this computer through a network share (Test-LocalShare) is refused the same
# way: it may be the plain local workspace or wiki under another name (Codex PR #8 round 2).
$badCfg = [bool]($ws -and ($libKey.StartsWith('?') -or $wikiKey.StartsWith('?') -or ($libReal -and (Test-LocalShare $libReal))))
function Test-UnderKey([string]$p, [string]$root) { return [bool]($root -and ($p -eq $root -or $p.StartsWith($root + '\') -or $root.StartsWith($p + '\'))) }
$wikiExempt = [bool]$wikiKey
if ((Test-UnderKey $wikiKey $libKey) -or (Test-UnderKey $wikiKey $libReal)) { $wikiExempt = $false }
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

# What this hook says when work is not logged, by kind of workspace, and how many times a turn.
if ($ambiguous) {
    # Which workspace the work belongs to is unknown.
    $nudge = "more than one scheme matches this folder (the briefing lists them), so your work cannot be logged to the right workspace. Tell the person in one plain line to move this chat to the chosen scheme's own workspace folder (under HandsUp in their user folder) before doing more work, then finish your reply."; $maxBlocks = 1
} elseif ($badCfg) {
    # The library or private wiki setting is not a full folder path: work cannot be placed, so
    # say what is wrong instead of asking for a log entry.
    $nudge = "this workspace's handsup.json names a library or private wiki folder that is not a full folder path (such as C:\...) or that reaches this computer through a network share, so your work cannot be checked. Do not edit log.md for this. Tell the person in one plain line to run /handsup:setup again to fix it, then finish your reply."; $maxBlocks = 1
} elseif ($ws.Misconfigured) {
    # The library equals or contains the workspace, so the workspace log.md is library work and
    # can never count as logging. Say what is wrong instead of asking for a log entry.
    $nudge = "this workspace's handsup.json has a library folder that equals or contains the workspace folder, so your work cannot be logged automatically. Do not edit log.md for this. Tell the person in one plain line to fix library in handsup.json (it must be the shared SharePoint folder, separate from the workspace; /handsup:setup fixes it), then finish your reply."; $maxBlocks = 1
} else {
    $nudge = "you changed files in the person's workspace after the last log.md entry. Before finishing, in this order: first do all the filing (the private wiki, as your working rules say) and update tasks.md; then, as the very LAST write, add one line per thing done to the workspace log.md (- <date>: <what>). Write nothing after it. Do it quietly, then finish your reply with one short line saying it is logged."; $maxBlocks = 2
}
# From here the watchdog gives the unreadable-transcript answer if the hook runs out of time.
if (-not $active) { $guard.Reason = (@{ decision = 'block'; reason = "$tok $nudge" } | ConvertTo-Json -Compress) }
# Tests only: hold the hook here, to reach the time limits without a huge transcript.
$stall = $env:HANDSUP_TEST_STALL_MS -as [int]
if ($stall -gt 0) { Start-Sleep -Milliseconds $stall }

# Walk the transcript in order, numbering every tool call (several can sit in
# one transcript line, so the count is per call, not per line). Remember the
# last successful log.md edit and the last piece of work. Work is: an edit of any
# file that is not one of the logging step's own bookkeeping files; any shell
# command that is not plainly read-only; or a ROSS Bridge or mail send. A chat
# that only answered questions is not logged (there is nothing to log). A log.md
# edit counts only once its tool result arrives without an error (a failed Edit
# logged nothing). A user prompt starts a new turn; this hook's own blocks are
# counted per turn.
#
# 0.3.1 (Codex PR #7 rounds 1-5, Gemini class sweep): EVERY line is parsed, and every
# decision is made on the parsed record: its own type ("user" or "assistant"), its
# content items' types, and a result's tool_use_id. No text test decides anything, so
# no JSON spelling (spacing, \u escapes, what else a record holds) can hide a prompt,
# a call or a result. The reader is .NET's JavaScriptSerializer with no length limit
# (ConvertFrom-Json in Windows PowerShell 5.1 refuses lines over 2 MB) and keys
# compared case-sensitively, as JSON's are. Measured on 5.1: about 20 ms per MB of
# transcript. If the walk runs past $walkLimit seconds (counted from the hook's start), or any
# line is not JSON, the transcript is unreadable: see the fallback after the walk.
$k = 0; $lastLog = -1; $lastWork = -1; $turnStart = 0; $blocks = 0
# Tool ids are case-sensitive: an ordinal dictionary, not PowerShell's case-blind hashtable.
$pendingLog = New-Object 'System.Collections.Generic.Dictionary[string,int]' ([StringComparer]::Ordinal)
$js = $null
try {
    Add-Type -AssemblyName System.Web.Extensions -ErrorAction Stop
    $js = New-Object System.Web.Script.Serialization.JavaScriptSerializer
    $js.MaxJsonLength = [int]::MaxValue; $js.RecursionLimit = 1000
} catch { $js = $null }   # PowerShell 7 has no System.Web.Extensions: ConvertFrom-Json there (no 2 MB limit)
# Only this hook's own feedback counts as one of its blocks: Claude Code writes it as a line
# "[<the hook's command>]: <its reason>", and this hook's command runs stop-check.ps1 and every
# reason it gives starts with $tok. Another hook's feedback that merely quotes $tok is not
# counted (Codex PR #8 round 1), nor is a command whose script name only ENDS in stop-check.ps1
# (such as other-stop-check.ps1): the name must stand alone, after a slash, a space or a quote
# and before a quote, a space or the closing bracket (Codex PR #8 round 2).
$ownFeedback = '(?m)^\[(?:[^\]\r\n]*[\\/ "''])?stop-check\.ps1(?:["''\s][^\]\r\n]*)?\]: ' + [regex]::Escape($tok)
# Opening or reading the transcript can fail even after Test-Path succeeded (a
# lock, an access change, the file removed). That is not proof that no work
# happened, so it is treated as work (one nudge) and never as an error exit.
try {
if (-not $unreadable) {
foreach ($line in [IO.File]::ReadLines($tp)) {
    if ($hookClock.Elapsed.TotalSeconds -gt $walkLimit) { $unreadable = $true; break }
    if (-not $line) { continue }
    # A line that is not JSON, even the last one, makes the transcript unreadable: it may be a call
    # or a prompt cut short, so what it held is unknown (Codex PR #8 rounds 1 and 2).
    $o = $null; try { $o = if ($js) { $js.DeserializeObject($line) } else { $line | ConvertFrom-Json } } catch { $unreadable = $true; break }
    if (-not $o) { continue }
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
            # A prompt or hook feedback. Claude Code writes Stop-hook feedback as a user
            # record with isMeta true whose text starts "Stop hook feedback:"; a block of
            # this hook also holds $tok. Any other meta record is ignored; a record without
            # isMeta is a real prompt and starts a new turn (user text that merely holds
            # $tok is a prompt, never a block).
            $txt = if ($mc -is [string]) { $mc } else { $tl = New-Object System.Collections.Generic.List[string]; foreach ($it in $items) { if ($it.type -ceq 'text') { $tl.Add([string]$it.text) } }; $tl -join "`n" }
            if ($o.isMeta -eq $true) { if ($txt.StartsWith('Stop hook feedback:') -and $txt -cmatch $ownFeedback) { $blocks++ } }
            else { $blocks = 0; $turnStart = $k }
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
    if ($o.type -cne 'assistant') { continue }
    foreach ($c in $items) {
        if ($c.type -cne 'tool_use') { continue }
        $k++
        $tool = [string]$c.name
        if ($ambiguous -or $badCfg) {
            # No workspace (or no usable library or wiki setting) to compare paths with: any
            # edit, any shell command that is not read-only, or any send is work.
            if ($editTools -contains $tool -or ($tool -like 'mcp__*' -and $tool -like '*__send') -or ($shellTools -contains $tool -and -not (Test-ReadOnly ([string]$c.input.command)))) { $lastWork = $k }
        } elseif ($editTools -contains $tool) {
            # NotebookEdit names its file in notebook_path, the others in file_path.
            $p = Get-NormalPath $(if ($c.input.file_path) { [string]$c.input.file_path } else { [string]$c.input.notebook_path })
            # 0.3.1 simplification (Rule #28 change of approach after Codex PR #7 round 5): an edit
            # is WORK unless its path is provably one of the logging step's own files, in plain
            # form. The hook no longer decides where a path lands (workspace, library, elsewhere),
            # so an alias (junction, subst or mapped drive), a short name, an unusual or missing
            # path, or a missing library setting can only add a nudge, never hide work.
            # Exempt, compared as canonical keys: the workspace log.md (counted as logging once
            # its result arrives without an error), the workspace tasks.md, the private wiki's
            # bookkeeping files, and HandsUp\request.json (the skills' request file).
            # A log.md inside the library (library equals or contains the workspace) is not
            # logging: that case is reported on its own below ($ws.Misconfigured).
            if (-not $p -or $p.StartsWith('?')) { $lastWork = $k }
            elseif ((Test-UnderKey $p $libKey) -or (Test-UnderKey $p $libReal)) { $lastWork = $k }
            elseif ($p -eq $logKey) { if ($c.id -and (Test-PlainPath $p)) { $pendingLog[[string]$c.id] = $k } else { $lastWork = $k } }
            elseif (($p -eq $tasksKey -or $p -eq $requestKey -or (Test-WikiBookkeeping $p)) -and (Test-PlainPath $p)) { continue }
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
# The time is checked once more after the last line (Codex PR #8 round 2).
if ($hookClock.Elapsed.TotalSeconds -gt $walkLimit) { $unreadable = $true }
if ($unreadable) {
    # The chat could not be read whole, so its turn and blocks are unknown and nothing read is
    # trusted. The tradeoff (Codex PR #8 round 2), chosen because the hook keeps no state of its own:
    #   - stop_hook_active false: one nudge on every such stop. Each one is a new stop of Claude's,
    #     and the continuation it starts has stop_hook_active true, so this never loops.
    #   - stop_hook_active true: pass, so it can never loop. Named residual: if ANOTHER Stop hook
    #     started that continuation, this hook did not nudge in it and unlogged work passes once.
    if ($active) { Stop-Hook '' }
    Stop-Hook $nudge
}

# A continuation we cannot count (stop_hook_active but no block recorded in the
# transcript) passes: the hook must never loop.
if ($active -and $blocks -eq 0) { Stop-Hook '' }

# One fixed nudge per turn for any work in the turn (ambiguous, broken setting, misconfigured);
# otherwise up to two for work after the last log entry.
$owed = if ($maxBlocks -eq 1) { $lastWork -gt $turnStart } else { $lastWork -gt $lastLog }
if ($owed -and $blocks -lt $maxBlocks) { Stop-Hook $nudge }
Stop-Hook ''
