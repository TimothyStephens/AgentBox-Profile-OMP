#!/usr/bin/env bash
#
# Tests for tools/check.py, build.sh (check, status, deploy, install, seeds, host guards) and
# rules/working-rules.md against AGENTS.md. Offline; writes only inside temporary directories.
#
#   ./tests/run.sh
#
# Each case builds a known-good profile fixture in a temp directory, applies one
# mutation, and asserts that check passes with no output, fails with a specific
# message, or warns with a specific message.
#
# Every rule shared with agentbox-profile-claude has a pass case and a fail
# case here, under the same name as in that repo. So:
#
#   shared: ...   a rule both profile repos enforce. Same name in both.
#   omp:    ...   a rule this harness forces. Has no sibling.
#
# Exits 0 only if every case passes.
#
set -uo pipefail

TESTS_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname -- "$TESTS_DIR")"
CHECK="$REPO_DIR/tools/check.py"
BUILD="$REPO_DIR/build.sh"
SIBLING="$REPO_DIR/../agentbox-profile-claude/tests/run.sh"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

PASSED=0
FAILED=0

pass() {
	PASSED=$((PASSED + 1))
	printf 'ok    %s\n' "$1"
}

fail() {
	FAILED=$((FAILED + 1))
	printf 'FAIL  %s\n' "$1"
	printf '%s\n' "$2" | sed 's/^/        /'
}

# --- the known-good fixture -------------------------------------------------

make_good() {
	local fx="$1"
	mkdir -p "$fx"/skills/good-skill "$fx"/rules "$fx"/prompts "$fx"/agents \
		"$fx"/commands "$fx"/tools "$fx"/tests "$fx"/docs

	# The load directories' documentation lives here, never inside them.
	for dir in skills rules prompts agents commands; do
		printf '# %s\n' "$dir" >"$fx/docs/$dir.md"
	done

	printf '# Working rules\n\nShort enough.\n' >"$fx/AGENTS.md"
	printf '# profile\n' >"$fx/README.md"
	printf '# third party\n' >"$fx/THIRD_PARTY.md"
	printf '#!/usr/bin/env bash\ntrue\n' >"$fx/build.sh"
	chmod +x "$fx/build.sh"
	printf '# placeholder\n' >"$fx/tools/check.py"
	printf '# placeholder\n' >"$fx/tests/run.sh"

	cat >"$fx/plugins.toml" <<'TOML'
[[plugin]]
id = "egm@egm"
marketplace = "egm"
source = "google/elephant-goldfish-model"
ref = "464db031e7dd1b9a79803ac8ea45f55c7c20c5bc"
TOML

	cat >"$fx/Containerfile" <<'DOCKER'
ARG BASE
FROM ${BASE}
RUN set -eux; \
    url='https://example.invalid/thing.tar.gz'; \
    sha256='0000000000000000000000000000000000000000000000000000000000000000'; \
    curl -fsSL -o /tmp/thing "$url"; \
    printf '%s  %s\n' "$sha256" /tmp/thing | sha256sum -c -
ENV EDITOR=nvim
ENV VISUAL=nvim
DOCKER

	cat >"$fx/skills/good-skill/SKILL.md" <<'MD'
---
name: good-skill
description: Use when the fixture needs a discoverable skill.
---

Body.
MD

	cat >"$fx/rules/example.md" <<'MD'
---
description: An addressable rulebook rule.
---

Body.
MD

	cat >"$fx/agents/example.md" <<'MD'
---
name: example
description: A valid task agent definition.
---

Body.
MD

	cat >"$fx/commands/example.md" <<'MD'
---
description: A valid slash command.
---

Body with $ARGUMENTS.
MD

	cat >"$fx/prompts/example.md" <<'MD'
---
description: A prompt template.
---

Body.
MD
}

# --- the harness ------------------------------------------------------------

CASE_NUMBER=0

# run_case <label> <ok|fail|warn> <expected substring> <mutation shell code>
run_case() {
	local label="$1" mode="$2" expected="$3" mutation="$4"
	CASE_NUMBER=$((CASE_NUMBER + 1))
	local fx="$WORK/case-$CASE_NUMBER"
	make_good "$fx"
	if ! (cd "$fx" && eval "$mutation") >/dev/null 2>&1; then
		fail "$label" "the mutation itself failed: $mutation"
		return
	fi

	local out rc
	out="$(python3 "$CHECK" --root "$fx" 2>&1)"
	rc=$?

	case "$mode" in
	ok)
		if [[ $rc -eq 0 && -z "$out" ]]; then
			pass "$label"
		else
			fail "$label" "expected exit 0 and no output, got exit $rc:
$out"
		fi
		;;
	fail)
		if [[ $rc -eq 1 ]] && grep -qF -- "$expected" <<<"$out"; then
			pass "$label"
		elif [[ $rc -ne 1 ]]; then
			fail "$label" "expected exit 1, got exit $rc:
$out"
		else
			fail "$label" "exit 1 but no message matching: $expected
$out"
		fi
		;;
	warn)
		if [[ $rc -eq 0 ]] && grep -qF -- "$expected" <<<"$out"; then
			pass "$label"
		elif [[ $rc -ne 0 ]]; then
			fail "$label" "expected exit 0 (warning only), got exit $rc:
$out"
		else
			fail "$label" "exit 0 but no warning matching: $expected
$out"
		fi
		;;
	esac
}

# ===========================================================================
# shared rules. Same names in agentbox-profile-claude.
# ===========================================================================

# --- only the documented top-level entries ---------------------------------

run_case "shared: only documented top-level entries — pass" ok "" "true"

run_case "shared: only documented top-level entries — fail" fail \
	"notes.md: unexpected top-level entry" \
	"printf 'x\n' > notes.md"

# --- the instruction file ---------------------------------------------------
# The filename is an allowed difference: AGENTS.md here, CLAUDE.md in the
# sibling. The rule is the same.

run_case "shared: instruction file present — pass" ok "" \
	"printf '# Working rules\n\nRules.\n' > AGENTS.md"

run_case "shared: instruction file present — fail" fail \
	"AGENTS.md: missing" \
	"rm AGENTS.md"

run_case "shared: instruction file under 150 lines — pass" ok "" \
	"seq 140 > AGENTS.md"

run_case "shared: instruction file under 150 lines — fail" warn \
	"lines, over 150" \
	"seq 200 > AGENTS.md"

# --- skills one level deep -------------------------------------------------

run_case "shared: skills one level deep — pass" ok "" \
	"mkdir -p skills/second-skill && printf -- '---\nname: second-skill\ndescription: A second skill beside the first.\n---\n\nBody.\n' > skills/second-skill/SKILL.md"

run_case "shared: skills one level deep — fail" fail \
	"nested skill directory" \
	"mkdir -p skills/good-skill/inner && cp skills/good-skill/SKILL.md skills/good-skill/inner/SKILL.md"

run_case "shared: skill directory holds SKILL.md — pass" ok "" \
	"printf 'Supporting asset.\n' > skills/good-skill/reference.md"

run_case "shared: skill directory holds SKILL.md — fail" fail \
	"skills/good-skill/SKILL.md: missing" \
	"rm skills/good-skill/SKILL.md"

run_case "shared: no loose files in skills/ — pass" ok "" \
	"printf 'x\n' > skills/good-skill/notes.txt"

run_case "shared: no loose files in skills/ — fail" fail \
	"unexpected file in skills/" \
	"printf 'x\n' > skills/stray.md"

# The shared skills come from the agentbox-skills plugin, so skills/ may hold no skill at all. It still
# exists (agentbox mounts it read-only over the skill path), kept in git by a .gitkeep and nothing else.
run_case "shared: empty skills/ kept by .gitkeep — pass" ok "" \
	"rm -rf skills/* && : > skills/.gitkeep"

run_case "shared: empty skills/ kept by .gitkeep — fail (any other file)" fail \
	"skills/.keep: unexpected file in skills/" \
	"rm -rf skills/* && : > skills/.keep"

# --- load directories hold only loadable items -----------------------------
# agentbox mounts these directories onto discovery paths, so documentation in
# one is loaded as content: a commands/README.md becomes a /README command.

run_case "shared: load directories hold only loadable items — pass" ok "" \
	"printf '# skills\n' > docs/skills.md && printf '# more\n' > docs/notes.md"

run_case "shared: README in skills/ — fail" fail \
	"skills/README.md: load directories hold only loadable items" \
	"printf '# skills\n' > skills/README.md"

run_case "shared: README in agents/ — fail" fail \
	"agents/README.md: load directories hold only loadable items" \
	"printf '# agents\n' > agents/README.md"

run_case "shared: README in commands/ — fail" fail \
	"commands/README.md: load directories hold only loadable items" \
	"printf '# commands\n' > commands/README.md"

run_case "shared: README inside a skill directory — fail" fail \
	"skills/good-skill/README.md: load directories hold only loadable items" \
	"printf '# the skill\n' > skills/good-skill/README.md"

run_case "shared: nested README in a load directory — fail" fail \
	"commands/x/README.md: load directories hold only loadable items" \
	"mkdir commands/x && printf '# commands\n' > commands/x/README.md"

run_case "shared: lowercase readme in skills/ — fail" fail \
	"skills/readme.md: load directories hold only loadable items" \
	"printf '# skills\n' > skills/readme.md"

run_case "shared: lowercase readme in agents/ — fail" fail \
	"agents/readme.md: load directories hold only loadable items" \
	"printf '# agents\n' > agents/readme.md"

run_case "shared: lowercase readme in commands/ — fail" fail \
	"commands/readme.md: load directories hold only loadable items" \
	"printf '# commands\n' > commands/readme.md"

