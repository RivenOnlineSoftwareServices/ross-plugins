# merge-ready.ps1 - runs the hosted Windows tests for a pull request that is ready to merge, and returns C6's line.
#
# It reads the PR's head commit and its base branch's tip, starts ONE windows-tests run for exactly that pair with
# a one-time id in the run's name, finds that run by the id (no other run can answer), waits for it, and checks the
# head, the base branch and its tip again. Only if nothing moved does it report:
#   C6 hosted Windows: PASS at head <sha>, <base> <sha>, run <id> <url>
#   C6 hosted Windows: FAIL at head <sha>, <base> <sha>, run <id> <url> (test failed: <steps>)
# The run tests the head MERGED INTO that base commit, with the workflow file of that same base commit. Nothing runs
# on this machine. FAIL means a test step failed; a run that did not run every test (bad inputs, the head does not
# merge, a setup failure, a timeout) is UNKNOWN, never FAIL.
# A second call for the same PR cancels the first call's run (one run per PR); that first call then says UNKNOWN.
#
# Usage (repo root, gh signed in):
#   powershell -NoProfile -ExecutionPolicy Bypass -File scripts\merge-ready.ps1 -Pr 12 [-Comment] [-TimeoutMinutes 45]
#   -Comment posts the line on the PR first; the line is printed only once the comment is posted.
#   -WorkflowRef <branch> runs the workflow file from that branch instead of the PR's base (only to test a change
#   to the workflow itself; normally the base's copy is used, so a PR cannot change the test that judges it). A
#   passing run then prints "C6 hosted Windows: WORKFLOW-TEST PASS ..." and exits 3, never 0: it is NOT a merge-ready
#   PASS, because the test logic came from that branch, not from the base.
# The line holds only while the base tip is still the <base> <sha> it names. --match-head-commit guards the head
# but not the base, so right before merging check both again: the PR's base branch
# (`gh pr view <n> --json baseRefName`) must still be <base>, and its tip
# (`gh api repos/{owner}/{repo}/git/ref/heads/<base> --jq .object.sha`, with each part of <base> between slashes
# URL-encoded, e.g. release%23candidate for release#candidate) must still be <sha>. If either changed, run this
# again. Then merge with `gh pr merge <n> --match-head-commit <head sha from the line>`.
# Exit: 0 passed, 1 failed, 2 could not tell (PR not open, head or base moved, run cancelled, gh error, timeout),
# 3 passed with a workflow under test (-WorkflowRef). Only 0 is a merge-ready pass.
param(
    [Parameter(Mandatory = $true)][int]$Pr,
    [switch]$Comment,
    [int]$TimeoutMinutes = 45,
    [int]$PollSeconds = 20,
    [string]$WorkflowRef = ''
)
$ErrorActionPreference = 'Stop'
$Workflow = 'windows-tests.yml'

function Invoke-Gh([string[]]$ghArgs) {
    # Windows PowerShell 5.1 turns a native command's stderr into an error record, which 'Stop' makes fatal even
    # when the command succeeded. So stderr goes to a file and success is judged by the exit code alone.
    $errFile = [IO.Path]::GetTempFileName()
    $saved = $ErrorActionPreference
    try {
        $ErrorActionPreference = 'Continue'
        $out = & gh @ghArgs 2> $errFile
        $code = $LASTEXITCODE
    } finally {
        $ErrorActionPreference = $saved
    }
    $err = [IO.File]::ReadAllText($errFile).Trim()
    Remove-Item -LiteralPath $errFile -Force -ErrorAction SilentlyContinue
    if ($code -ne 0) { throw "gh $($ghArgs -join ' ') failed (exit $code): $err" }
    return (@($out) -join "`n")
}
function Stop-Unknown([string]$why) { "C6 hosted Windows: UNKNOWN for PR #$Pr - $why"; exit 2 }
function Get-RefSha([string]$branch) {
    # Each part of the branch name is URL-encoded, so a name with "#", "?" or "%" reads that branch and no other.
    $path = (@($branch -split '/') | ForEach-Object { [uri]::EscapeDataString($_) }) -join '/'
    return (Invoke-Gh @('api', "repos/{owner}/{repo}/git/ref/heads/$path", '--jq', '.object.sha')).Trim()
}
function Get-State {
    # The PR's state and head, and its base branch's CURRENT tip (read from the branch, not from the PR).
    $i = Invoke-Gh @('pr', 'view', "$Pr", '--json', 'state,headRefOid,baseRefName') | ConvertFrom-Json
    $tip = Get-RefSha ([string]$i.baseRefName)
    return [pscustomobject]@{ State = $i.state; Head = $i.headRefOid; BaseName = [string]$i.baseRefName; Base = $tip }
}
function Get-Run([string]$id) {
    return (Invoke-Gh @('run', 'view', $id, '--json', 'databaseId,status,conclusion,url,attempt,displayTitle,headSha') | ConvertFrom-Json)
}

