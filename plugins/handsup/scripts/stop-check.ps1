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
#   - library overlapping the workspace (misconfigured), more than one matching
#     scheme, or an unreadable/missing transcript: one fixed nudge per turn, and
#     it is not remembered across turns. Named residual: work done in such a
#     turn is not asked for again later (setup refuses to save an overlapping
#     library so the first case should not arise).
# If the transcript does not record a block (stop_hook_active true but none
# counted) the hook passes, so it can never loop. It always exits 0 and is
# silent outside HandsUp work. Reads the transcript only for Claude's own tool
# calls (names, file paths, shell commands).

$ErrorActionPreference = 'SilentlyContinue'
. (Join-Path $PSScriptRoot 'handsup-find.ps1')
. (Join-Path $PSScriptRoot 'launcher.ps1')   # the fixed launcher commands the skills ship (the read-only exception below)
$tok = 'HandsUp stop-check:'

$inp = $null
try { $inp = (New-Object IO.StreamReader([Console]::OpenStandardInput(), (New-Object Text.UTF8Encoding $false))).ReadToEnd() | ConvertFrom-Json } catch { exit 0 }
if (-not $inp) { exit 0 }
$active = [bool]$inp.stop_hook_active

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
function Test-OwnInstall {
    # The launcher runs the USER-scope install recorded in installed_plugins.json. The exemption is only true when the
    # plugin running THIS hook (CLAUDE_PLUGIN_ROOT, else the folder above this script) is that same install: from any
    # other copy (a project install, an older folder) the launcher would run a script this hook has not vouched for.
    $root = if ($env:CLAUDE_PLUGIN_ROOT) { $env:CLAUDE_PLUGIN_ROOT } else { Split-Path -Parent $PSScriptRoot }
    $inst = Get-HandsUpUserInstall
    if (-not $inst) { return $false }
    try { return ([IO.Path]::GetFullPath($root).TrimEnd([char]92) -ieq $inst) } catch { return $false }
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
# last successful log.md edit and the last piece of work. Work is: an edit of a
# file in the workspace or the scheme library; any shell command that is not
# plainly read-only; or a ROSS Bridge or mail send. A chat that only answered
# questions is not logged (there is nothing to log). A log.md edit counts only
# once its tool result arrives without an error (a failed Edit logged nothing).
# A user prompt starts a new turn; lines holding this hook's own block reason
# are counted per turn. Only lines holding a tool call, a tool result or a
# prompt are looked at, to keep this fast on long chats.
$k = 0; $lastLog = -1; $lastWork = -1; $turnStart = 0; $blocks = 0
$pendingLog = @{}
# Opening or reading the transcript can fail even after Test-Path succeeded (a
# lock, an access change, the file removed). That is not proof that no work
# happened, so it is treated as work (one nudge) and never as an error exit.
try {
if (-not $unreadable) {
foreach ($line in [IO.File]::ReadLines($tp)) {
    $isCall = ($line.IndexOf('"tool_use"') -ge 0)
    $isResult = ($line.IndexOf('"tool_result"') -ge 0)
    # A user record with no tool_result ITEM is a prompt (or hook feedback) even when
    # its text holds the words "tool_use" or "tool_result" (0.3.1, finder item 1).
    # Matched with any JSON spacing (Codex PR #7 round 3): "type": "user" is still a user record.
    $hasUser = $line -match '"type"\s*:\s*"user"'
    $isPrompt = $hasUser -and ($line -notmatch '"type"\s*:\s*"tool_result"')
    if ($isPrompt -or (-not $isCall -and -not $isResult)) {
        if (-not $hasUser) { continue }
        # Only a PARSED user record counts. Claude Code writes Stop-hook feedback as a
        # user record with isMeta true whose text starts "Stop hook feedback:"; a block
        # of this hook also holds $tok. Any other meta record is ignored; a record
        # without isMeta is a real prompt and starts a new turn (user text that merely
        # holds $tok is a prompt, never a block).
        $u = $null; try { $u = $line | ConvertFrom-Json } catch { continue }
        $mc = $u.message.content
        # Decided on the PARSED record, not its spelling (Codex PR #7 round 1): a record with
        # any tool_result item is a tool result however its JSON is spaced, and goes on to
        # the result handling below; it never starts a turn or resets the block count.
        $hasResult = ($mc -isnot [string]) -and (@(@($mc) | Where-Object { $_.type -eq 'tool_result' }).Count -gt 0)
        # Only a record whose own type is "user" is a prompt: an assistant tool call whose input
        # merely holds "type":"user" is a call and goes on to the call handling (Gemini PR #7 item 4).
        if ($u.type -eq 'user' -and -not $hasResult) {
            $txt = if ($mc -is [string]) { $mc } else { (@($mc) | ForEach-Object { if ($_.type -eq 'text') { [string]$_.text } }) -join "`n" }
            if ($u.isMeta -eq $true) { if ($txt.StartsWith('Stop hook feedback:') -and $txt.Contains($tok)) { $blocks++ } }
            else { $blocks = 0; $turnStart = $k }
            continue
        }
    }
    if (-not $isCall) {
        # A line with only tool results is parsed only when it may answer a
        # pending log.md edit: results can be megabytes (file reads), and
        # parsing every one could run past the hook's time limit.
        if ($pendingLog.Count -eq 0) { continue }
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
        if ($ambiguous) {
            # No workspace to compare paths with: any edit, any shell command that
            # is not read-only, or any send is work.
            if ($editTools -contains $tool -or ($tool -like 'mcp__*' -and $tool -like '*__send') -or ($shellTools -contains $tool -and -not (Test-ReadOnly ([string]$c.input.command)))) { $lastWork = $k }
        } elseif ($editTools -contains $tool) {
            # NotebookEdit names its file in notebook_path, the others in file_path.
            $p = Get-NormalPath $(if ($c.input.file_path) { [string]$c.input.file_path } else { [string]$c.input.notebook_path })
            if (-not $p) { continue }
            # A path that could not be resolved (Get-NormalPath's "?" key) might be anywhere: work.
            if ($p.StartsWith('?')) { $lastWork = $k; continue }
            # Inside the library is decided FIRST: any edit there is work, even the
            # workspace log.md when the library is (or contains) the workspace.
            # Only then do the log and bookkeeping exemptions apply.
            if ($libKey -and ($p -eq $libKey -or $p.StartsWith($libKey + '\'))) { $lastWork = $k }
            elseif ($p -eq $logKey) { if ($c.id) { $pendingLog[[string]$c.id] = $k } }
            elseif (Test-WikiBookkeeping $p) { continue }
            elseif (($p.StartsWith($wsKey + '\') -and $p -ne $tasksKey) -or ($wikiKey -and $p.StartsWith($wikiKey + '\'))) { $lastWork = $k }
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

function Send-Block([string]$reason) { @{ decision = 'block'; reason = "$tok $reason" } | ConvertTo-Json -Compress | Write-Output }

# A continuation we cannot count (stop_hook_active but no block recorded in the
# transcript) passes: the hook must never loop.
if ($active -and $blocks -eq 0) { exit 0 }

if ($ambiguous) {
    if ($lastWork -gt $turnStart -and $blocks -lt 1) {
        Send-Block "more than one scheme matches this folder (the briefing lists them), so your work cannot be logged to the right workspace. Tell the person in one plain line to move this chat to the chosen scheme's own workspace folder (under HandsUp in their user folder) before doing more work, then finish your reply."
    }
    exit 0
}

if ($ws.Misconfigured) {
    # The library equals or contains the workspace, so the workspace log.md is
    # library work and can never count as logging. Say what is wrong instead of
    # asking for a log entry (one nudge per turn, not remembered).
    if ($lastWork -gt $turnStart -and $blocks -lt 1) {
        Send-Block "this workspace's handsup.json has a library folder that equals or contains the workspace folder, so your work cannot be logged automatically. Do not edit log.md for this. Tell the person in one plain line to fix library in handsup.json (it must be the shared SharePoint folder, separate from the workspace; /handsup:setup fixes it), then finish your reply."
    }
    exit 0
}

if ($lastWork -gt $lastLog -and $blocks -lt 2) {
    # Block reasons are fixed text only: nothing from handsup.json, a path or a
    # file name is ever put into one.
    Send-Block "you changed files in the person's workspace after the last log.md entry. Before finishing, in this order: first do all the filing (the private wiki, as your working rules say) and update tasks.md; then, as the very LAST write, add one line per thing done to the workspace log.md (- <date>: <what>). Write nothing after it. Do it quietly, then finish your reply with one short line saying it is logged."
}
exit 0