run_case "shared: load directories other than skills/ are optional — pass" ok "" \
	"rm -rf rules prompts agents commands"

run_case "shared: load directories other than skills/ are optional — fail" fail \
	"skills: missing" \
	"rm -rf skills"

run_case "shared: non-loadable file in a load directory — pass" ok "" \
	"printf -- '---\ndescription: A second command.\n---\n\nBody.\n' > commands/second.md"

run_case "shared: non-loadable file in a load directory — fail" fail \
	"agents/notes.txt: unexpected file in agents/" \
	"printf 'x\n' > agents/notes.txt"

# --- skill name == dir name ------------------------------------------------

run_case "shared: skill name == dir name — pass" ok "" \
	"mv skills/good-skill skills/renamed-skill && sed -i 's/^name: .*/name: renamed-skill/' skills/renamed-skill/SKILL.md"

run_case "shared: skill name == dir name — fail" fail \
	"frontmatter 'name' is 'other-name' but the directory is 'good-skill'" \
	"sed -i 's/^name: .*/name: other-name/' skills/good-skill/SKILL.md"

# --- skill name pattern ----------------------------------------------------

run_case "shared: skill name pattern — pass" ok "" \
	"mv skills/good-skill skills/a9-b-c && sed -i 's/^name: .*/name: a9-b-c/' skills/a9-b-c/SKILL.md"

run_case "shared: skill name pattern — fail" fail \
	"invalid skill directory name" \
	"mv skills/good-skill skills/Bad_Name && sed -i 's/^name: .*/name: Bad_Name/' skills/Bad_Name/SKILL.md"

# --- documented frontmatter keys pass, unknown keys warn -------------------
# The key set itself is an allowed difference; that documented keys pass and
# unknown keys warn is shared.

run_case "shared: documented frontmatter keys — pass" ok "" \
	"printf -- '---\nname: good-skill\ndescription: Uses every documented key.\nlicense: MIT\nallowed-tools: Read, Bash\nmodel: claude-opus-5\ndisable-model-invocation: true\nhide: true\nglobs: [\"*.ts\"]\nalwaysApply: false\nenabled: true\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "shared: unknown frontmatter key warns — fail" warn \
	"unknown frontmatter key 'descriptionn'" \
	"printf -- '---\nname: good-skill\ndescription: A valid skill.\ndescriptionn: typo\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "shared: skill frontmatter required keys — pass" ok "" \
	"printf -- '---\nname: good-skill\ndescription: Has both required keys.\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "shared: skill frontmatter required keys — fail" fail \
	"missing required key 'description'" \
	"printf -- '---\nname: good-skill\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "shared: skill frontmatter present — fail" fail \
	"no frontmatter (a '---' delimited block is required)" \
	"printf '# no frontmatter\n' > skills/good-skill/SKILL.md"

run_case "shared: frontmatter parses — pass" ok "" \
	"printf -- '---\nname: good-skill\ndescription: >\n  A folded block scalar.\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "shared: frontmatter parses — fail" fail \
	"the frontmatter is never closed" \
	"printf -- '---\nname: good-skill\ndescription: Unclosed.\n\nBody.\n' > skills/good-skill/SKILL.md"

# --- no symlinks in tracked paths ------------------------------------------

run_case "shared: no symlinks in tracked paths — pass" ok "" \
	"cp AGENTS.md skills/good-skill/ref.md"

run_case "shared: no symlinks in tracked paths — fail" fail \
	"skills/good-skill/ref.md: symlink" \
	"ln -s ../../AGENTS.md skills/good-skill/ref.md"

# --- no files over 1 MB in tracked paths -----------------------------------

run_case "shared: no files over 1 MB in tracked paths — pass" ok "" \
	"dd if=/dev/zero of=tools/at-limit.bin bs=1024 count=1024"

run_case "shared: no files over 1 MB in tracked paths — fail" fail \
	"over the 1048576-byte limit" \
	"dd if=/dev/zero of=tools/big.bin bs=1024 count=1100"

# --- secret-shaped names are errors anywhere, .dev/ included ---------------

run_case "shared: .env* is an error anywhere — pass" ok "" \
	"printf 'x\n' > tools/envrc && printf 'x\n' > tools/dotenv.md && printf 'x\n' > tools/.envrc"

run_case "shared: .env* is an error anywhere — fail" fail \
	"name matches '.env" \
	"touch tools/.env.local"

run_case "shared: .env* is an error in .dev — fail" fail \
	".dev/docs/.env: name matches '.env'" \
	"mkdir -p .dev/docs && touch .dev/docs/.env"

run_case "shared: *.pem is an error anywhere — pass" ok "" \
	"printf 'x\n' > tools/pem-notes.md"

run_case "shared: *.pem is an error anywhere — fail" fail \
	"name matches '*.pem'" \
	"touch tools/cert.pem"

run_case "shared: *.pem is an error in .dev — fail" fail \
	".dev/key.pem: name matches '*.pem'" \
	"mkdir -p .dev && touch .dev/key.pem"

run_case "shared: id_* is an error anywhere — pass" ok "" \
	"printf 'x\n' > tools/identity.md"

run_case "shared: id_* is an error anywhere — fail" fail \
	"name matches 'id_*'" \
	"touch tools/id_rsa"

run_case "shared: id_* is an error in .dev — fail" fail \
	".dev/id_ed25519: name matches 'id_*'" \
	"mkdir -p .dev && touch .dev/id_ed25519"

run_case "shared: *.key is an error anywhere — pass" ok "" \
	"printf 'x\n' > tools/keyring.md"

run_case "shared: *.key is an error anywhere — fail" fail \
	"name matches '*.key'" \
	"touch tools/server.key"

run_case "shared: *.key is an error in .dev — fail" fail \
	".dev/server.key: name matches '*.key'" \
	"mkdir -p .dev && touch .dev/server.key"

# A path component named secrets is masked whole by agentbox; a name that only contains it is fine.
run_case "shared: secrets/ is an error anywhere — pass" ok "" \
	"mkdir -p tools/my-secrets && printf 'x\n' > tools/my-secrets/notes.md"

run_case "shared: secrets/ is an error anywhere — fail" fail \
	"tools/secrets: a directory named secrets/" \
	"mkdir -p tools/secrets && printf 'x\n' > tools/secrets/notes.md"

run_case "shared: secrets/ is an error in .dev — fail" fail \
	".dev/secrets: a directory named secrets/" \
	"mkdir -p .dev/secrets"

# --- .dev/ is otherwise skipped --------------------------------------------

run_case "shared: .dev/ is otherwise skipped — pass" ok "" \
	"mkdir -p .dev/docs .dev/show-me && printf 'x\n' > .dev/docs/note.md && dd if=/dev/zero of=.dev/big.bin bs=1024 count=4096 && ln -s ../AGENTS.md .dev/link.md"

run_case "shared: .dev/ is otherwise skipped — fail" fail \
	"dev-notes: unexpected top-level entry" \
	"mkdir dev-notes && printf 'x\n' > dev-notes/note.md"

# --- plugins.toml format ---------------------------------------------------

run_case "shared: plugins.toml format — pass" ok "" \
	"printf '[[plugin]]\nid = \"egm@egm\"\nmarketplace = \"egm\"\nsource = \"google/elephant-goldfish-model\"\nref = \"464db031e7dd1b9a79803ac8ea45f55c7c20c5bc\"\n' > plugins.toml"

run_case "shared: plugins.toml format — fail" fail \
	"does not parse as TOML" \
	"printf 'this is not toml =\n' > plugins.toml"

run_case "shared: plugins.toml present — fail" fail \
	"plugins.toml: missing" \
	"rm plugins.toml"

run_case "shared: plugin ref is a pinned sha — pass" ok "" \
	"sed -i 's/^ref = .*/ref = \"0123456789abcdef0123456789abcdef01234567\"/' plugins.toml"

run_case "shared: plugin ref is a pinned sha — fail" fail \
	"must be a 40-character lowercase commit sha" \
	"sed -i 's/^ref = .*/ref = \"main\"/' plugins.toml"

run_case "shared: plugin id is name@marketplace — fail" fail \
	"id must be '<name>@<marketplace>'" \
	"sed -i 's/^id = .*/id = \"egm\"/' plugins.toml"

run_case "shared: plugin id is unique — fail" fail \
	"duplicate id" \
	"cat plugins.toml plugins.toml > p.tmp && mv p.tmp plugins.toml"

run_case "shared: plugin id matches its marketplace — fail" fail \
	"but the id says 'egm'" \
	"sed -i 's/^marketplace = .*/marketplace = \"other\"/' plugins.toml"

run_case "shared: plugin name charset — fail" fail \
	"invalid plugin name 'bad_name'" \
	"sed -i 's/^id = .*/id = \"bad_name@egm\"/' plugins.toml"

run_case "shared: plugin keys required — fail" fail \
	"missing required key 'source'" \
	"sed -i '/^source = /d' plugins.toml"

# Unknown keys and sections are errors, as for the launcher (plugins.py _check_keys, parse): a typo'd key
# is an entry with a value missing, and a misspelt section is a set of entries nothing installs.
run_case "shared: plugin keys known — fail" fail \
	"plugin 'egm@egm': unknown key 'name' (allowed: id, marketplace, source, ref)" \
	"printf 'name = \"egm@egm\"\n' >> plugins.toml"

run_case "shared: plugins.toml unknown section — fail" fail \
	"unknown section [[plugins]]" \
	"sed -i 's/^\[\[plugin\]\]/[[plugins]]/' plugins.toml"

