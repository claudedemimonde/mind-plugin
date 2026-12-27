---
name: finish-prd
description: Use when a PRD in the Mind must become ready for approval. Triggers - "/finish-prd <KEY>-NNNN", "fix this PRD", "finish this PRD", "get <KEY>-NNNN ready for approval", "what is missing in <KEY>-NNNN", "why can't I approve this PRD". Lists every gap that stops approval or sign-off, says who can close it, and closes them with the person. The same as /pitch finish.
argument-hint: "<KEY>-NNNN [--dry-run]"
---

# /finish-prd: make a PRD ready for approval

This is another name for `/pitch finish`. The steps live in one place, so that the two never differ.

1. Read `../pitch/SKILL.md`, next to this skill's folder. When you cannot find it, load the `pitch` skill of the Mind plugin.
2. Do its "Step 0: Profile", obey its "Rules", then do its "Finish" section with the key and flags given here. Skip the phases for a new pitch, unless "Finish" sends you to one.
3. With no key, ask which PRD (`list_specs`).

People approve. Never approve, accept, resolve or sign off anything in the Mind.
