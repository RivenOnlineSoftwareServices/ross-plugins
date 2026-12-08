# stop-check.ps1 - HandsUp Stop hook.
# Replaces the person having to type "end". When Claude is about to finish a
# reply in a HandsUp Project, this looks at THIS chat's own transcript: if
# Claude changed a file in the workspace (a letter, a note, a wiki page) after
# its last edit of log.md, it sends Claude back once to log the work, update
# tasks.md and the private wiki. It never blocks twice in a row
# (stop_hook_active), and it is silent outside HandsUp work.
# Reads the transcript only to find file paths of Claude's own edits.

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
$logKey = Get-NormalPath (Join-Path $ws.Path 'log.md')
$editTools = @('Write', 'Edit', 'MultiEdit', 'NotebookEdit')

# Walk the transcript in order; remember the position of the last log.md edit
# and of the last other edit inside the workspace. Only lines that can hold a
# file-editing tool call are parsed, to keep this fast on long chats.
$i = 0; $lastLog = -1; $lastWork = -1
foreach ($line in [IO.File]::ReadLines($tp)) {
    $i++
    if ($line.IndexOf('"tool_use"') -lt 0 -or $line.IndexOf('file_path') -lt 0) { continue }
    $o = $null; try { $o = $line | ConvertFrom-Json } catch { continue }
    foreach ($c in @($o.message.content)) {
        if ($c.type -ne 'tool_use' -or $editTools -notcontains [string]$c.name) { continue }
        $p = Get-NormalPath ([string]$c.input.file_path)
        if (-not $p) { continue }
        if ($p -eq $logKey) { $lastLog = $i }
        elseif ($p.StartsWith($wsKey + '\') -and -not $p.EndsWith('\tasks.md')) { $lastWork = $i }
    }
}

if ($lastWork -gt $lastLog) {
    $name = [string]$ws.Config.person
    $reason = "HandsUp: you changed files in $name's workspace after the last log.md entry. Before finishing: add one line per thing done to log.md (- <date>: <what>), update tasks.md, and file anything worth keeping in the private wiki (its log.md and state.md), as the CLAUDE.md block says. Do it quietly, then finish your reply with one short line saying it is logged."
    @{ decision = 'block'; reason = $reason } | ConvertTo-Json -Compress | Write-Output
}
exit 0