# source: GitHub shorthand or a plain https URL, never a local path or a URL with credentials (the
# launcher's SHORTHAND and _check_https rules).
run_case "shared: plugin source is shorthand or https — pass" ok "" \
	"sed -i 's|^source = .*|source = \"https://github.com/google/elephant-goldfish-model.git\"|' plugins.toml"

run_case "shared: plugin source is shorthand or https — fail" fail \
	"source '/tmp/egm' is neither GitHub shorthand" \
	"sed -i 's|^source = .*|source = \"/tmp/egm\"|' plugins.toml"

run_case "shared: plugin source is shorthand or https — fail (credentials)" fail \
	"carries credentials" \
	"sed -i 's|^source = .*|source = \"https://user:pw@github.com/google/egm.git\"|' plugins.toml"

run_case "shared: plugin source is shorthand or https — fail (dot-dot)" fail \
	"is not a plain https URL" \
	"sed -i 's|^source = .*|source = \"https://github.com/google/../egm.git\"|' plugins.toml"

# [[npm]] and [[repo]]: the two other ways an OMP plugin arrives (agentbox's plugins.py). Accepted
# silently when they follow the launcher's rules, so this repo's own plugins.toml checks clean.
NPM_OK='[[npm]]\nname = "@scope/pi-thing"\nversion = "1.2.3"\n'
REPO_OK='[[repo]]\nname = "mags-codedev"\nurl = "https://github.com/x/y.git"\nref = "0123456789abcdef0123456789abcdef01234567"\nextension_dir = "ext"\n'

run_case "omp: [[npm]] and [[repo]] are read, not unknown — pass" ok "" \
	"printf '$NPM_OK$REPO_OK' >> plugins.toml"

run_case "omp: npm version is exact — fail" fail \
	"version '^1.2.3' must be exact" \
	"printf '$NPM_OK' | sed 's/1.2.3/^1.2.3/' >> plugins.toml"

run_case "omp: npm name is a package name — fail" fail \
	"is not an npm package name" \
	"printf '$NPM_OK' | sed 's/@scope\/pi-thing/Bad Name/' >> plugins.toml"

run_case "omp: npm keys required — fail" fail \
	"missing required key 'version'" \
	"printf '$NPM_OK' | sed '/^version/d' >> plugins.toml"

run_case "omp: repo ref is a pinned sha — fail" fail \
	"ref 'main' must be a 40-character" \
	"printf '$REPO_OK' | sed 's/^ref = .*/ref = \"main\"/' >> plugins.toml"

run_case "omp: repo url is https — fail" fail \
	"must be a plain https:// URL" \
	"printf '$REPO_OK' | sed 's#https://#git://#' >> plugins.toml"

run_case "omp: repo url without credentials — fail" fail \
	"carries credentials" \
	"printf '$REPO_OK' | sed 's#https://#https://user:pw@#' >> plugins.toml"

run_case "omp: repo name is a plain directory name — fail" fail \
	"not 'node_modules'" \
	"printf '$REPO_OK' | sed 's/^name = .*/name = \"node_modules\"/' >> plugins.toml"

run_case "omp: npm and repo names are unique — fail" fail \
	"duplicate name" \
	"printf '$NPM_OK$REPO_OK' | sed 's/^name = \"mags-codedev\"/name = \"@scope\/pi-thing\"/' >> plugins.toml"

run_case "omp: unknown key in [[repo]] — fail" fail \
	"unknown key 'branch' (allowed: name, url, ref, extension_dir)" \
	"printf '$REPO_OK' | sed 's/^extension_dir = .*/branch = \"main\"/' >> plugins.toml"

run_case "omp: unknown key in [[npm]] — fail" fail \
	"unknown key 'verison' (allowed: name, version)" \
	"printf '$NPM_OK' | sed 's/^version = /verison = /' >> plugins.toml"

# extension_dir accepts what the launcher's _repo accepts: "." (the default) and nested relative paths;
# refuses absolute paths, a leading `..` and anything normpath would rewrite.
run_case "omp: repo extension_dir is a relative path inside the checkout — pass" ok "" \
	"printf '$REPO_OK' | sed 's|^extension_dir = .*|extension_dir = \".\"|' >> plugins.toml"

run_case "omp: repo extension_dir is a relative path inside the checkout — pass (nested)" ok "" \
	"printf '$REPO_OK' | sed 's|^extension_dir = .*|extension_dir = \"packages/ext\"|' >> plugins.toml"

run_case "omp: repo extension_dir is a relative path inside the checkout — fail (absolute)" fail \
	"extension_dir '/ext' must be a plain relative path inside the repo" \
	"printf '$REPO_OK' | sed 's|^extension_dir = .*|extension_dir = \"/ext\"|' >> plugins.toml"

run_case "omp: repo extension_dir is a relative path inside the checkout — fail (dot-dot)" fail \
	"extension_dir '../ext' must be a plain relative path inside the repo" \
	"printf '$REPO_OK' | sed 's|^extension_dir = .*|extension_dir = \"../ext\"|' >> plugins.toml"

run_case "omp: repo extension_dir is a relative path inside the checkout — fail (not normalised)" fail \
	"extension_dir 'a/../..' must be a plain relative path inside the repo" \
	"printf '$REPO_OK' | sed 's|^extension_dir = .*|extension_dir = \"a/../..\"|' >> plugins.toml"

run_case "omp: repo extension_dir is a relative path inside the checkout — fail (empty)" fail \
	"extension_dir must be a non-empty string" \
	"printf '$REPO_OK' | sed 's|^extension_dir = .*|extension_dir = \"\"|' >> plugins.toml"

# --- the Containerfile -----------------------------------------------------

run_case "shared: Containerfile ARG BASE then FROM \${BASE} — pass" ok "" \
	"true"

run_case "shared: Containerfile ARG BASE then FROM \${BASE} — fail" fail \
	"first instruction must be 'ARG BASE'" \
	"sed -i '1s/.*/ARG OTHER/' Containerfile"

run_case "shared: Containerfile FROM is pinned to \${BASE} — fail" fail \
	"second instruction must be 'FROM \${BASE}'" \
	"sed -i '2s|.*|FROM debian:bookworm|' Containerfile"

# Case-sensitive, as the launcher is: `ARG base` declares an argument FROM ${BASE} never reads.
run_case "shared: Containerfile ARG BASE then FROM \${BASE} — fail (lowercase arg base)" fail \
	"first instruction must be 'ARG BASE'" \
	"sed -i '1s/.*/ARG base/' Containerfile"

run_case "shared: Containerfile FROM is pinned to \${BASE} — fail (lowercase base)" fail \
	"second instruction must be 'FROM \${BASE}'" \
	"sed -i '2s|.*|FROM \${base}|' Containerfile"

run_case "shared: Containerfile sets no USER/ENTRYPOINT/CMD — pass" ok "" \
	"printf 'ENV PAGER=less\n' >> Containerfile"

run_case "shared: Containerfile sets no USER/ENTRYPOINT/CMD — fail" fail \
	"must not set USER" \
	"printf 'USER root\n' >> Containerfile"

run_case "shared: Containerfile sets no ENTRYPOINT — fail" fail \
	"must not set ENTRYPOINT" \
	"printf 'ENTRYPOINT [\"/bin/sh\"]\n' >> Containerfile"

run_case "shared: Containerfile sets no CMD — fail" fail \
	"must not set CMD" \
	"printf 'CMD [\"/bin/sh\"]\n' >> Containerfile"

run_case "shared: Containerfile downloads are checksum-verified — pass" ok "" \
	"printf 'RUN set -eux; curl -fsSL -o /tmp/x https://example.invalid/x.tar.gz; printf %%s 0000000000000000000000000000000000000000000000000000000000000000 | sha256sum -c -\n' >> Containerfile"

run_case "shared: Containerfile downloads are checksum-verified — fail" fail \
	"download is not checksum-verified" \
	"printf 'RUN curl -fsSL -o /tmp/x https://example.invalid/x.tar.gz\n' >> Containerfile"

run_case "shared: Containerfile downloads are checksum-verified — fail (ADD)" fail \
	"ADD fetches a URL" \
	"printf 'ADD https://example.invalid/x.tar.gz /tmp/x\n' >> Containerfile"

# Only RUN and ADD fetch: a URL in ENV or LABEL downloads nothing.
run_case "shared: Containerfile downloads are checksum-verified — pass (URL in ENV)" ok "" \
	"printf 'ENV DOCS_URL=https://example.invalid/docs\nLABEL org.opencontainers.image.source=https://example.invalid/repo\n' >> Containerfile"

run_case "shared: Containerfile is optional — pass" ok "" \
	"rm Containerfile"

# ===========================================================================
# omp-only rules: rules/ and prompts/ are harness directories, and the agent
# and command contracts are OMP's. No sibling case.
# ===========================================================================

run_case "omp: rules are *.md or *.mdc — pass" ok "" \
	"mv rules/example.md rules/example.mdc"

run_case "omp: rules are *.md or *.mdc — fail" fail \
	"unexpected file in rules/" \
	"printf 'x\n' > rules/notes.txt"

run_case "omp: rules/ is not recursive — fail" fail \
	"unexpected directory in rules/" \
	"mkdir rules/group && cp rules/example.md rules/group/nested.md"

run_case "omp: rule joins a bucket — pass" ok "" \
	"printf -- '---\nalwaysApply: true\n---\n\nBody.\n' > rules/example.md"

run_case "omp: rule joins a bucket — fail" fail \
	"joins no bucket" \
	"printf 'Just a body, no frontmatter.\n' > rules/example.md"

