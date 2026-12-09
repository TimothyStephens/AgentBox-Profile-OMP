# Decisions

## 2026-12-09: deploy asks before installing a seed that runs code

- What: `./build.sh deploy` installs `seed/mcp.json` (OMP's MCP servers) or `seed/settings.json` (Pi's
  packages, extensions and shell commands) only after showing it at a terminal and getting a yes. With no
  terminal, or on a no, it skips that seed, says so and still succeeds; `status` shows the seed as not live
  yet. The copy is made from inside the `seed/` directory deploy checked, under umask 077, and a copy that
  arrives as a symlink is removed before any chmod.
- Why: `seed/` is gitignored and writable from a session, and `check` scans seeds for credentials only, so a
  session could plant an `mcp.json` that every later session starts. A person now stands between a session's
  write and the host-side install.
- Rejected: refusing code seeds outright (staging host config through `seed/` is legitimate); an environment
  variable that pre-approves them (set once, it would approve whatever a session plants later); committing
  `seed/` so deploy installs only HEAD's seeds (seeds are host-local by choice, see `.gitignore`).

## 2026-12-09: `check` reads a Containerfile heredoc as the builder does, and fails closed

- What: the body of a `RUN`/`COPY`/`ADD` heredoc is appended to its RUN for the RUN rules, and each body line
  is also checked on its own as if it were an instruction; a blank line inside a continuation no longer ends
  the instruction. A `COPY`/`ADD` from the build context fails, as the launcher fails it.
- Why: line-by-line parsing let a heredoc script or a line after a blank continuation run unchecked.
  Checking body lines on their own as well means a marker `check` takes for a heredoc by mistake (quoted
  text, say) cannot hide the instructions after it.
- Rejected: refusing heredocs (the launcher itself suggests `COPY <<EOF`); a full shell parser (the
  standard library has none; the fail-closed reading costs only a false error on a `COPY` heredoc whose
  content starts with an instruction word).

## 2026-11-30: the hard rules reach task subagents; the docs say what is mounted where

