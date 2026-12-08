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
try { $inp = [Console]::In.ReadToEnd() | ConvertFrom-Json } catch { exit 0 }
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
$editTools = @('Write', 'Edit', 'MultiEdit', 'NotebookEdit')
$shellTools = @('Bash', 'PowerShell')
# A shell command counts as work only when it looks like it writes something
# (reading a file to answer a question is not work to log).
$writeWords = '(set-content|add-content|out-file|copy-item|move-item|new-item|remove-item|rename-item|export-|writealltext|writealllines|appendalltext|writeallbytes|\.save\(|-outfile|\bcp\b|\bmv\b|\brm\b|\bmkdir\b|\btee\b|(?<![0-9&])>(?!&))'
# A single command that appends to log.md (Add-Content or >> on a path ending log.md).
$logWrite = '^\s*(add-content\s+(-literalpath\s+|-path\s+)?["'']?[^"'']*log\.md["'']?\s|.*>>\s*["'']?[^"'';&|]*log\.md["'']?\s*$)'

# Walk the transcript in order, numbering every tool call (several can sit in
# one transcript line, so the count is per call, not per line). Remember the
# last log.md edit and the last piece of work. Work is: an edit of a file in
# the workspace or the scheme library; a shell command that names the
# workspace or the library; or a ROSS Bridge send. A chat that only answered
# questions is not logged (there is nothing to log). Only lines holding a tool
# call are parsed, to keep this fast on long chats.
$k = 0; $lastLog = -1; $lastWork = -1
foreach ($line in [IO.File]::ReadLines($tp)) {
    if ($line.IndexOf('"tool_use"') -lt 0) { continue }
    $o = $null; try { $o = $line | ConvertFrom-Json } catch { continue }
    foreach ($c in @($o.message.content)) {
        if ($c.type -ne 'tool_use') { continue }
        $k++
        $tool = [string]$c.name
        if ($editTools -contains $tool) {
            $p = Get-NormalPath ([string]$c.input.file_path)
            if (-not $p) { continue }
            if ($p -eq $logKey) { $lastLog = $k }
            elseif (($p.StartsWith($wsKey + '\') -and -not $p.EndsWith('\tasks.md')) -or ($libKey -and $p.StartsWith($libKey + '\'))) { $lastWork = $k }
        } elseif ($shellTools -contains $tool) {
            # This is a HandsUp chat, so any shell command that writes counts as
            # work, whether its paths are absolute or relative. Only a command
            # whose whole job is appending to log.md counts as the log entry;
            # reading log.md, or naming it while writing something else, does not.
            $cmd = ([string]$c.input.command).ToLowerInvariant()
            if ($cmd -notmatch $writeWords) { continue }
            if ($cmd -match $logWrite -and $cmd -notmatch '[;&|]|\r|\n') { $lastLog = $k } else { $lastWork = $k }
        } elseif ($tool -like 'mcp__*' -and $tool -like '*__send') {
            $lastWork = $k
        }
    }
}

if ($lastWork -gt $lastLog) {
    $name = [string]$ws.Config.person
    $reason = "HandsUp: you changed files in $name's workspace after the last log.md entry. Before finishing: add one line per thing done to log.md (- <date>: <what>), update tasks.md, and file anything worth keeping in the private wiki (its log.md and state.md), as the CLAUDE.md block says. Do it quietly, then finish your reply with one short line saying it is logged."
    @{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress | Write-Output
}
exit 0
