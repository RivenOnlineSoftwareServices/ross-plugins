---
name: end
description: Close a working session in the HandsUp workspace - log what was done and update the task list. Use when the person says "end", "wrap up", "done for today", "close out", or "that's all".
---

# HandsUp end

1. Append to `log.md`, one line per thing done this session: `- <yyyy-mm-dd>: <what was done>`. Plain words, no resident's personal details beyond what is needed to find it again (an erf number is fine).
2. Update `tasks.md`: tick off what was finished (`- [x]`), add what is now open (`- [ ] <task> (from <date>)`). Keep it short.
3. **Private wiki.** It is the folder named by `privateWiki` in `handsup.json` (the `Wiki` folder in the workspace if that is missing); if the folder does not exist, skip this and step 4 and say so in one line. Rewrite its `state.md` (open matters, waiting on others, coming up; at most 20 lines). File anything from this session worth keeping that is not filed yet (see "File it" in CLAUDE.md). Add one line per change to its `log.md`. Never put residents' ID numbers, bank details, phone numbers or home e-mail addresses, or passwords or codes, in it, and never delete a page.
4. **Memory.** If the person corrected you, stated a preference or confirmed a way of working this session and it is not saved yet, save it (see "Remember it" in CLAUDE.md).
5. **Shared wiki.** If something worth keeping for the scheme's team came up, propose the exact change in one line and make it only after the person says yes (see "Shared wiki" in CLAUDE.md).
6. Say in two lines what was logged and what is open, plus the shared-wiki proposal if there is one. Nothing else.
