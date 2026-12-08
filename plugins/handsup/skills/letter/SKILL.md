---
name: letter
description: Draft a letter, notice or warning on the scheme's own letterhead, citing the scheme's rules word for word, as a Word file and a PDF. Use when the person asks for "a letter", "a warning letter", "a notice", "put this on the letterhead", "write to the owner of erf ...", or anything similar in their HandsUp workspace.
---

# HandsUp letter

Read `handsup.json` in the workspace first. If it is missing, say "Run /handsup:setup first" and stop.

## 1. What the letter is
From the request, or with one short pop-up if something essential is missing:
- kind (warning, notice, request, general letter),
- who it is to (owner or tenant, erf or unit, or "the residents"),
- the facts (what, when, where),
- what they must do and by when, and the next step if they don't.

Do not ask for anything you can already see in the request.

## 2. Find the rule (warnings and notices)
1. Search the text copies: `Grep` in `rules\*.md` for the topic's words (for example noise, music, pets, parking, speed, building, refuse).
2. Confirm the clause number and the exact wording in the document's PDF (Read the PDF pages around it). The text copy can lose clause numbers; the PDF has them.
3. Quote the clause **word for word**, with the document title, version and clause number, for example: *Residents Handbook & Conduct Rules, ver 2.0, clause 7.3.*
4. If no clause fits, say so plainly and draft without a rule section, or ask whether to go ahead. Never invent, combine or soften a rule.
5. Fines: if the rules point to a fines schedule, mention that it applies, but never state an amount unless it is in a document in the scheme's files that the person confirms is current.

## 3. Write the content file
Save `letters\<yyyy-mm-dd>-<short-topic>.txt` (UTF-8) in this format, one paragraph per line:
```
label: <small line above the title, e.g. Notice of rule breach>
title: <title>
<date, e.g. 8 December 2026>
<recipient line>
# <section heading>
<body text; **bold** allowed>
> <rule clause, word for word>
- <bullet>
## <sub-heading>
<sign-off: name, role>
```
Keep it short, firm and polite: what happened, the rule, what is needed, by when, what happens next.

## 4. Make the letter
```powershell
& "${CLAUDE_PLUGIN_ROOT}\scripts\new-letter.ps1" -Template "<letterhead from handsup.json>" -Content "<the .txt>" -Out "<workspace>\letters\<same name>.docx" -Pdf
```
If the name exists, add `-2`, `-3`, and so on. The script never overwrites.

## 5. Hand it over
Show the paths of the .docx and the PDF and a three-line summary (to whom, which rule, what is asked). Remind the person once, briefly, to check it before sending. You never send it.
Add a line to `log.md`: `- <date>: letter <file name> (<kind>, <topic>).`