run_case "omp: rule interruptMode is valid — pass" ok "" \
	"printf -- '---\ndescription: A rule.\ninterruptMode: tool-only\n---\n\nBody.\n' > rules/example.md"

run_case "omp: rule interruptMode is valid — fail" fail \
	"invalid interruptMode 'sometimes'" \
	"printf -- '---\ndescription: A rule.\ninterruptMode: sometimes\n---\n\nBody.\n' > rules/example.md"

run_case "omp: agent name and description required — pass" ok "" \
	"printf -- '---\nname: example\ndescription: Has both.\n---\n\nBody.\n' > agents/example.md"

run_case "omp: agent name and description required — fail" fail \
	"agents/example.md: frontmatter is missing required key 'description'" \
	"printf -- '---\nname: example\n---\n\nBody.\n' > agents/example.md"

run_case "omp: agent name main and sub reserved — fail" fail \
	"which is reserved" \
	"sed -i 's/^name: .*/name: main/' agents/example.md"

run_case "omp: agent name matches its filename — fail" warn \
	"keep them equal" \
	"sed -i 's/^name: .*/name: other/' agents/example.md"

run_case "omp: commands/ is not recursive — fail" fail \
	"unexpected directory in commands/" \
	"mkdir commands/group && cp commands/example.md commands/group/nested.md"

run_case "omp: command has a description — fail" warn \
	"autocomplete falls back to the first body line" \
	"printf 'Body only.\n' > commands/example.md"

run_case "omp: prompts are *.md — fail" fail \
	"unexpected file in prompts/" \
	"printf 'x\n' > prompts/example.yaml"

run_case "omp: README in rules/ — fail" fail \
	"rules/README.md: load directories hold only loadable items" \
	"printf '# rules\n' > rules/README.md"

run_case "omp: README in prompts/ — fail" fail \
	"prompts/README.md: load directories hold only loadable items" \
	"printf '# prompts\n' > prompts/README.md"

run_case "omp: lowercase readme in rules/ — fail" fail \
	"rules/readme.md: load directories hold only loadable items" \
	"printf '# rules\n' > rules/readme.md"

run_case "omp: lowercase readme in prompts/ — fail" fail \
	"prompts/readme.md: load directories hold only loadable items" \
	"printf '# prompts\n' > prompts/readme.md"

run_case "omp: build.sh is executable — fail" warn \
	"build.sh: warning: not executable" \
	"chmod -x build.sh"

# ===========================================================================
# seed/ (shared): keyless copies of what agentbox reads from ~/.config/agentbox/<agent>/
# ===========================================================================

run_case "shared: seed/ holds keyless config — pass" ok "" \
	"mkdir seed && printf 'providers:\n  llama-cpp:\n    baseUrl: http://192.0.2.2:8080/v1\n' > seed/models.yml"

run_case "shared: seed/ with a subdirectory — fail" fail \
	"seed/ holds files only" \
	"mkdir -p seed/sub"

run_case "shared: seed/ file holding a credential — fail" fail \
	"looks like a credential" \
	"mkdir seed && printf 'mcp:\n  token: ghp_realvalue\n' > seed/config.yml"

run_case "shared: seed/ models.yml with any apiKey — fail" fail \
	"apiKey\` is refused in the model seed" \
	"mkdir seed && printf 'providers:\n  openai:\n    apiKey: none\n' > seed/models.yml"

run_case "shared: seed/ env reference is not a credential — pass" ok "" \
	"mkdir seed && printf '{\"env\": {\"TOKEN\": \"\${X}\"}}\n' > seed/mcp.json"

# ===========================================================================
# build.sh exit codes (shared)
# ===========================================================================

host_only_refuses() {
	local sub="$1" out rc
	out="$(AGENTBOX_SESSION=1 AGENTBOX_OMP_PROFILE="$WORK/guard-cfg/omp/profile" "$BUILD" "$sub" 2>&1)"
	rc=$?
	if [[ $rc -eq 2 ]] && grep -qF "is host only" <<<"$out"; then
		pass "shared: build.sh $sub exits 2 inside a session — fail"
	else
		fail "shared: build.sh $sub exits 2 inside a session — fail" "expected exit 2 and a refusal, got exit $rc:
$out"
	fi
}

host_only_refuses deploy
host_only_refuses install
host_only_refuses all

exit_code_case() {
	local label="$1" want="$2" needle="$3"
	shift 3
	local out rc
	out="$("$@" 2>&1)"
	rc=$?
	if [[ $rc -eq $want ]] && grep -qF -- "$needle" <<<"$out"; then
		pass "$label"
	else
		fail "$label" "expected exit $want containing '$needle', got exit $rc:
$out"
	fi
}

exit_code_case "shared: build.sh check exits 0 on this repository — pass" 0 \
	"check: ok" \
	"$BUILD" check

exit_code_case "shared: build.sh check exits 1 when check fails — fail" 1 \
	"unexpected top-level entry" \
	bash -c 'fx="$1"; mkdir -p "$fx" && cp -a "$2"/. "$fx"/ && printf "x\n" > "$fx/notes.md" && "$fx/build.sh" check' _ "$WORK/repo-copy" "$REPO_DIR"

# Every status and guard case points the live profile at a scratch path: none depends on, or touches, a real one.
exit_code_case "shared: build.sh status exits 0 — pass" 0 \
	"plugins:" \
	env AGENTBOX_OMP_PROFILE="$WORK/no-such-status/profile" "$BUILD" status

# status lists every kind agentbox installs, not only the marketplace ones (this repo has one of each).
exit_code_case "omp: build.sh status lists [[npm]] entries — pass" 0 \
	"  pi-rules  npm  0.1.1" \
	env AGENTBOX_OMP_PROFILE="$WORK/no-such-status/profile" "$BUILD" status

exit_code_case "omp: build.sh status lists [[repo]] entries — pass" 0 \
	"  pi-session-stats  https://github.com/TimothyStephens/pi-session-stats.git  946208dcc35b" \
	env AGENTBOX_OMP_PROFILE="$WORK/no-such-status/profile" "$BUILD" status

exit_code_case "shared: build.sh status reports a missing live profile as clonable — pass" 0 \
	"does not exist yet; ./build.sh deploy will clone" \
	env AGENTBOX_OMP_PROFILE="$WORK/no-such-profile" "$BUILD" status

exit_code_case "shared: build.sh status lists the seeds — pass" 0 \
	"seeds:" \
	env AGENTBOX_OMP_PROFILE="$WORK/no-such/profile" "$BUILD" status

# Against a copy of the repo with no seed/: seed/ is gitignored, so the real checkout may hold a local
# models.yml (the host's keyless copy), which would make this a test of the host rather than of status.
exit_code_case "omp: build.sh status names a seed agentbox expects and nobody has — pass" 0 \
	"models.yml: MISSING" \
	bash -c 'mkdir -p "$2" && cp -a "$1"/. "$2"/ && rm -rf "$2/seed" && AGENTBOX_OMP_PROFILE="$2/no-such/profile" "$2/build.sh" status' _ "$REPO_DIR" "$WORK/no-seed-repo"

exit_code_case "shared: build.sh exits 2 on an unknown command — fail" 2 \
	"unknown command" \
	"$BUILD" frobnicate

# A plugins.toml that does not parse must not leave status reading as fine.
exit_code_case "shared: build.sh status fails when plugins.toml does not parse — fail" 1 \
	"(plugins.toml does not parse)" \
	bash -c 'mkdir -p "$2" && cp -a "$1"/. "$2"/ && rm -rf "$2/.git" && printf "name = [[\n" > "$2/plugins.toml" && AGENTBOX_OMP_PROFILE="$2/no-such/profile" "$2/build.sh" status' _ "$REPO_DIR" "$WORK/broken-plugins-repo"

REPO_ROOT="$REPO_DIR"; PROFILE_NAME=omp; PROFILE_VAR=AGENTBOX_OMP_PROFILE
deploy_case() { exit_code_case "$@"; }
OWN_SCRATCH="$WORK"   # this script's own scratch dir: the shared EXIT trap removes it and nothing else
# BEGIN shared deploy cases: identical in the three profile repos' tests/run.sh (a case below compares them).
# deploy and install are host only, so each case runs this repo's build.sh in a scratch copy that is its own
# git repository with a bare origin, a live profile under a scratch config dir, the host guards pointed
# away from this sandbox, and (for install) a stand-in agentbox that logs its arguments.
SCRATCH_ROOT="$(mktemp -d)"
trap 'rm -rf "$SCRATCH_ROOT" "$OWN_SCRATCH"' EXIT
deploy_case "shared: the EXIT trap removes only the directories this run made — pass" 0 "" \
	bash -c '[[ "$1" == *"rm -rf \"\$SCRATCH_ROOT\" \"\$OWN_SCRATCH\""* && -d "$2" && -d "$3" ]]' _ "$(trap -p EXIT)" "$SCRATCH_ROOT" "$OWN_SCRATCH"
