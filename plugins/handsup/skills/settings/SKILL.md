---
name: settings
description: Show or change this person's HandsUp settings - whether the briefing greets them when a chat opens, whether Claude logs finished work by itself, how far back the briefing looks for changed shared files, and the mail scan. Use when the person says "settings", "turn off the morning briefing", "stop greeting me", "don't log automatically", "change my settings", or "turn the mail scan off".
---

# HandsUp settings

Find `handsup.json`: it is in the workspace, `%USERPROFILE%\HandsUp\<short name>\`. If this chat runs in the scheme's library (the library folder, a folder inside it, or the folder directly above it) instead, the workspace is the one whose `library` in its `handsup.json` is that library; if more than one matches, ask which scheme. If it is missing, say "Run /handsup:setup first" and stop.

The settings live in its `"settings"` block. A missing block or a missing setting means the default.

| Setting | Values | Default | What it does |
|---|---|---|---|
| `autoStart` | `"greet"`, `"quiet"`, `"off"` | `"greet"` | greet: when a chat opens, Claude greets them with the briefing (what needs an answer, open tasks, what changed). quiet: Claude has the briefing but only uses it when it bears on what they ask. off: no briefing; they can still type /handsup:start. |
| `autoLog` | `true`, `false` (no quotes) | `true` | true: after finished work Claude adds it to the log, the task list and the private wiki by itself, and is reminded once if it forgets. false: only when they type /handsup:end. |
| `changedFilesDays` | whole number 0 to 30 (no quotes) | 7 | How many days back the briefing lists changed shared files. 0 leaves that list out. |
| mail scan | on or off, hours | as set up | The scheduled task `HandsUp mail scan <short name>` (set up by /handsup:setup step 6); `mailScan` in `handsup.json` is `true` while it is on. |

1. Show the current settings in plain words, one line each (for example "Morning briefing: greets you", "Logging: automatic", "Changed files: last 7 days", "Mail scan: on, weekdays 07:00 to 17:00"). Do not show file or setting names to the person. For the mail scan, call `list_scheduled_tasks`: on if a task titled `HandsUp mail scan <short name>` exists and is enabled, off if it exists and is paused, "not set up" if it does not exist.
2. If they already said what to change, do that; otherwise ask in one pop-up (AskUserQuestion) which to change, with the current value marked and plain labels (for example "Greet me with a summary", "Have it ready but stay quiet", "Nothing, I will ask").
3. Before changing anything in `handsup.json`, copy it to `handsup.json.bak`. Then change only the value asked for with the Edit tool (not a whole-file rewrite, so no other field or path is touched): if the `"settings"` block is missing, add it with all three defaults and the changed value; if a setting is missing inside it, add just that one. Values outside the table are refused with one line saying what is allowed; never write a guessed value. Afterwards read the file back and check it still parses as JSON; if not, restore `handsup.json.bak` and say so.
4. Mail scan, turning it off or on or changing its hours, is done on that scheduled task: get its exact `taskId` from `list_scheduled_tasks`, then `update_scheduled_task` with `enabled` false (off), `enabled` true (on), or `cronExpression` (hours, 5-field local time, weekdays only unless they ask otherwise, for example `0 8-16 * * 1-5`). **Never delete the task** (never use `delete_scheduled_task`): off means paused. Change `mailScan` in `handsup.json` to match, as in step 3 (`false` when paused, `true` when on). If the task does not exist, do not create one here: tell them to run /handsup:setup, which offers the mail scan again. If the scheduled-tasks tool is not in this chat, change nothing about the mail scan and say Riaan will change it. Never use Gmail or any personal mailbox for anything here.
5. Say in one line what changed and when it applies: the briefing settings (greeting, changed files) from the next chat they open; the reminder to log straight away, and Claude itself follows a new logging choice from the next chat; the mail scan from its next hour.
