# ROSS plugins for Claude Code

Plugins from Riven Online Software Services (ROSS). This repository holds **setup steps and skills only**. No client's data, look, rules or documents live here: each plugin works from files on the user's own laptop, or from a signed-in ROSS connector.

## handsup

A workspace for people who run a community scheme (estate managers, building managers). In Claude Code it:

- **`/handsup:setup`** builds a Claude Code Project folder over the scheme's synced SharePoint library. It finds the letterhead and the rules in force (the person confirms them) and writes the workspace's `CLAUDE.md`, log and task list. It is safe to run again.
- **`/handsup:letter`** drafts a letter, notice or warning on the scheme's own letterhead (Word and PDF), quoting the scheme's rules word for word with the clause number. The person checks and sends it; Claude never sends.
- **`/handsup:start`** and **`/handsup:end`** open and close a working session: open tasks, recently changed shared files, rules changes, and a dated log.

Needs: Windows, the Claude desktop app with a paid plan, and OneDrive syncing the scheme's SharePoint library. PDFs need Microsoft Word on the laptop; without it you get the Word file and save it as PDF yourself.

If Windows blocks the plugin's scripts, Claude shows you the exact message. The plugin runs its scripts with a one-run bypass of the PowerShell execution policy and never changes your system settings; if your organisation blocks scripts entirely, ask your IT person.

### Install

In Claude Code:

```
/plugin marketplace add RivenOnlineSoftwareServices/ross-plugins
/plugin install handsup@ross
```

Then say "set up HandsUp".

## Security

- Every change to this repository is reviewed before release; `main` is protected.
- Report a problem to Riven Online Software Services through the ROSS Bridge channel, or to the person who set you up.
