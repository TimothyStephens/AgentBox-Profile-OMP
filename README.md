# agentbox-profile-omp

An OMP (Oh My Pi) profile for agentbox (`ab`), a rootless-podman sandbox
launcher.

**This repository is the source.** The profile agentbox actually reads is a git
clone of it at `~/.config/agentbox/omp/profile`. Nothing in this repo writes to
that clone except `./build.sh deploy`, run on the host.

## Layout

| Path | Mounted at | What it is |
| --- | --- | --- |
| `AGENTS.md` | folded into the session instructions | Standing rules for every session |
| `skills/` | `~/.omp/agent/skills` (read-only) | Agent Skills only this profile has — [format](docs/skills.md). Empty but for `.gitkeep`: shared skills come from the `agentbox-skills` plugin |
| `rules/` | `~/.omp/agent/rules` (read-only) | Rulebook / always-apply / TTSR rules — [format](docs/rules.md). `working-rules.md` carries the hard rules to task subagents, which never see `AGENTS.md` |
| `prompts/` | `~/.omp/agent/prompts` (read-only) | Prompt templates — [format](docs/prompts.md); ships empty |
| `agents/` | `~/.omp/agent/agents` (read-only) | Task-agent definitions — [format](docs/agents.md) |
| `commands/` | `~/.omp/agent/commands` (read-only) | File-based slash commands — [format](docs/commands.md) |
| `plugins.toml` | — | Plugins agentbox installs, pinned to commit shas |
| `Containerfile` | — | Optional user image layer (neovim 0.12.6) |
| `build.sh`, `tools/`, `tests/` | — | Build machinery; never shipped into a session |
| `THIRD_PARTY.md` | — | Provenance for everything vendored |
| `docs/` | — | Format reference for each load directory, one file per directory, plus `decisions.md` and `TODO.md` |
| `reference/omp/` | — | OMP's own format docs, the spec this repo cites |
| `seed/` | copied to `~/.config/agentbox/omp/` | Keyless copies of what agentbox reads from there: `models.yml`, `config.yml`, `mcp.json`. `deploy` installs a missing one and never overwrites; `status` reports each |

Those five directories are mounted read-only into **every OMP session in every
project**; one the live profile lacks (git keeps no empty directory, so `prompts/`,
`agents/` and `commands/` today) gets an empty read-only cover from agentbox instead,
so no session can leave something there for the next. `ab session start --no-profile` skips all of it, plugins and the image layer
included.

agentbox reads OMP's own settings from `~/.config/agentbox/omp/`, beside the
live profile, not from the profile: `models.yml` (the keyless model seed, from
which each session's `models.yml` is generated for the providers that have a key
file), `config.yml` and `mcp.json`. Without `models.yml` a session gets no model
providers at all but the local model server (when `model_host` is set in
agentbox.toml), and agentbox says so at start; without `config.yml` or `mcp.json`
OMP runs on its own defaults for those. `seed/` in this repo is where a keyless copy
of each lives: `./build.sh deploy` installs any whose live copy is missing (and
never overwrites one that exists), `./build.sh status` reports each file as
live = seed, differing, not live yet, live only, or MISSING, and `check` refuses
a credential in any of them (`apiKey` in `models.yml` outright, as agentbox
does). Keys go through `ab keys set <provider>`, never into a seed. In this repo `seed/` is
**gitignored**: the live files are personal config and stay on the host, where
`status` reports them as "live only". A `seed/` you create locally still feeds
`deploy`; it just never gets committed.

Auto-learn writes only to `~/.omp/agent/managed-skills`, which agentbox makes
per-session and drains to a review inbox at teardown. Nothing here may depend
on it.

This repo has two siblings, `agentbox-profile-claude` (Claude Code) and
`agentbox-profile-pi` (Pi). `build.sh`, the `Containerfile`, the shared core block
of `AGENTS.md`, the shared `check` rules and the shared deploy cases of
`tests/run.sh` are kept the same in all three; `tests/run.sh` compares them, and
its `shared:` case labels, with the Claude checkout. `omp:` cases are this harness
only. Change a shared part here and make the same change there.

## The loop

### 1. Edit

Add or change a skill, rule, agent or command. `docs/<directory>.md` is the
format reference for each one and links to the vendored OMP doc that is the
spec. The documentation cannot live inside the directory it documents: those
are mounted onto discovery paths, so OMP loads whatever is in them — a
`commands/README.md` becomes a `/README` command in every session.