try {
    $s = Get-State
    if ($s.State -ne 'OPEN') { Stop-Unknown "the PR is $($s.State), not open" }
    if ($s.Head -cnotmatch '^[0-9a-f]{40}$' -or $s.Base -cnotmatch '^[0-9a-f]{40}$') { Stop-Unknown 'the head or base commit could not be read' }
    # The workflow file that judges the PR: normally the base's own copy at exactly the recorded base commit.
    $ref = if ($WorkflowRef) { $WorkflowRef } else { $s.BaseName }
    $wantWorkflow = if ($WorkflowRef) { Get-RefSha $WorkflowRef } else { $s.Base }
    $nonce = [guid]::NewGuid().ToString('N')
    # The workflow's run-name is rendered by GitHub from the run's own inputs, so a run with exactly this name was
    # given exactly this PR, head, base and one-time id.
    $title = "windows-tests PR $Pr head $($s.Head) base $($s.Base) id $nonce"
    Invoke-Gh @('workflow', 'run', $Workflow, '--ref', $ref, '-f', "pr=$Pr", '-f', "head_sha=$($s.Head)",
        '-f', "base_sha=$($s.Base)", '-f', "nonce=$nonce") | Out-Null

    # Find the run by its exact name. What binds the result is that name: GitHub renders it from the run's own inputs,
    # so the selected run was given exactly this PR, head, base and id, whatever other runs exist. The checks below
    # (another name with this id, or two runs with it, among the last 50 seen so far) are only an early warning
    # that someone reused the id; they cannot see every run and are not relied on.
    $runId = ''
    $findBy = (Get-Date).AddMinutes(5)
    while (-not $runId -and (Get-Date) -lt $findBy) {
        Start-Sleep -Seconds 5
        $list = Invoke-Gh @('run', 'list', '--workflow', $Workflow, '--event', 'workflow_dispatch', '--limit', '50',
            '--json', 'databaseId,displayTitle') | ConvertFrom-Json
        $hits = @(@($list) | Where-Object { ([string]$_.displayTitle).Contains($nonce) })
        if (@($hits | Where-Object { [string]$_.displayTitle -cne $title }).Count -gt 0) { Stop-Unknown "a run carries this call's id with other inputs" }
        if ($hits.Count -gt 1) { Stop-Unknown "$($hits.Count) runs carry this call's id" }
        if ($hits.Count -eq 1) { $runId = [string]$hits[0].databaseId }
    }
    if (-not $runId) { Stop-Unknown 'the started run did not appear within 5 minutes' }

    $deadline = (Get-Date).AddMinutes($TimeoutMinutes)
    $run = Get-Run $runId
    while ($run.status -ne 'completed') {
        if ((Get-Date) -ge $deadline) { Stop-Unknown "run $runId did not finish within $TimeoutMinutes minutes" }
        Start-Sleep -Seconds $PollSeconds
        $run = Get-Run $runId
    }
    if ($run.conclusion -eq 'cancelled') { Stop-Unknown "run $runId was cancelled (a newer run for this PR replaces it)" }
    if ($run.headSha -cne $wantWorkflow) { Stop-Unknown "run $runId used the workflow at $($run.headSha), not $wantWorkflow ($ref moved before the run started); run this again" }

    # The steps of exactly the attempt that was read. Tests are the steps named "test: ...".
    $jobs = Invoke-Gh @('run', 'view', $runId, '--attempt', "$($run.attempt)", '--json', 'jobs') | ConvertFrom-Json
    $steps = @(@($jobs.jobs) | ForEach-Object { @($_.steps) })
    $tests = @($steps | Where-Object { [string]$_.name -clike 'test: *' })
    $failedTests = @($tests | Where-Object { $_.conclusion -eq 'failure' })
    if ($tests.Count -eq 0) { Stop-Unknown "run $runId has no test steps" }
    if ($failedTests.Count -gt 0) {
        $verdict = 'FAIL'
    } elseif ($run.conclusion -eq 'success' -and @($tests | Where-Object { $_.conclusion -ne 'success' }).Count -eq 0) {
        $verdict = 'PASS'
    } else {
        # Nothing failed a test, yet not every test passed: inputs, checkout, merge, setup or a timeout stopped it.
        $bad = @($steps | Where-Object { $_.conclusion -eq 'failure' } | ForEach-Object { $_.name }) -join ', '
        Stop-Unknown "run $runId did not run every test ($($run.conclusion); failed: $bad); see $($run.url)"
    }

    # Before reporting: the run must not have been re-run since it was read, and the PR, its head, its base branch
    # and that branch's tip must still be what the run tested.
    $again = Get-Run $runId
    if ($again.status -ne 'completed' -or $again.attempt -ne $run.attempt -or $again.conclusion -ne $run.conclusion -or
        $again.headSha -cne $run.headSha -or [string]$again.displayTitle -cne $title) {
        Stop-Unknown "run $runId was re-run while being read; run this again"
    }
    $now = Get-State
    if ($now.State -ne 'OPEN') { Stop-Unknown "the PR became $($now.State)" }
    if ($now.Head -cne $s.Head) { Stop-Unknown "the head moved from $($s.Head) to $($now.Head) during the run; run this again" }
    if ($now.BaseName -cne $s.BaseName) { Stop-Unknown "the PR's base changed from $($s.BaseName) to $($now.BaseName); run this again" }
    if ($now.Base -cne $s.Base) { Stop-Unknown "$($s.BaseName) moved from $($s.Base) to $($now.Base) during the run; run this again" }

    $where = "at head $($s.Head), $($s.BaseName) $($s.Base), run $runId $($run.url)"
    $kind = ''
    if ($WorkflowRef) {
        # Test logic from another branch: never a merge-ready result.
        $kind = 'WORKFLOW-TEST '
        $where += " (workflow under test from $WorkflowRef $wantWorkflow, not the base's; not a merge-ready result)"
    }
    $line = if ($verdict -eq 'PASS') { "C6 hosted Windows: $($kind)PASS $where" } else { "C6 hosted Windows: $($kind)FAIL $where (test failed: $((@($failedTests | ForEach-Object { $_.name })) -join ', '))" }
    if ($Comment) { Invoke-Gh @('pr', 'comment', "$Pr", '--body', $line) | Out-Null }
    $line
    if ($verdict -ne 'PASS') { exit 1 }
    if ($WorkflowRef) { exit 3 }
    exit 0
} catch {
    Stop-Unknown $_.Exception.Message
}
