---
name: start
description: Start a working session in the HandsUp workspace - what's open, what changed in the scheme's shared files, and whether the rules changed. Use when the person says "start", "good morning", "where were we", "what's open", or opens the workspace to work.
---

# HandsUp start

Read `handsup.json` first. If it is missing, say "Run /handsup:setup first" and stop.

1. Read `tasks.md` and the last 15 lines of `log.md`.
2. **Rules check.** For each rules document in `handsup.json`, compare the .docx's LastWriteTime with `sourceModified`. If it changed, re-make its text copy with `${CLAUDE_PLUGIN_ROOT}\scripts\docx-to-text.ps1`, update `sourceModified`, and say which rules changed. If a file is missing, say so. A changed or missing rules file is worth one line, never a stop.
3. **What changed in the shared files.** List up to 15 files in the scheme's library changed in the last 7 days (newest first, leave out `~$` temporary files):
```powershell
Get-ChildItem -LiteralPath "<library>" -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.LastWriteTime -gt (Get-Date).AddDays(-7) -and $_.Name -notlike '~$*' } | Sort-Object LastWriteTime -Descending | Select-Object -First 15 LastWriteTime, FullName
```
4. Report in at most 8 short lines: open tasks, what changed, anything to look at. Then ask what they want to work on.
