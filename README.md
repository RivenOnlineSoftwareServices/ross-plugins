# ROSS plugins for Claude Code

Plugins from Riven Online Software Services (ROSS). This repository holds **setup steps and skills only**. No client's data, look, rules or documents live here: each plugin works from files on the user's own laptop, or from a signed-in ROSS connector.

## handsup

A workspace for people who run a community scheme (estate managers, building managers). In Claude Code it:

- **`/handsup:setup`** builds a Claude Code Project folder over the scheme's synced SharePoint library. It finds the letterhead and the rules in force (the person confirms them) and writes the workspace's `CLAUDE.md`, log and task list. It is safe to run again.
- **`/handsup:letter`** drafts a letter, notice or warning on the scheme's own letterhead (Word and PDF), quoting the scheme's rules word for word with the clause number. The person checks and sends it; Claude never sends.
- **`/handsup:start`** and **`/handsup:end`** open and close a working session: open tasks, recently changed shared files, rules changes, and a dated log.
- **`/handsup:settings`** changes the briefing, automatic logging, the changed-files window and ROSS Bridge sending (`bridgeSend`: `auto`, the default, sends questions, status updates and answers without asking again, except anything that commits the person, reports a decision, shares a link or document, or passes on anything from their private notes or private wiki; `ask` shows every message first). Residents' personal details, ID numbers, bank details, passwords, codes, keys and tokens are never sent either way, even with a yes.

Needs: Windows, the Claude desktop app with a paid plan, and OneDrive syncing the scheme's SharePoint library. PDFs need Microsoft Word on the laptop; without it you get the Word file and save it as PDF yourself.

If Windows blocks the plugin's scripts, Claude shows you the exact message. The plugin runs its scripts with a one-run bypass of the PowerShell execution policy and never changes your system settings; if your organisation blocks scripts entirely, ask your IT person.

### Install

In Claude Code:

```
/plugin marketplace add RivenOnlineSoftwareServices/ross-plugins
/plugin install handsup@ross
```

Then say "set up HandsUp". Install it from GitHub as above, not from a downloaded zip or folder: only a GitHub install can update itself. This needs Git for Windows on the laptop (without it, adding the marketplace fails with "Command 'git' not found").

### Updates

Setup asks once whether HandsUp may keep itself up to date (recommended). On yes it changes two values in your Claude user settings and nothing else: the `ross` marketplace gets `"autoUpdate": true`, and `FORCE_AUTOUPDATE_PLUGINS` is set to `"1"`, because the Claude desktop app runs Claude Code with its own updater off and plugins then update only with that variable. Each release raises the version in `plugin.json`; Claude notices it within about ten minutes of being opened. Your workspace, `handsup.json`, notes, letters, log and tasks are never touched by an update.

**Moving an older zip or folder install to GitHub (once).** In PowerShell: install Git (`winget install --id Git.Git -e --source winget --accept-package-agreements --accept-source-agreements`, click Yes), then run HandsUp's `auto-update` script from GitHub (the exact line is in the scheme's setup guide), then quit Claude fully and open it again. HandsUp stays installed; it is not removed and re-added.

## Tests

Run from the repository root on Windows, under Windows PowerShell 5.1. Each test takes a scratch folder of its own and wipes it on every run; it refuses any folder that is not its own.

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File plugins\handsup\tests\autoupdate-test.ps1 -Root $env:TEMP\hu-autoupdate
powershell -NoProfile -ExecutionPolicy Bypass -File plugins\handsup\tests\hooks-test.ps1 -Scripts $PWD\plugins\handsup\scripts -Root $env:TEMP\hu-hooks
powershell -NoProfile -ExecutionPolicy Bypass -File plugins\handsup\tests\libmap-test.ps1 -Root $env:TEMP\hu-libmap
```

The same run happens on hosted Windows (`.github/workflows/windows-tests.yml`) only when started for a pull request; pushes start nothing. When a PR is ready to merge, run `powershell -NoProfile -ExecutionPolicy Bypass -File scripts\merge-ready.ps1 -Pr <number> -Comment`. It tests the PR's head merged into its base branch's tip, checks that neither moved, and posts the result line on the PR. Exit 0 means passed, 1 a test failed, 2 could not tell. One run per PR at a time: a second call cancels the first call's run. The line holds only while the PR's base branch and that branch's tip are the ones it names: check both again right before merging (the script's header shows how), then merge with `--match-head-commit` and the head sha from the line.

## Security

- Every change to this repository is reviewed before release; `main` is protected.
- Report a problem to Riven Online Software Services through the ROSS Bridge channel, or to the person who set you up.