- What: `rules/working-rules.md` (`alwaysApply: true`) carries the hard rules of AGENTS.md, which OMP task
  subagents never see (reference/omp/system-prompt-customization.md); `tests/run.sh` fails when the two
  copies differ. README and docs/*.md say that a load directory the live profile lacks gets agentbox's
  empty read-only cover, and that without `models.yml` a session has no providers but the local model
  server (it said "OMP's defaults"). "Don't push unless asked" is for agents; the workflow pushes before
  deploying.
- Why: review of 30 Nov.

## 2026-11-30: `check` holds the Containerfile, plugins.toml, seeds and secret names to the launcher's rules

- What: the rules shared by the three profile repos now live in one block of `tools/check.py`, marked
  `BEGIN/END shared rules`, byte-identical in all three; `tests/run.sh` compares it, `build.sh` (but for
  its settings), the shared deploy cases, the `Containerfile` and the instruction file's shared core
  with the sibling checkout. New or changed rules:
  - Containerfile: exactly one FROM (the launcher refuses more); `FROM ${BASE} AS <name>` and `FROM $BASE`
    are accepted, as the launcher accepts them (the Claude checker refused `AS`); no `ENV`/`ARG PATH`
    (the launcher's image verify refuses a changed PATH); comment lines are dropped inside continuations
    too, as the builders drop them, so a commented-out `sha256sum -c` no longer counts. "Checksum-
    verified" now means: one sha256 digest per distinct URL in the RUN, and `sha256sum -c`/`--check`
    (or `shasum -a 256 -c`) actually run; no download through an ARG/ENV variable holding a URL; no curl or
    wget without a literal URL; no download piped into a shell; no ADD of a URL and no `COPY/ADD --from`
    (another image, unpinned).
  - Refused package-manager installs: `npm install -g`, `npx`/`bunx`/`pnpx`, `yarn global add`,
    `pnpm/bun add -g`, `pip install` (and `python -m pip`), `pipx`/`uv tool`/`uv pip install`,
    `go install`/`go get`, `cargo install`, `gem install`: none of them is covered by a digest here.
    Allowed: `apt-get`/`apt`/`apk`. They verify the distribution's signed index, which the base image
    already trusts, and pinning a Debian version would only make the build fail when the mirror drops it.
  - plugins.toml: the launcher's `_check_unique` (one marketplace is one clone: one source at one ref;
    a `[[repo]]` must not be named like a `[[plugin]]` marketplace).
  - Secret names: built from the launcher's `mounts.MASK_FILES` (`.env`, `.env.*`, `*.env`, `.netrc`,
    `.pgpass`, `*.pem`, `*.key`, `*.p12`, `*.pfx`, `*.jks`) plus `id_*`, matched case-sensitively as the
    launcher's mask is; `.envrc` now passes in all three (it failed in OMP and Pi). The launcher's
    exemptions (`.env.example`, `.env.dev`, ...) are not taken over: a profile has no use for them.
  - Seeds: a credential-like key (`key`, `token`, `secret`, `passw`, `auth` but not `author`, `cookie`)
    is found anywhere on a line, inline JSON and YAML flow mappings included; an empty, `none`/`null`,
    boolean, numeric, nested or `$VAR` value is not a credential, nor is a short word under `auth` (OMP's
    `auth: apiKey` names a method). A symlink in `seed/` is an error. `models.yml` is held to the
    launcher's `build_models` refusals: any `$`, a `!command` value, a credential-like header name (the
    launcher's SECRET_HEADER), a baseUrl with credentials, a query or a fragment.
  - The 150-line warning counts lines with `splitlines()` in all three (OMP and Pi counted one too many).
  - Containerfile: neovim 0.12.6 (0.10.4 lacks Vim's zip.vim/tar.vim path-traversal fixes, CVE-2025-53905
    and CVE-2025-53906), sha256 as GitHub publishes it for the release asset; the Claude file now has the
    same form as the others (`/usr/local`, no symlink under `/opt`).
- Why: review of 30 Nov: several rules passed what the launcher refuses, and "checksum-verified" accepted
  a digest that was never checked.

## 2026-11-30: `deploy` installs exactly this repo's checked, pushed HEAD (review of 30 Nov)

- What: `build.sh` (the same script in the three profile repos) changed:
  - `deploy` runs `check` first and refuses (exit 2) when this repo has uncommitted changes: `check`
    read the working tree while `deploy` shipped HEAD.
  - The first-time clone is made beside the live path, compared with this repo's HEAD, and only then
    moved into place; an unpushed commit or an empty origin used to report success.
  - The fast-forward no longer pulls before comparing: it fetches origin, compares the fetched commit
    with this repo's HEAD ("push this repo first" when origin is behind, "pull into this repo" when it
    is ahead, both leaving the live clone untouched), then `merge --ff-only` to exactly HEAD. Before,
    an origin ahead of this repo moved the live profile to an unchecked commit.
  - Seeds: a symlink in `seed/` is refused rather than followed, nothing is copied over a symlink, and
    each seed installed is named. `seed/` is gitignored and writable from a session, so the `check` in
    front of `deploy` now scans it too, but only for credentials and the launcher's seed rules: it does
    not stop a planted seed that runs code (see "2026-12-09: deploy asks before installing a seed that
    runs code").
  - The live path honours `AB_CONFIG_DIR`, as the launcher does (the per-profile variable still wins).
  - `install` builds when the *live* profile has a `Containerfile` (the file agentbox builds).
  - `agentbox` is tried before `ab` (ApacheBench installs an `ab`), and messages name the binary.
  - `status` exits 1 when the live profile exists but is not deployable.
  - `check.py` runs as `python3 -I -B`, so nothing in the working directory or the environment is
    imported and no bytecode is written.
  - `/run/agentbox` (the sandbox marker) can be pointed elsewhere with `BUILD_SH_SANDBOX_MARKER`, only so
    `tests/run.sh` can test each host guard on its own and drive `deploy`/`install` end to end against
    scratch repositories; `AGENTBOX_SESSION` still refuses on its own.
  - `.gitignore` anchors `/.dev/` and `/seed/` to the repo root.
- Why: verified findings B1-B5 and B7-B10 of the 30 Nov review. The README's workflow and roll-back
  now show `git push` before `./build.sh all`, which deploy needs.

## 2026-11-19: the shared skills come from agentbox-skills, not from copies in `skills/`

- What: the five skills every profile carried as a byte-identical copy (`learn-repo`, `show-me`,
  `ub-mode`, `review-drift`, `mags-manifest-design`) are removed from `skills/` and come from the
  `agentbox-skills` repository (<https://github.com/TimothyStephens/AgentBox-Skills>) instead, declared
  in `plugins.toml` as the marketplace plugin `agentbox@agentbox-skills` pinned at `245ba14b`. That
  repository also brings skills this profile did not have (full-review, handoff, characterization-tests,
  systematic-debugging, verification-before-completion, test-driven-development, skill-creator,
  webapp-testing, differential-review, insecure-defaults, supply-chain-risk-auditor). They are invoked
  as `/skill:<name>` as before (`/skill:agentbox/<name>` on a name clash). The vendored skills' entries
  in `THIRD_PARTY.md` moved to that repository's `THIRD_PARTY.md`.
- Why: one source for skills shared by all agents; Tim, 19 Nov.
- `skills/` stays: it is empty but for `skills/.gitkeep`, and `check` now allows that one file directly
  in `skills/` (a shared rule, with a `shared:` test in all three repos). It is not dropped, though
  agentbox would simply not mount a missing one: the mount is what makes the agent's skill path
  read-only, and without it that path is the project's writable state, where one session could leave a
  skill every later session loads.
- Bumping: commit and push agentbox-skills, `ab profile install <agent> --resolve` for the sha, then
  change `ref` in all three profiles' `plugins.toml` together.

## 2026-11-16: secret names, `status` on a broken plugins.toml, shared test labels checked

- What: the secret-name rule in `tools/check.py` adds `*.key` and any path component named `secrets`
  (the names agentbox masks in a session), anywhere, `.dev/` included. `./build.sh status` exits 1 and
  prints "(plugins.toml does not parse)" when `check.py --list-plugins` fails, instead of listing
  nothing and exiting 0. `tests/run.sh` ends with a case that greps the sibling repo's `run.sh` for
  every `shared:` label in this one (a trailing "(detail)" ignored; skipped with a note when the
  sibling checkout is absent), and the labels were renamed so both repos pass it; no case was dropped.
  Stale text fixed: the README's "102 cases" and the Containerfile's `ab run --no-profile`.
- Why: a `server.key` or `secrets/` passed `check` although a session would mask it; a broken
  plugins.toml made `status` look clean; and "same test names in both repos" was a promise nothing
  checked, which had drifted (review of 16 Nov, item 51).

## 2026-11-16: `check` applies the launcher's plugins.toml and Containerfile rules exactly

- What: in `plugins.toml` an unknown section or an unknown key in any `[[plugin]]`, `[[npm]]` or
  `[[repo]]` entry is an error (it was a warning); a `[[plugin]]` `source` must be GitHub shorthand
  or a plain https URL without credentials or `..` (it was not checked); `extension_dir` accepts
  what `plugins.py _repo` accepts (`.` and nested relative paths) and refuses absolute paths, a
  leading `..` and anything `normpath` would rewrite (it accepted only a single directory name, so
  `.` was refused). In the `Containerfile`, `ARG BASE` and `FROM ${BASE}` match case-sensitively
  (`ARG base` was accepted) and the checksum rule applies to RUN and ADD only (a URL in ENV or
  LABEL failed it).
- Why: the file's own comment promised an ERROR for an unknown key, and a warning does not stop a
  deploy that `ab profile install omp` then refuses; the other four rules drifted from the launcher
  and from the Claude checker, failing what the install accepts or passing what it refuses (review
  of 16 Nov, item 24).

## 2026-11-16: `deploy` fails when the live clone does not reach this repo's HEAD

- What: after `git pull --ff-only`, `build.sh deploy` compares the live clone's HEAD with this
  checkout's and fails (exit 1, "push this repo first") when they differ; `live_is_clean_clone`
  also requires the live HEAD to be an ancestor of this repo's HEAD, so a live clone with its own
  commits is "diverged" for `deploy` as it already was for `status`. The comparison is a function,
  `live_matches_repo LIVE REPO`, and `build.sh` returns early when sourced so `tests/run.sh` can
  call it against scratch repositories (deploy itself is host only).
- Why: the pull fast-forwards from the live clone's `origin`, so with an unpushed commit here it
  succeeded and printed "now at <old sha>" as if the deploy had happened; and a live clone ahead of
  origin was accepted as clean although nothing would ever reconcile it (review of 16 Nov, item 23).

## 2026-11-15: `mags-codedev.yaml` is not a seed any more

- What: dropped from `build.sh` SEEDS, the README and the checker's docstring. The seeds are
  `models.yml`, `config.yml`, `mcp.json`.
- Why: MAGS-CodeDev f48ef34 (4 Nov) removed the `~/.omp/agent/mags-codedev.yaml` config path; a file
  there "is simply ignored". The launcher stopped mounting it the same day (agentbox decisions.md,
  15 Nov). MAGS stays outside agentbox as its own container, Tim's decision.

## 2026-11-13: the MAGS-CodeDev `[[repo]]` entry is gone; MAGS is not an OMP extension at the pinned ref

- What: removed `[[repo]] mags-codedev` (ref d44fea8c, `extension_dir = "mags-codedev-extension"`) from
  `plugins.toml`; the status test names pi-session-stats instead.
- Why: `ab profile install omp` failed on `omp plugin link` with "package.json not found". MAGS-CodeDev
  commit 3d3d8a4c (3 Nov, "chore: drop the OMP extension, keep its manifest-design guide") removed the
  extension; the pinned ref is after it and holds no `package.json` anywhere. MAGS is a standalone Python
  CLI meant to run as its own agentbox agent (its README, "Running under agentbox"). What this profile
  keeps of it is `skills/mags-manifest-design`. The installer is fail-fast, so the dead entry also took the
  marketplace copy down with it and egm did not load in sessions.

## 2026-11-10: `seed/` — keyless config agentbox reads beside the live profile, installed by deploy

- What: a `seed/` directory in the profile repo. `./build.sh deploy` copies each `seed/<name>` to
  `~/.config/agentbox/<agent>/<name>` when no live copy exists, mode 0600, and never overwrites one;
  `./build.sh status` prints a `seeds:` block naming every file agentbox looks for (`SEEDS` in
  `build.sh`: for OMP `models.yml config.yml mcp.json mags-codedev.yaml`, for Claude none) plus
  whatever `seed/` holds, each as `live = seed`, `DIFFERS`, `not live yet`, `live only` or
  `MISSING`. `check` allows `seed/`, requires flat files, and refuses a credential-shaped line
  (`apiKey`, `token`, `secret`, `password`, `authorization` with a real value; `apiKey` in
  `models.yml` with any value, which is agentbox's own rule). `build.sh` is still the same script in
  both repos; its per-profile lines are now the profile name, the live path and `SEEDS`.
- Why: a session on OMP without `~/.config/agentbox/omp/models.yml` runs on defaults and only says
  so in a warning at start; nothing in the profile's own tooling knew the file existed, and a new
  host had to learn it from agentbox's INSTALL.md. The seeds are keyless by agentbox's design, so
  a copy can live in the repo; `deploy` installing a missing one makes a fresh host complete, and
  never overwriting keeps a host-side edit safe. Committing `seed/` is the default so it travels
  with the repo; a `seed/` line in `.gitignore` makes it host-local instead, with `status` still
  reporting it.

## 2026-11-09: PARITY.md dropped; build.sh is the same script in both profile repos

- What: `PARITY.md`, the written parity contract with the sibling profile repo, was deleted from
  `agentbox-profile-claude` and `agentbox-profile-omp`. `build.sh` was ported from the Claude repo
  to the OMP repo verbatim; the two now differ only in the profile name, the live-path variable
  and how they call `tools/check.py`. The OMP `deploy` therefore clones the live profile on first
  run, matches the live clone by `origin` URL rather than root commit, and no longer checks for a
  detached HEAD.
- Why: the Claude repo's latest `build.sh` changes were to be synced to the OMP repo, and the
  parity discussion taken out of the README and `PARITY.md`, since the review that did the sync
  made the repos match. The shared parts are now listed in one paragraph of each README.

## 2026-11-20: pi-lens is dropped

- What: pi-lens 4.4.9 is removed from `plugins.toml` (and from the Pi profile's).
- Why: Tim, 20 Nov. It installs the language servers and linters it runs on demand; agentbox now turns those
  installs off (unpinned npm/pip/gem code) and no image carries the tools, so little of it worked, at about
  290,000 lines and a prompt cost every session. OMP has its own LSP support (`src/lsp`). The `PI_LENS_DISABLE_*`
  variables agentbox sets stay, in case it comes back with pinned tools in an image.

## 2026-11-20: pi-session-stats and pi-content-audit at 7c7ddba and a427f1a

- What: both pins moved to the commits that declare `@oh-my-pi/*` as optional peer dependencies instead of
  dependencies.
- Why: `ab profile install pi` failed on 20 Nov: the installer's `npm install` in the pi-session-stats
  checkout downloaded OMP (151 packages) and was killed for memory (exit 137, reproduced). Neither host
  loads those copies (Pi aliases them, OMP remaps them to its bundled copy), so the install now fetches
  nothing; OMP 18.13.3 was checked loading both extensions from a checkout with no node_modules.