### 2. Check

```sh
./build.sh check
```

Offline, no dependencies, no network, no `ab`. Prints every problem as
`path: problem` (warnings as `path: warning: problem`) and exits 1 if there is
at least one error. What it enforces is listed in
[`tools/check.py`](tools/check.py); every rule has a test.

```sh
./tests/run.sh      # every rule, the warnings, the host-only refusals
```

Run both. A green `check` with a red `tests/run.sh` means the checker itself
changed behaviour.

### 3. Commit

One commit per green step, with a message that says what now works. An agent
does not push unless asked; you push before deploying, because `deploy` installs
only a commit that origin has and this repo is at.

### 4. Deploy

On the host, not in a sandbox:

```sh
./build.sh status    # live profile commit vs this repo's HEAD, plugin pins, ab
./build.sh deploy    # check, then clone or fast-forward ~/.config/agentbox/omp/profile to HEAD
./build.sh install   # agentbox profile install omp, + agentbox image build omp
./build.sh all       # deploy (with its check), install; stops at the first failure
```

`deploy` and `install` are **host only**. They refuse with exit 2 when
`AGENTBOX_SESSION` is set or `/run/agentbox` exists, so an agent inside a
sandbox cannot reach the live profile.

`deploy` runs `check` first, and refuses with exit 2 when this repo has uncommitted changes:
`check` reads the working tree but `deploy` ships HEAD. The live profile is
`${AB_CONFIG_DIR:-~/.config/agentbox}/omp/profile` (`AGENTBOX_OMP_PROFILE` overrides it).
If it does not exist (or is empty), it is a first-time setup: `deploy` clones this repo's `origin`
(or this checkout, if it has no origin) beside it, checks that the clone is at this repo's HEAD,
and only then moves it into place, so an unpushed commit or an empty origin leaves no live profile.
After that it only fast-forwards: it fetches the live clone's `origin`, compares the fetched commit
with this repo's HEAD, and moves the live clone (`merge --ff-only`) to exactly that commit. When
origin is behind it says "push this repo first"; when origin is ahead, "pull into this repo"; the
live profile is left untouched in both cases. If the live directory exists but is not a clean clone
of this repo with the same `origin`, or has commits this repo lacks (diverged), it refuses with
exit 2 and prints the one-time migration: move it aside to `profile.pre-repo`, then `git clone`
this repo in its place. A missing seed is installed from `seed/` (never over an existing one, never
through a symlink) and each one installed is named. A seed that makes sessions run a program
(`mcp.json`, Pi's `settings.json`) is shown first and installed only on a yes typed at a terminal;
without one, deploy skips it and says how to copy it by hand. Deploy's exit status is 1 when origin
and this repo differ (it names the branch it compared with) and 2 when it refuses outright (inside a
sandbox, uncommitted changes, a live profile that is not a clean clone).

`install` runs `agentbox profile install omp`, then `agentbox image build omp` if the
*live* profile has a `Containerfile` (that is the file agentbox builds). It looks for `agentbox`
first and falls back to `ab` (ApacheBench also installs an `ab`), and exits 3 if neither is on
PATH or the one found lacks those commands, which it decides by running each with `--help`.

### 5. Run clean

```sh
ab session start --no-profile     # none of this repo, no plugins, no image layer
```

Use it to tell "the profile broke it" apart from "the project broke it".

### 6. Roll back

```sh
git revert <bad commit>     # or: git revert --no-commit <range> && git commit
./build.sh check
git push
./build.sh all              # on the host
```

Roll *forward* with a revert commit rather than resetting history: `deploy`
fast-forwards only and refuses a rewritten branch. If you do need to rewind, do it
in this repo, then move the live clone aside and re-clone using the migration
`deploy` prints.

## Working in this repo from a sandbox

`check` and `tests/run.sh` are the whole inner loop; both work offline inside
agentbox. `deploy` and `install` do not and will refuse.

`check` rejects any unexpected top-level entry, with one exception: `.dev/`,
which is gitignored and holds EGM's artifacts (`.dev/docs`, see `AGENTS.md`)
and show-me's HTML files (`.dev/show-me`). A run that produced artifacts still
passes, and `.dev/` is skipped by the symlink and size rules because it is
never deployed. The secret-name rules (the names agentbox masks: `.env`, `.env.*`, `*.env`, `.netrc`, `.pgpass`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`; and `id_*`, a `secrets/` directory) still apply inside it, so don't park anything sensitive
there.