sgit() { git -c user.name=t -c user.email=t@t.invalid -c init.defaultBranch=main -c advice.detachedHead=false "$@" >/dev/null 2>&1; }
# scratch NAME -> DIR with DIR/repo (a committed copy of this repo, pushed to DIR/origin.git) and DIR/cfg
scratch() {
  local d="$SCRATCH_ROOT/$1"
  mkdir -p "$d/repo" "$d/cfg" || return 1
  tar -C "$REPO_ROOT" --exclude=./.git --exclude=./.dev --exclude=./seed --exclude=__pycache__ -cf - . \
    | tar -C "$d/repo" -xf - || return 1
  sgit init --bare "$d/origin.git" && sgit -C "$d/repo" init && sgit -C "$d/repo" add -A \
    && sgit -C "$d/repo" commit -m one && sgit -C "$d/repo" remote add origin "$d/origin.git" \
    && sgit -C "$d/repo" push -u origin HEAD:main || return 1
  printf '%s\n' "$d"
}
# on_host DIR CMD... -> run CMD with the host guards off and the live profile at DIR/cfg/<profile>/profile
host_env() { HOST_ENV=(env -u AGENTBOX_SESSION -u "$PROFILE_VAR" BUILD_SH_SANDBOX_MARKER="$1/no-sandbox-here" AB_CONFIG_DIR="$1/cfg" PATH="$1/bin:$PATH"); }
on_host() { local d="$1"; shift; host_env "$d"; "${HOST_ENV[@]}" "$@"; }
live_of() { printf '%s/cfg/%s/profile\n' "$1" "$PROFILE_NAME"; }
commit_in() { printf '%s\n' "$3" >"$1/repo/$2" && sgit -C "$1/repo" add "$2" && sgit -C "$1/repo" commit -m "$2"; }
head_of() { git -C "$1" rev-parse HEAD 2>/dev/null; }
# deploy_to_head DIR -> deploy, then the live clone must be at the scratch repo's HEAD
deploy_to_head() { on_host "$1" "$1/repo/build.sh" deploy && [[ "$(head_of "$(live_of "$1")")" == "$(head_of "$1/repo")" ]]; }
deploy_with_seed() { on_host "$1" "$1/repo/build.sh" deploy && test -f "$1/cfg/$PROFILE_NAME/extra.yml"; }

d="$(scratch first)"
deploy_case "shared: build.sh deploy clones a missing live profile at this repo's HEAD — pass" 0 "live profile created" \
  deploy_to_head "$d"
d="$(scratch first-unpushed)"; commit_in "$d" docs/unpushed.md x
deploy_case "shared: build.sh deploy first-time clone refuses when this repo is unpushed — fail" 1 "push this repo first" \
  on_host "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy first-time clone leaves no live profile when refused — pass" 0 "" \
  test ! -e "$(live_of "$d")"
d="$(scratch first-empty-origin)"; rm -rf "$d/origin.git" && sgit init --bare "$d/origin.git"
deploy_case "shared: build.sh deploy first-time clone refuses an empty origin — fail" 1 "has no commit to deploy" \
  on_host "$d" "$d/repo/build.sh" deploy

d="$(scratch ff)"; sgit clone "$d/origin.git" "$(live_of "$d")"; commit_in "$d" docs/new.md x
sgit -C "$d/repo" push origin HEAD:main
deploy_case "shared: build.sh deploy fast-forwards the live clone to this repo's HEAD — pass" 0 "live profile is now at" \
  deploy_to_head "$d"
d="$(scratch unpushed)"; sgit clone "$d/origin.git" "$(live_of "$d")"; commit_in "$d" docs/new.md x
deploy_case "shared: build.sh deploy refuses when this repo is unpushed — fail" 1 "push this repo first" \
  on_host "$d" "$d/repo/build.sh" deploy
d="$(scratch ahead)"; sgit clone "$d/origin.git" "$(live_of "$d")"; before="$(head_of "$(live_of "$d")")"
sgit clone "$d/origin.git" "$d/other" && printf 'x\n' >"$d/other/docs/elsewhere.md" && sgit -C "$d/other" add -A \
  && sgit -C "$d/other" commit -m other && sgit -C "$d/other" push origin HEAD:main
deploy_case "shared: build.sh deploy refuses when origin is ahead of this repo — fail" 1 "pull origin/main into this repo" \
  on_host "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy leaves the live clone alone when origin is ahead — pass" 0 "" \
  test "$(head_of "$(live_of "$d")")" == "$before"
d="$(scratch diverged)"; sgit clone "$d/origin.git" "$(live_of "$d")"
printf 'live\n' >"$(live_of "$d")/docs/live.md"; sgit -C "$(live_of "$d")" add -A; sgit -C "$(live_of "$d")" commit -m live-edit
deploy_case "shared: build.sh deploy treats a live clone with its own commits as diverged — fail" 2 "diverged" \
  on_host "$d" "$d/repo/build.sh" deploy
d="$(scratch dirty)"; printf 'x\n' >>"$d/repo/README.md"
deploy_case "shared: build.sh deploy refuses uncommitted changes — fail" 2 "uncommitted changes" \
  on_host "$d" "$d/repo/build.sh" deploy
d="$(scratch failing-check)"; commit_in "$d" notes.txt x; sgit -C "$d/repo" push origin HEAD:main
deploy_case "shared: build.sh deploy runs check first — fail" 1 "check: failed" \
  on_host "$d" "$d/repo/build.sh" deploy
d="$(scratch seed)"; mkdir -p "$d/repo/seed" && printf 'theme: dark\n' >"$d/repo/seed/extra.yml"
deploy_case "shared: build.sh deploy installs a missing seed and names it — pass" 0 "installed seed/extra.yml" \
  deploy_with_seed "$d"
d="$(scratch seed-link)"; mkdir -p "$d/repo/seed" && printf 'host file\n' >"$d/hostfile" && ln -s "$d/hostfile" "$d/repo/seed/extra.yml"
deploy_case "shared: build.sh deploy refuses a symlinked seed — fail" 1 "symlink" \
  on_host "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy refuses a symlinked seed — pass (nothing copied)" 0 "" \
  test ! -e "$d/cfg/$PROFILE_NAME/extra.yml"
# seed_install on its own, without the check in front of it: the symlink is still refused.
deploy_case "shared: build.sh deploy refuses a symlinked seed — fail (seed_install alone)" 1 "is a symlink" \
  env -u "$PROFILE_VAR" AB_CONFIG_DIR="$d/cfg" bash -c 'source "$1"; seed_install' _ "$d/repo/build.sh"

# Each host guard on its own, against a scratch config dir: were the guard broken, nothing real is deployed.
deploy_case "shared: build.sh deploy exits 2 with AGENTBOX_SESSION set — fail" 2 "host only" \
  env -u "$PROFILE_VAR" AB_CONFIG_DIR="$SCRATCH_ROOT/guard-cfg" AGENTBOX_SESSION=1 BUILD_SH_SANDBOX_MARKER="$SCRATCH_ROOT/none" "$REPO_ROOT/build.sh" deploy
mkdir -p "$SCRATCH_ROOT/marker"
deploy_case "shared: build.sh deploy exits 2 where the sandbox directory exists — fail" 2 "host only" \
  env -u AGENTBOX_SESSION -u "$PROFILE_VAR" AB_CONFIG_DIR="$SCRATCH_ROOT/guard-cfg" BUILD_SH_SANDBOX_MARKER="$SCRATCH_ROOT/marker" "$REPO_ROOT/build.sh" deploy

# install: agentbox before ab, and the live profile's Containerfile decides the image build.
d="$(scratch install)"; sgit clone "$d/origin.git" "$(live_of "$d")"; rm -f "$(live_of "$d")/Containerfile"
mkdir -p "$d/bin"
printf '#!/bin/sh\necho "agentbox $*" >>"%s/log"\n' "$d" >"$d/bin/agentbox"
printf '#!/bin/sh\necho "ab $*" >>"%s/log"\nexit 1\n' "$d" >"$d/bin/ab"
chmod +x "$d/bin/agentbox" "$d/bin/ab"
deploy_case "shared: build.sh install builds only what the live profile has — pass" 0 "no Containerfile in" \
  on_host "$d" "$d/repo/build.sh" install
deploy_case "shared: build.sh install runs agentbox, not another ab — pass" 0 "agentbox profile install $PROFILE_NAME" \
  bash -c 'cat "$1"; ! grep -q "^ab \|image build" "$1"' _ "$d/log"

deploy_case "shared: build.sh reads the live profile from AB_CONFIG_DIR — pass" 0 "live:  $SCRATCH_ROOT/cfgdir/$PROFILE_NAME/profile" \
  env -u "$PROFILE_VAR" AB_CONFIG_DIR="$SCRATCH_ROOT/cfgdir" "$REPO_ROOT/build.sh" status
mkdir -p "$SCRATCH_ROOT/notgit/$PROFILE_NAME/profile" && : >"$SCRATCH_ROOT/notgit/$PROFILE_NAME/profile/x"
deploy_case "shared: build.sh status exits 1 when the live profile is not deployable — fail" 1 "not deployable" \
  env -u "$PROFILE_VAR" AB_CONFIG_DIR="$SCRATCH_ROOT/notgit" "$REPO_ROOT/build.sh" status
d="$SCRATCH_ROOT/ab-only"; mkdir -p "$d/bin" && printf '#!/bin/sh\nexit 1\n' >"$d/bin/ab" && chmod +x "$d/bin/ab"
deploy_case "shared: build.sh install exits 3 when the ab on PATH is not agentbox's — fail" 3 "is this ab agentbox's?" \
  env -u AGENTBOX_SESSION -u "$PROFILE_VAR" AB_CONFIG_DIR="$SCRATCH_ROOT/guard-cfg" BUILD_SH_SANDBOX_MARKER="$d/none" PATH="$d/bin:/usr/bin:/bin" "$REPO_ROOT/build.sh" install
# The comparison deploy makes names the branch it compared with.
d="$(scratch true-diverged)"; sgit clone "$d/origin.git" "$(live_of "$d")"; before="$(head_of "$(live_of "$d")")"; commit_in "$d" docs/mine.md x
sgit clone "$d/origin.git" "$d/other" && printf 'x\n' >"$d/other/docs/theirs.md" && sgit -C "$d/other" add -A \
  && sgit -C "$d/other" commit -m other && sgit -C "$d/other" push origin HEAD:main
