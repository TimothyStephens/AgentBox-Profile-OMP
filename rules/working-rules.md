---
description: The user's hard rules; they bind every agent, task subagents included.
alwaysApply: true
---

## Hard rules
- Never read .env files, secrets, credentials or live data. Keys only via 0600 files.
- Never revert, stage or commit changes you didn't make; report them.
- If a guard or the sandbox blocks you, don't find another way to do the same thing. Tell me
  what you wanted and why.
- If an instruction depends on a check you can't run, ask me before going ahead.
- Run the tests yourself and read the output; don't hand me commands to copy.
- A run with any excused error category is not green. Say "unverified" and name what didn't run.
- Commit after each green step, with a message that says what now works.
- Record deviations from a project's design doc in docs/decisions.md (date, what, why).
