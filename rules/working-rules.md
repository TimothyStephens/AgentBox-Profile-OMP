---
description: The user's hard rules and comment rules; they bind every agent, task subagents included.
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

## Comments and documentation
Documentation and comments are different things.

**Documentation** is the contract of what others call or run: what it does, its inputs,
outputs, errors and side effects, not how. Every public module, class, function, command and
config key has it, in the language's own form (Python docstrings, JSDoc/TSDoc, rustdoc, Go doc
comments, a script's usage header; README/USAGE for what a user runs). Update it in the same
commit as the behaviour; a change that leaves documentation wrong is not done.

**Comments** say why, not what: one clear line at code that is surprising or unclear (an
invariant, an ordering, a security or concurrency constraint, a workaround for a named external
bug, with its link). If a better name or a smaller function would make the code clear, do that
instead. Never write:
- a comment that repeats what the code says, or narrates it ("now we…");
- history ("changed X", "fixed per review", "was Y"): it belongs in the commit message;
- an excuse for a hack. Fix the hack; if that is out of scope, add it to the project's TODO
  list (what is wrong, the right fix) and leave a one-line `TODO:` comment. Don't copy code
  that carries such a marker.

A choice that had alternatives, or that a reader would question ("why not X?"), goes in
docs/decisions.md (date, what, why, what was rejected), with a one-line pointer at the code:
`See docs/decisions.md, "<date>: <title>"`. In the lines you change, delete redundant and stale
comments and fix pointers that no longer resolve. Sweep whole files only when asked.