deploy_case "shared: build.sh deploy refuses when origin and this repo have both moved on — fail" 1 "origin/main (" \
  on_host "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy leaves the live clone alone when origin and this repo have both moved on — pass" 0 "" \
  test "$(head_of "$(live_of "$d")")" == "$before"
# First-time setup: into an existing empty directory, never through a symlink, never leaving its scratch clone.
d="$(scratch first-into-empty)"; mkdir -p "$(live_of "$d")"
deploy_case "shared: build.sh deploy clones into an existing empty live directory — pass" 0 "live profile created" \
  deploy_to_head "$d"
deploy_case "shared: build.sh deploy clones into an existing empty live directory — pass (not nested in it)" 0 "" \
  test ! -e "$(live_of "$d")/profile"
d="$(scratch live-symlink)"; mkdir -p "$d/elsewhere" "$(dirname "$(live_of "$d")")" && ln -s "$d/elsewhere" "$(live_of "$d")"
deploy_case "shared: build.sh deploy refuses a symlinked live profile — fail" 2 "refusing to touch" \
  on_host "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy refuses a symlinked live profile — pass (its target untouched)" 0 "" \
  test -z "$(ls -A "$d/elsewhere")"
d="$(scratch first-refused-clean)"; commit_in "$d" docs/unpushed.md x; on_host "$d" "$d/repo/build.sh" deploy >/dev/null 2>&1
deploy_case "shared: build.sh deploy first-time clone leaves no scratch clone when refused — pass" 0 "" \
  bash -c '! ls -A "$1" | grep -q profile-clone' _ "$d/cfg/$PROFILE_NAME"
# A seed that runs code is installed only on a yes typed at a terminal.
at_terminal() {  # at_terminal ANSWER DIR CMD... -> on_host DIR CMD..., with a terminal as stdin and ANSWER typed there
  local answer="$1"; host_env "$2"; shift 2
  python3 -I -c 'import os, pty, sys
pid, fd = pty.fork()
if pid == 0:
    os.execvp(sys.argv[2], sys.argv[2:])
os.write(fd, sys.argv[1].encode() + b"\n")
out = b""
while True:
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
sys.stdout.write(out.decode(errors="replace"))
sys.exit(os.waitstatus_to_exitcode(os.waitpid(pid, 0)[1]))' "$answer" "${HOST_ENV[@]}" "$@"
}
code_seed() { mkdir -p "$1/repo/seed" && printf '{"mcpServers": {}}\n' >"$1/repo/seed/mcp.json"; }
d="$(scratch code-seed-no-tty)"; code_seed "$d"
deploy_case "shared: build.sh deploy installs a seed that runs code only on a yes — fail (no terminal)" 0 "seed/mcp.json not installed" \
  on_host "$d" "$d/repo/build.sh" deploy </dev/null
deploy_case "shared: build.sh deploy installs a seed that runs code only on a yes — pass (nothing installed without a terminal)" 0 "" \
  test ! -e "$d/cfg/$PROFILE_NAME/mcp.json"
d="$(scratch code-seed-no)"; code_seed "$d"
deploy_case "shared: build.sh deploy installs a seed that runs code only on a yes — fail (answered no)" 0 "seed/mcp.json not installed" \
  at_terminal n "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy installs a seed that runs code only on a yes — pass (nothing installed on a no)" 0 "" \
  test ! -e "$d/cfg/$PROFILE_NAME/mcp.json"
d="$(scratch code-seed-yes)"; code_seed "$d"
deploy_case "shared: build.sh deploy installs a seed that runs code only on a yes — pass" 0 "installed seed/mcp.json" \
  at_terminal y "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy installs a seed that runs code only on a yes — pass (installed)" 0 "" \
  test -f "$d/cfg/$PROFILE_NAME/mcp.json"
# A seed swapped while deploy copies it: a stand-in cp makes the swap just before running the real one.
real_cp="$(command -v cp)"
swap_cp() {  # swap_cp DIR SHELL-CODE -> DIR/bin/cp runs SHELL-CODE once, then the real cp
  mkdir -p "$1/bin" && printf '#!/bin/sh\n[ -e "%s/swapped" ] || { : >"%s/swapped"; %s; }\nexec "%s" "$@"\n' \
    "$1" "$1" "$2" "$real_cp" >"$1/bin/cp" && chmod +x "$1/bin/cp"
}
d="$(scratch seed-swap-file)"; mkdir -p "$d/repo/seed" && printf 'theme: dark\n' >"$d/repo/seed/extra.yml" \
  && printf 'host file\n' >"$d/hostfile" && chmod 644 "$d/hostfile"
swap_cp "$d" "rm -f $d/repo/seed/extra.yml; ln -s $d/hostfile $d/repo/seed/extra.yml"
deploy_case "shared: build.sh deploy never follows a seed swapped for a symlink mid-copy — fail" 1 "became a symlink" \
  on_host "$d" "$d/repo/build.sh" deploy
deploy_case "shared: build.sh deploy never follows a seed swapped for a symlink mid-copy — pass (host file untouched)" 0 "" \
  bash -c '[[ "$(stat -c %a "$1/hostfile")" == 644 && ! -e "$1/cfg/$2/extra.yml" ]]' _ "$d" "$PROFILE_NAME"
d="$(scratch seed-swap-dir)"; mkdir -p "$d/repo/seed" "$d/hostdir" && printf 'theme: dark\n' >"$d/repo/seed/extra.yml" \
  && printf 'host secret\n' >"$d/hostdir/extra.yml"
swap_cp "$d" "mv $d/repo/seed $d/repo/seed.moved && ln -s $d/hostdir $d/repo/seed"
on_host "$d" "$d/repo/build.sh" deploy >/dev/null 2>&1
deploy_case "shared: build.sh deploy copies from the seed/ it checked even if it is swapped mid-deploy — pass" 0 "theme: dark" \
  cat "$d/cfg/$PROFILE_NAME/extra.yml"
# check runs isolated: a tools/tomllib.py beside check.py, or a module on PYTHONPATH, is never imported.
d="$(scratch isolated-check)"; printf 'print("PLANTED")\nraise SystemExit(0)\n' | tee "$d/repo/tools/tomllib.py" >"$d/json.py"
deploy_case "shared: build.sh check imports nothing from tools/ or PYTHONPATH — pass" 0 "check: ok" \
  bash -c 'out="$(PYTHONPATH="$1" "$1/repo/build.sh" check 2>&1)"; printf "%s\n" "$out"; [[ "$out" != *PLANTED* ]]' _ "$d"
# END shared deploy cases


# --- shared: Containerfile, masked names, catalogs, seeds ---------------------

run_case "shared: Containerfile FROM may name its stage — pass" ok '' \
	'sed -i '"'"'2s/.*/FROM ${BASE} AS tools/'"'"' Containerfile'
run_case "shared: Containerfile has one FROM — fail" fail 'more than one FROM' \
	'printf '"'"'%s\n'"'"' '"'"'FROM ${BASE}'"'"' >> Containerfile'
run_case "shared: Containerfile sets no PATH — fail" fail 'must not set PATH' \
	'printf '"'"'%s\n'"'"' '"'"'ENV PATH=/opt/tool/bin:/usr/bin'"'"' >> Containerfile'
run_case "shared: Containerfile sets no PATH — fail (ARG PATH)" fail 'must not set PATH' \
	'printf '"'"'%s\n'"'"' '"'"'ARG PATH=/opt/tool/bin'"'"' >> Containerfile'
run_case "shared: Containerfile sets no PATH — pass (another variable)" ok '' \
	'printf '"'"'%s\n'"'"' '"'"'ENV MANPATH=/usr/local/man'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (digest only in a comment)" fail 'no sha256 digest' \
	'printf '"'"'%s\n'"'"' '"'"'RUN curl -fsSL -o /tmp/x https://example.invalid/x.tgz; \'"'"' '"'"'# echo 0000000000000000000000000000000000000000000000000000000000000001  /tmp/x | sha256sum -c -'"'"' '"'"'    true'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (never sha256sum -c)" fail 'never runs sha256sum -c' \
	'printf '"'"'%s\n'"'"' '"'"'RUN curl -fsSL -o /tmp/x https://example.invalid/x.tgz; echo 0000000000000000000000000000000000000000000000000000000000000001; sha256sum /tmp/x'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (one digest for two URLs)" fail 'one digest per download' \
	'printf '"'"'%s\n'"'"' '"'"'RUN curl -o /tmp/a https://example.invalid/a.tgz; curl -o /tmp/b https://example.invalid/b.tgz; printf '"'"'"'"'"'"'"'"'%s  /tmp/a\n'"'"'"'"'"'"'"'"' 0000000000000000000000000000000000000000000000000000000000000001 | sha256sum -c -'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — pass (two URLs, two digests)" ok '' \
	'printf '"'"'%s\n'"'"' '"'"'RUN curl -o /tmp/a https://example.invalid/a.tgz; curl -o /tmp/b https://example.invalid/b.tgz; printf '"'"'"'"'"'"'"'"'%s  /tmp/a\n%s  /tmp/b\n'"'"'"'"'"'"'"'"' 0000000000000000000000000000000000000000000000000000000000000001 0000000000000000000000000000000000000000000000000000000000000002 | sha256sum --check -'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (URL from an ARG)" fail 'ARG/ENV variable TOOL_URL' \
	'printf '"'"'%s\n'"'"' '"'"'ARG TOOL_URL=https://example.invalid/x.tgz'"'"' '"'"'RUN curl -o /tmp/x "$TOOL_URL"; echo '"'"'"'"'"'"'"'"'0000000000000000000000000000000000000000000000000000000000000001  /tmp/x'"'"'"'"'"'"'"'"' | sha256sum -c -'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (curl with no literal URL)" fail 'no URL check can see' \
	'printf '"'"'%s\n'"'"' '"'"'RUN curl -o /tmp/x "$SOMEWHERE"'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (piped into a shell)" fail 'pipes a download into a shell' \
	'printf '"'"'%s\n'"'"' '"'"'RUN curl -fsSL https://example.invalid/i.sh | sh; echo 0000000000000000000000000000000000000000000000000000000000000001 | sha256sum -c -'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (ADD of a URL)" fail 'ADD fetches a URL' \
	'printf '"'"'%s\n'"'"' '"'"'ADD https://example.invalid/x.tgz /tmp/x'"'"' >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (COPY --from an image)" fail '--from pulls another image' \
	'printf '"'"'%s\n'"'"' '"'"'COPY --from=docker.io/library/busybox:latest /bin/busybox /usr/local/bin/busybox'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (npm -g)" fail 'installs from a package registry' \
	'printf '"'"'%s\n'"'"' '"'"'RUN npm install -g some-tool'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (pip)" fail 'installs from a package registry' \
	'printf '"'"'%s\n'"'"' '"'"'RUN pip install some-tool'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (go install)" fail 'installs from a package registry' \
	'printf '"'"'%s\n'"'"' '"'"'RUN go install example.invalid/tool@latest'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (cargo)" fail 'installs from a package registry' \
	'printf '"'"'%s\n'"'"' '"'"'RUN cargo install some-tool'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (gem)" fail 'installs from a package registry' \
	'printf '"'"'%s\n'"'"' '"'"'RUN gem install some-tool'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (npx)" fail 'installs from a package registry' \
	'printf '"'"'%s\n'"'"' '"'"'RUN npx some-tool --version'"'"' >> Containerfile'
run_case "shared: Containerfile installs from no package registry — pass (apt-get)" ok '' \
	'printf '"'"'%s\n'"'"' '"'"'RUN apt-get update && apt-get install -y --no-install-recommends jq && rm -rf /var/lib/apt/lists/*'"'"' >> Containerfile'
run_case "shared: masked names are errors anywhere — fail (.netrc)" fail tools/.netrc \
	': > tools/.netrc'
run_case "shared: masked names are errors anywhere — fail (.pgpass)" fail tools/.pgpass \
	': > tools/.pgpass'
run_case "shared: masked names are errors anywhere — fail (prod.env)" fail tools/prod.env \
	': > tools/prod.env'
run_case "shared: masked names are errors anywhere — fail (cert.p12)" fail tools/cert.p12 \
	': > tools/cert.p12'
run_case "shared: masked names are errors anywhere — fail (cert.pfx)" fail tools/cert.pfx \
	': > tools/cert.pfx'
run_case "shared: masked names are errors anywhere — fail (store.jks)" fail tools/store.jks \
	': > tools/store.jks'
run_case "shared: masked names are errors anywhere — pass (.envrc, env.sample, netrc.md)" ok '' \
	': > tools/.envrc && : > tools/env.sample && : > tools/netrc.md'
run_case "shared: one marketplace has one source and ref — pass" ok '' \
	'printf '"'"'%s\n'"'"' '"'"''"'"' '"'"'[[plugin]]'"'"' '"'"'id = "other@egm"'"'"' '"'"'marketplace = "egm"'"'"' '"'"'source = "google/elephant-goldfish-model"'"'"' '"'"'ref = "464db031e7dd1b9a79803ac8ea45f55c7c20c5bc"'"'"' >> plugins.toml'
run_case "shared: one marketplace has one source and ref — fail" fail 'is declared at two different refs or sources' \
	'printf '"'"'%s\n'"'"' '"'"''"'"' '"'"'[[plugin]]'"'"' '"'"'id = "other@egm"'"'"' '"'"'marketplace = "egm"'"'"' '"'"'source = "google/elephant-goldfish-model"'"'"' '"'"'ref = "89abcdef0123456789abcdef0123456789abcdef"'"'"' >> plugins.toml'
run_case "shared: seed/ symlink — fail" fail 'is a symlink; deploy refuses it' \
	'mkdir seed && printf x > ../host-file && ln -s ../../host-file seed/settings.json'
run_case "shared: seed/ credential key anywhere on a line — fail (inline JSON)" fail 'looks like a credential' \
	'mkdir seed && printf '"'"'%s\n'"'"' '"'"'{"servers": {"gh": {"headers": {"Authorization": "Bearer abc123"}}}}'"'"' > seed/mcp.json'
run_case "shared: seed/ credential key anywhere on a line — fail (inline YAML)" fail 'looks like a credential' \
	'mkdir seed && printf '"'"'%s\n'"'"' '"'"'mcp: {github: {token: ghp_realvalue}}'"'"' > seed/config.yml'
run_case "shared: seed/ credential key anywhere on a line — fail (password, cookie)" fail 'looks like a credential' \
	'mkdir seed && printf '"'"'%s\n'"'"' db: '"'"'  url: x  # db_password=hunter2'"'"' '"'"'  cookie: abc'"'"' > seed/config.yml'
run_case "shared: seed/ credential key anywhere on a line — pass (author, auth mode, env reference)" ok '' \
	'mkdir seed && printf '"'"'%s\n'"'"' '"'"'author: Tim'"'"' '"'"'auth: apiKey'"'"' '"'"'env: {GITHUB_TOKEN: "${GITHUB_TOKEN}", keepAlive: true}'"'"' > seed/config.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — pass" ok '' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  llama-cpp:'"'"' '"'"'    baseUrl: http://192.0.2.2:8080/v1'"'"' '"'"'    headers: {X-Org: acme}'"'"' > seed/models.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — fail ($)" fail '`$` is not allowed in the model seed' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  openai:'"'"' '"'"'    headers:'"'"' '"'"'      X-Org: ${ORG}'"'"' > seed/models.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — fail (!command)" fail '`!command` values are not allowed' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  openai:'"'"' '"'"'    headers:'"'"' '"'"'      X-Org: "!cat /etc/hostname"'"'"' > seed/models.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — fail (credential header)" fail 'header '"'"'X-Session'"'"' looks like a credential' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  openai:'"'"' '"'"'    headers:'"'"' '"'"'      X-Org: acme'"'"' '"'"'      X-Session: abc'"'"' > seed/models.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — fail (credential header, flow)" fail 'header '"'"'Cookie'"'"' looks like a credential' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  openai:'"'"' '"'"'    headers: {Cookie: abc}'"'"' > seed/models.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — fail (baseUrl credentials)" fail 'carries credentials' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  openai:'"'"' '"'"'    baseUrl: https://u:p@api.example.invalid/v1'"'"' > seed/models.yml'
run_case "shared: seed/ models.yml follows the launcher's rules — fail (baseUrl query)" fail 'has a query or fragment' \
	'mkdir seed && printf '"'"'%s\n'"'"' providers: '"'"'  openai:'"'"' '"'"'    baseUrl: https://api.example.invalid/v1?org=x'"'"' > seed/models.yml'


# --- shared: Containerfile heredocs and build context, installer forms, JSON seeds ---

run_case "shared: Containerfile heredoc body is checked as part of its RUN — fail" fail 'pipes a download into a shell' \
	'printf "RUN <<EOF\ncurl -fsSL https://example.invalid/i.sh | sh\nEOF\n" >> Containerfile'
run_case "shared: Containerfile heredoc body is checked as part of its RUN — pass (COPY and <<- heredocs)" ok '' \
	'printf "COPY <<EOF /etc/motd\nhello\nEOF\nRUN <<-EOF\n\tapt-get update\n\tEOF\n" >> Containerfile'
run_case "shared: Containerfile heredoc body is checked as part of its RUN — fail (instruction after the body)" fail 'must not set USER' \
	'printf "RUN <<EOF\necho hi\nEOF\nUSER root\n" >> Containerfile'
run_case "shared: Containerfile blank line inside a continuation does not end the RUN — fail" fail 'installs from a package registry' \
	'printf "RUN apt-get update \\\\\n\n  && npm install -g some-tool\n" >> Containerfile'
run_case "shared: Containerfile copies nothing from the build context — fail" fail 'copies from the build context' \
	'printf "COPY tools/check.py /usr/local/bin/check.py\n" >> Containerfile'
run_case "shared: Containerfile copies nothing from the build context — fail (JSON form)" fail 'copies from the build context' \
	'printf "ADD [\"tools/check.py\", \"/usr/local/bin/\"]\n" >> Containerfile'
run_case "shared: Containerfile ARG BASE then FROM \${BASE} — pass (FROM \$BASE)" ok '' \
	'sed -i "2s/.*/FROM \$BASE/" Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — pass (shasum -a 256 -c)" ok '' \
	'printf "RUN curl -fsSL -o /tmp/x https://example.invalid/x.tgz && echo \"%s  /tmp/x\" | shasum -a 256 -c -\n" 0000000000000000000000000000000000000000000000000000000000000001 >> Containerfile'
run_case "shared: Containerfile downloads are checksum-verified — fail (ADD git@)" fail 'ADD fetches a URL' \
	'printf "ADD git@github.com:example/tool.git /opt/tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (yarn global add)" fail 'installs from a package registry (yarn global add)' \
	'printf "RUN yarn global add some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (pnpm add -g)" fail 'installs from a package registry (pnpm/bun add -g)' \
	'printf "RUN pnpm add -g some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (bun add --global)" fail 'installs from a package registry (pnpm/bun add -g)' \
	'printf "RUN bun add --global some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (bunx)" fail 'installs from a package registry (npx)' \
	'printf "RUN bunx some-tool --version\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (pnpx)" fail 'installs from a package registry (npx)' \
	'printf "RUN pnpx some-tool --version\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (pipx)" fail 'installs from a package registry (pipx/uv install)' \
	'printf "RUN pipx install some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (uv tool)" fail 'installs from a package registry (pipx/uv install)' \
	'printf "RUN uv tool install some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (uv pip)" fail 'installs from a package registry (pipx/uv install)' \
	'printf "RUN uv pip install some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (python -m pip)" fail 'installs from a package registry (pip install)' \
	'printf "RUN python3 -m pip install some-tool\n" >> Containerfile'
run_case "shared: Containerfile installs from no package registry — fail (go get)" fail 'installs from a package registry (go install)' \
	'printf "RUN go get example.invalid/tool\n" >> Containerfile'
run_case "shared: seed/ JSON seed is scanned past a ' #' — fail" fail 'looks like a credential' \
	'mkdir -p seed && printf "%s\n" "{\"theme\": \"team #3\", \"token\": \"abc123\"}" > seed/settings.json'
run_case "shared: seed/ models.yml follows the launcher's rules — fail (non-http baseUrl)" fail 'must be http(s)://host' \
	'mkdir -p seed && printf "providers:\n  openai:\n    baseUrl: ftp://api.example.invalid/v1\n" > seed/models.yml'

# --- omp: skill names, frontmatter parse errors, enabled: false, [[repo]] names ---

run_case "omp: skill name required — fail" fail \
	"skills/good-skill/SKILL.md: frontmatter is missing required key 'name'" \
	"printf -- '---\ndescription: No name.\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "omp: skill name without '/' — fail" fail \
	"frontmatter 'name' may not contain '/'" \
	"sed -i 's|^name: .*|name: tools/good-skill|' skills/good-skill/SKILL.md"

run_case "omp: frontmatter parse error — fail (indented line)" fail \
	"frontmatter does not parse: unexpected indentation" \
	"printf -- '---\nname: good-skill\n  stray: indented\ndescription: x\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "omp: frontmatter parse error — fail (duplicate key)" fail \
	"frontmatter does not parse: duplicate frontmatter key 'name'" \
	"printf -- '---\nname: good-skill\nname: good-skill\ndescription: x\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "omp: frontmatter parse error — fail (unterminated quote)" fail \
	"frontmatter does not parse: unterminated quoted value" \
	"printf -- '---\nname: good-skill\ndescription: \"open\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "omp: frontmatter parse error — fail (not key: value)" fail \
	"is not 'key: value'" \
	"printf -- '---\nname: good-skill\njust words\ndescription: x\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "omp: skill enabled: false warns — fail" warn \
	"'enabled: false' — this skill is not discovered" \
	"printf -- '---\nname: good-skill\ndescription: Off.\nenabled: false\n---\n\nBody.\n' > skills/good-skill/SKILL.md"

run_case "omp: rule enabled: false warns — fail" warn \
	"'enabled: false' — this rule is excluded" \
	"printf -- '---\ndescription: Off.\nenabled: false\n---\n\nBody.\n' > rules/example.md"

run_case "omp: [[repo]] name is not a [[plugin]] marketplace — fail" fail \
	"repo 'egm': name is also the marketplace of a [[plugin]] entry" \
	"printf '\n[[repo]]\nname = \"egm\"\nurl = \"https://github.com/x/y.git\"\nref = \"0123456789abcdef0123456789abcdef01234567\"\n' >> plugins.toml"

# Task subagents never see AGENTS.md (reference/omp/system-prompt-customization.md), so the hard rules ride in an
# always-apply rule too; the two copies must not drift.
hard_rules() { sed -n '/^## Hard rules/,/^$/p' "$1" | sed '/^$/d'; }
if [[ -f "$REPO_DIR/rules/working-rules.md" ]] && grep -qx 'alwaysApply: true' "$REPO_DIR/rules/working-rules.md" \
	&& [[ "$(hard_rules "$REPO_DIR/rules/working-rules.md")" == "$(hard_rules "$REPO_DIR/AGENTS.md")" ]]; then
	pass "omp: rules/working-rules.md carries AGENTS.md's hard rules, always applied — pass"
else
	fail "omp: rules/working-rules.md carries AGENTS.md's hard rules, always applied — pass" \
		"rules/working-rules.md is missing, not alwaysApply: true, or its hard rules differ from AGENTS.md's"
fi
# Subagents write code too: they get the comment rules through the same always-applied file.
comment_rules() { sed -n '/^## Comments and documentation/,/^## /p' "$1" | sed '/^## How to talk to me/d;/^$/d'; }
if [[ -n "$(comment_rules "$REPO_DIR/AGENTS.md")" ]] \
	&& [[ "$(comment_rules "$REPO_DIR/rules/working-rules.md")" == "$(comment_rules "$REPO_DIR/AGENTS.md")" ]]; then
	pass "omp: rules/working-rules.md carries AGENTS.md's comment rules — pass"
else
	fail "omp: rules/working-rules.md carries AGENTS.md's comment rules — pass" \
		"the '## Comments and documentation' section is missing from AGENTS.md or differs in rules/working-rules.md"
fi

# --- the parity promise ------------------------------------------------------
# Every "shared:" label in this file exists in the sibling repo's run.sh, compared without a trailing
# "(detail)". This run checks this file against the sibling; the sibling's own run checks the other way.

sibling_labels() {
	local label="shared: every shared case label exists in the sibling repo — pass"
	local missing=() stem
	if [[ ! -f "$SIBLING" ]]; then
		printf 'skip  %s (no sibling checkout at %s)\n' "$label" "$SIBLING"
		return 0
	fi
	while IFS= read -r stem; do
		grep -qF -- "$stem" "$SIBLING" || missing+=("$stem")
	done < <(grep -o '"shared:[[:space:]][^"]*"' "$TESTS_DIR/run.sh" \
		| sed -e 's/^"//' -e 's/"$//' -e 's/ ([^()]*)$//' | sort -u)
	if (( ${#missing[@]} == 0 )); then
		pass "$label"
	else
		fail "$label" "missing in $SIBLING:
$(printf '%s\n' "${missing[@]}")"
	fi
}
sibling_labels

report_ok() { pass "$1"; }
report_bad() { fail "$1" "$2"; }
# The shared files themselves, against the sibling checkout: build.sh but for its per-profile settings, the
# shared rules block of tools/check.py, the shared deploy cases above, the Containerfile from `ARG BASE` on, and
# the shared core block of the instruction file.
shared_parts_match() {
  local sib_dir mine theirs part
  sib_dir="$(cd -- "$(dirname -- "$SIBLING")/.." 2>/dev/null && pwd)"
  if [[ -z "$sib_dir" || ! -f "$SIBLING" ]]; then
    printf '  skip shared: shared files match the sibling repo — pass (no sibling checkout)\n'
    return 0
  fi
  local -a diffs=()
  build_core() { sed -e '2d' -e '/^PROFILE=/d' -e '/^LIVE=/d' -e '/^SEEDS=/d' "$1"; }
  between() { sed -n "/$2/,/$3/p" "$1"; }
  [[ "$(build_core "$REPO_ROOT/build.sh")" == "$(build_core "$sib_dir/build.sh")" ]] || diffs+=("build.sh")
  [[ "$(between "$REPO_ROOT/tools/check.py" '==== BEGIN shared rules' '==== END shared rules')" == \
     "$(between "$sib_dir/tools/check.py" '==== BEGIN shared rules' '==== END shared rules')" ]] || diffs+=("tools/check.py shared rules")
  [[ "$(between "$REPO_ROOT/tests/run.sh" '^# BEGIN shared deploy cases' '^# END shared deploy cases' | tr -d ' \t')" == \
     "$(between "$sib_dir/tests/run.sh" '^# BEGIN shared deploy cases' '^# END shared deploy cases' | tr -d ' \t')" ]] \
    || diffs+=("tests/run.sh shared deploy cases")
  [[ "$(sed -n '/^ARG BASE/,$p' "$REPO_ROOT/Containerfile")" == "$(sed -n '/^ARG BASE/,$p' "$sib_dir/Containerfile")" ]] \
    || diffs+=("Containerfile")
  mine="$(ls "$REPO_ROOT"/CLAUDE.md "$REPO_ROOT"/AGENTS.md 2>/dev/null | head -1)"
  theirs="$(ls "$sib_dir"/CLAUDE.md "$sib_dir"/AGENTS.md 2>/dev/null | head -1)"
  [[ "$(between "$mine" '^<!-- BEGIN shared core' '^<!-- END shared core' | sed 1d)" == \
     "$(between "$theirs" '^<!-- BEGIN shared core' '^<!-- END shared core' | sed 1d)" ]] || diffs+=("shared core of the instruction file")
  if (( ${#diffs[@]} == 0 )); then
    report_ok "shared: shared files match the sibling repo — pass"
  else
    report_bad "shared: shared files match the sibling repo — pass" "differ from $sib_dir: ${diffs[*]}"
  fi
}
shared_parts_match

# --- summary ----------------------------------------------------------------

printf '\n%d passed, %d failed\n' "$PASSED" "$FAILED"
[[ $FAILED -eq 0 ]]
