#!/usr/bin/env python3
"""Offline consistency check for this agentbox OMP profile.

Reads nothing but this repository: no network, no `ab`, no OMP, no live
profile. Every problem is printed as `path: problem` on stdout, one per line,
in discovery order. Warnings are printed as `path: warning: problem`. Exit
status is 1 if there is at least one error or --root is not a directory, 2 on
a usage error, 0 otherwise. --list-plugins prints one line per declared plugin
instead of checking.

The rules enforced here come from the vendored OMP docs in `reference/omp/`
(at the commit in `reference/omp/SOURCE_COMMIT`) and from the fixed contract
agentbox has with a profile. Each check names its source in its docstring.

Frontmatter is parsed by the small parser below rather than PyYAML, so the
check behaves identically on every machine and needs no dependencies. It
accepts the subset OMP profiles actually use: top-level `key: value`, quoted
scalars, flow lists, block lists, and `>` / `|` block scalars.
"""

from __future__ import annotations

import argparse
import os
import re
import sys
import tomllib
from pathlib import Path

# --- layout -----------------------------------------------------------------

# The profile layout is fixed. agentbox mounts skills/, rules/, prompts/,
# agents/ and commands/ read-only into every session and folds AGENTS.md into
# the per-session instructions; everything else here is build machinery.
ALLOWED_TOP_LEVEL = {
    "AGENTS.md",
    "README.md",
    "THIRD_PARTY.md",
    # The documentation for each load directory, one file per directory. It
    # cannot live inside the directory it documents: those are mounted onto
    # discovery paths and anything in them is loaded.
    "docs",
    "plugins.toml",
    "Containerfile",
    "build.sh",
    "skills",
    "rules",
    "prompts",
    "agents",
    "commands",
    "tools",
    "tests",
    "reference",
    # Keyless copies of what agentbox reads from ~/.config/agentbox/omp/; build.sh deploy installs them.
    "seed",
    ".git",
    ".gitignore",
    # Gitignored scratch for EGM artifacts and show-me's HTML files. Never deployed, so exempt from the
    # symlink and size rules, but not from the secret-name rule.
    ".dev",
}

# reference/omp/skills.md, "Practical authoring guidance tied to discovery
# logic": a skill name may not contain a path separator, and Agent Skills
# validation requires this shape.
SKILL_NAME_RE = re.compile(r"^[a-z0-9][a-z0-9-]{0,63}$")

# The one plain file skills/ may hold directly, keeping it in git when empty. skills/ must exist: agentbox mounts
# it read-only over the skill path, which is otherwise writable state one session could leave a skill in.
SKILLS_PLACEHOLDER = ".gitkeep"

# Skill frontmatter keys, camelCased: reference/omp/skills.md, "`SKILL.md` frontmatter", plus license,
# allowed-tools and model from the Claude Code / Agent Skills frontmatter OMP's claude-dialect providers read.
# An unknown key only warns: OMP's scanners keep extra keys as metadata, so a typo is ignored, not rejected.
KNOWN_SKILL_KEYS = {
    "name",
    "description",
    "license",
    "allowedTools",
    "model",
    "disableModelInvocation",
    "hide",
    "globs",
    "alwaysApply",
    "enabled",
}

# The directories agentbox mounts onto an OMP discovery path. They hold only
# loadable items, and all but skills/ are optional.
LOAD_DIRECTORIES = ("skills", "rules", "prompts", "agents", "commands")

# Documentation that must not sit in a load directory, at any depth.
# Case-insensitive, so `readme.md` is caught as well as `README.md` — a
# lowercase one is still a `.md` file and would otherwise load.
README_RE = re.compile(r"^readme", re.IGNORECASE)

# reference/omp/marketplace.md, "Naming rules".
PLUGIN_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9.-]*$")
SHA1_RE = re.compile(r"^[0-9a-f]{40}$")
# A [[plugin]] source: GitHub shorthand as `/marketplace add` takes it, or an https URL (the launcher's
# SHORTHAND rule). A local path is refused: the install runs in a container that sees none of the host.
SHORTHAND_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$")

# The other two ways an OMP plugin arrives (agentbox's plugins.py, which installs this file): an npm package
# pinned to an exact version, and a git checkout pinned to a commit. Same rules as the launcher's, so that
# `check` fails here rather than at `ab profile install`.
NPM_NAME_RE = re.compile(r"^(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*$")
NPM_VERSION_RE = re.compile(r"^\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?(?:\+[0-9A-Za-z.-]+)?$")
REPO_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]*$")
PLUGIN_SECTIONS = {"plugin": ("id", "marketplace", "source", "ref"),
                   "npm": ("name", "version"),
                   "repo": ("name", "url", "ref", "extension_dir")}
PLUGIN_REQUIRED = {"plugin": PLUGIN_SECTIONS["plugin"], "npm": PLUGIN_SECTIONS["npm"], "repo": ("name", "url", "ref")}
# TODO: nothing reads FETCHING_VERBS (check_containerfile_rules hard-codes RUN/ADD); delete it. See docs/TODO.md.
FETCHING_VERBS = ("RUN", "ADD")

# reference/omp/rulebook-matching-pipeline.md, §6 `interruptMode`.
INTERRUPT_MODES = {"never", "prose-only", "tool-only", "always"}

MAX_FILE_BYTES = 1024 * 1024
AGENTS_MD_WARN_LINES = 150

# Secret-shaped file names (SECRET_PATTERNS, SECRETS_NAME) come from the shared block below.


# ==== BEGIN shared rules: identical in the three profile repos' tools/check.py (tests/run.sh compares them) ====
# Each function reports through rep.error(rel, problem) / rep.warn(rel, problem) with `rel` a string, which both
# Report classes accept. The rules are agentbox's own, so `check` fails where the launcher would.

import fnmatch as _fnmatch
import json as _json
from urllib.parse import urlsplit as _urlsplit

# agentbox's mounts.MASK_FILES: the names a session masks, so a file of that name reads as empty there and is a
# key sitting in the grant here. id_* (ssh keys) on top. A path component named secrets is masked whole. None of
# the launcher's exemptions (.env.example and friends) apply: a profile has no use for them.
MASK_FILES = (".env", ".env.*", "*.env", ".netrc", ".pgpass", "*.pem", "*.key", "*.p12", "*.pfx", "*.jks")
SECRET_PATTERNS = MASK_FILES + ("id_*",)
SECRETS_NAME = "secrets"


def secret_pattern(name: str) -> str | None:
    """The SECRET_PATTERNS entry `name` matches (case-sensitive, as the launcher's mask is), or None."""
    return next((p for p in SECRET_PATTERNS if _fnmatch.fnmatchcase(name, p)), None)


# --- Containerfile -----------------------------------------------------------

# A heredoc marker, `<<EOF`, `<<-EOF`, `<<"EOF"`; `<<<` (a here-string) is not one.
_HEREDOC = re.compile(r"""(?<!<)<<(?!<)(-?)(["']?)([A-Za-z_][A-Za-z0-9_]*)\2""")


def containerfile_instructions(text: str) -> list[tuple[int, str]]:
    """(1-based start line, instruction) with continuations joined. A comment line is dropped wherever it is, inside
    a continuation too, and so is a blank line, as the builders drop them: text in a comment must not count as a
    checksum verification that never runs, and a blank line must not split one RUN into two.

    The body of a RUN, COPY or ADD heredoc (`RUN <<EOF` ... `EOF`) is appended to a RUN as `; line`, so the RUN
    rules see the script, and each body line is also returned on its own, never joined to the next, so a line
    taken for a heredoc body by mistake is still checked as an instruction."""
    out: list[tuple[int, str]] = []
    buf: list[str] = []
    start = 0
    heredoc: tuple[int | None, list[tuple[bool, str]]] | None = None
    for number, raw in enumerate(text.splitlines(), start=1):
        if heredoc is not None:
            run_index, words = heredoc
            strip_tabs, word = words[0]
            if (raw.lstrip("\t") if strip_tabs else raw) == word:
                words.pop(0)
                if not words:
                    heredoc = None
                continue
            if raw.strip() and not raw.lstrip().startswith("#"):
                if run_index is not None:
                    line_no, ins = out[run_index]
                    out[run_index] = (line_no, f"{ins} ; {raw.strip()}")
                out.append((number, raw.strip()))
            continue
        if raw.lstrip().startswith("#"):
            continue
        line = raw.rstrip()
        if not line.strip():
            continue
        if not buf:
            start = number
        if line.endswith("\\"):
            buf.append(line[:-1].strip())
            continue
        buf.append(line.strip())
        joined = " ".join(p for p in buf if p).strip()
        buf = []
        if not joined:
            continue
        out.append((start, joined))
        verb = joined.split(None, 1)[0].upper()
        if verb in ("RUN", "COPY", "ADD"):
            words = [(m.group(1) == "-", m.group(3)) for m in _HEREDOC.finditer(joined)]
            if words:
                heredoc = (len(out) - 1 if verb == "RUN" else None, words)
    if buf and " ".join(buf).strip():
        out.append((start, " ".join(p for p in buf if p).strip()))
    return out


def context_sources(verb: str, rest: str) -> list[str]:
    """The launcher's profile.py _local_sources: the build-context sources of a COPY/ADD instruction (`rest` is
    what follows the verb); [] for a heredoc, a `--from=` copy, or an ADD of URLs."""
    parts = rest.split()
    flags = [p for p in parts if p.startswith("--")]
    args = [p for p in parts if not p.startswith("--")]
    if verb == "COPY" and any(f.startswith("--from=") for f in flags):
        return []
    if args and args[0].startswith("["):
        try:
            args = _json.loads(rest[rest.index("["):])
        except ValueError:
            return [rest]
    srcs = [a for a in args[:-1] if not str(a).startswith("<<")]
    if verb == "ADD":
        srcs = [a for a in srcs if not str(a).startswith(("https://", "http://", "git@"))]
    return srcs


_URL = re.compile(r"""(?:https?|ftp)://[^\s'"`;)|&<>]+""")
_SHA256 = re.compile(r"\b[0-9a-f]{64}\b")
_VERIFY = re.compile(r"\bsha256sum\s+(?:-[a-z]*c[a-z]*|--check)\b|\bshasum\s+-a\s*256\s+(?:-[a-z]*c[a-z]*|--check)\b")
_FETCH_TOOL = re.compile(r"\b(?:curl|wget)\b")
_PIPE_TO_SHELL = re.compile(r"\b(?:curl|wget)\b[^;&]*\|\s*(?:sudo\s+)?(?:ba|da|z|k)?sh\b")
# Installs from a registry no digest in this file covers; apt-get/apt/apk pass (they verify a signed index).
# See docs/decisions.md, "2026-11-30: `check` holds the Containerfile, plugins.toml, seeds and secret names to the launcher's rules".
_PACKAGE_INSTALLS = (
    (re.compile(r"\bnpm\s+(?:install|i|add)\b[^;&|]*\s(?:-g|--global)\b"), "npm install -g"),
    (re.compile(r"\b(?:npx|bunx|pnpx)\b"), "npx"),
    (re.compile(r"\byarn\s+global\s+add\b"), "yarn global add"),
    (re.compile(r"\b(?:pnpm|bun)\s+(?:add|install|i)\b[^;&|]*\s(?:-g|--global)\b"), "pnpm/bun add -g"),
    (re.compile(r"\b(?:pip3?|python3?\s+-m\s+pip)\s+install\b"), "pip install"),
    (re.compile(r"\b(?:pipx|uv\s+tool|uv\s+pip)\s+install\b"), "pipx/uv install"),
    (re.compile(r"\bgo\s+(?:install|get)\b"), "go install"),
    (re.compile(r"\bcargo\s+install\b"), "cargo install"),
    (re.compile(r"\bgem\s+install\b"), "gem install"),
)
_FROM = re.compile(r"FROM\s+(?:\$\{BASE\}|\$BASE)(?:\s+(?:AS|as)\s+\S+)?")


def check_containerfile_rules(text: str, rel: str, rep, tag: str) -> None:
    """The launcher's contract (profile.py check_user_containerfile, userimage.verify) and this repo's own:
    `ARG BASE`, then the one FROM, of ${BASE}; no USER, ENTRYPOINT, CMD or PATH; no COPY/ADD from the build
    context; and every download pinned by a sha256 that `sha256sum -c` checks."""
    instructions = containerfile_instructions(text)
    if not instructions:
        rep.error(rel, "has no instructions")
        return
    # Case-sensitive, as the launcher is: `ARG base` declares an argument FROM ${BASE} never reads.
    if not re.fullmatch(r"ARG\s+BASE", instructions[0][1]):
        rep.error(rel, f"line {instructions[0][0]}: first instruction must be 'ARG BASE' (ab passes the current {tag} tag)")
    if len(instructions) < 2 or not _FROM.fullmatch(instructions[1][1]):
        where = f"line {instructions[1][0]}: " if len(instructions) > 1 else ""
        rep.error(rel, f"{where}second instruction must be 'FROM ${{BASE}}'")
    froms = [n for n, ins in instructions if ins.split(None, 1)[0].upper() == "FROM"]
    if len(froms) > 1:
        rep.error(rel, f"line {froms[1]}: more than one FROM; the launcher builds one stage on ${{BASE}} and refuses "
                       "the rest")

    url_vars: set[str] = set()
    for number, ins in instructions:
        verb, _, rest = ins.partition(" ")
        verb = verb.upper()
        rest = rest.strip()
        if verb in ("USER", "ENTRYPOINT", "CMD"):
            rep.error(rel, f"line {number}: must not set {verb} (the agentbox base image owns it)")
        if verb in ("ENV", "ARG"):
            if re.search(r"(?:^|\s)PATH(?:=|\s|$)", rest):
                rep.error(rel, f"line {number}: must not set PATH ({verb} PATH); agentbox refuses an image whose "
                               "PATH differs from its base, so install into /usr/local instead")
            for match in re.finditer(r"(?:^|\s)([A-Za-z_][A-Za-z0-9_]*)(?:=|\s+)\S*(?:https?|ftp)://", rest):
                url_vars.add(match.group(1))
        if verb in ("ADD", "COPY") and context_sources(verb, rest):
            rep.error(rel, f"line {number}: {verb} copies from the build context, which the launcher refuses (an "
                           "edit to the copied file would never reach the built image); put the content in a "
                           "heredoc (COPY <<EOF) or install it in a RUN")
        if verb in ("ADD", "COPY") and re.search(r"(?:^|\s)--from[=\s]", rest):
            rep.error(rel, f"line {number}: {verb} --from pulls another image, which no checksum here pins")
        if verb == "ADD" and (_URL.search(rest) or re.search(r"\bgit@", rest)):
            rep.error(rel, f"line {number}: ADD fetches a URL that is not checksum-verified; download it in a RUN "
                           "and check it with sha256sum -c")
        if verb not in ("RUN", "ADD"):
            continue
        for name in sorted(url_vars):
            if re.search(r"\$(?:\{%s\}|%s\b)" % (name, name), rest):
                rep.error(rel, f"line {number}: downloads from the ARG/ENV variable {name}; keep the URL literal in "
                               "the RUN, beside its sha256, so check can see what is fetched")
        if verb != "RUN":
            continue
        urls = sorted(set(_URL.findall(rest)))
        digests = set(_SHA256.findall(rest))
        if _PIPE_TO_SHELL.search(rest):
            rep.error(rel, f"line {number}: pipes a download into a shell; download to a file and sha256sum -c it")
        if urls:
            if not digests:
                rep.error(rel, f"line {number}: download is not checksum-verified ({urls[0]}): no sha256 digest")
            elif len(digests) < len(urls):
                rep.error(rel, f"line {number}: download is not checksum-verified: {len(urls)} URLs but "
                               f"{len(digests)} sha256 digest(s); one digest per download")
            if not _VERIFY.search(rest):
                rep.error(rel, f"line {number}: download is not checksum-verified ({urls[0]}): never runs "
                               "sha256sum -c (or --check)")
        elif _FETCH_TOOL.search(rest) and not url_vars.intersection(re.findall(r"\$\{?([A-Za-z_]\w*)", rest)):
            rep.error(rel, f"line {number}: runs curl or wget with no URL check can see; keep the URL literal "
                           "in the RUN, beside its sha256")
        for pattern, what in _PACKAGE_INSTALLS:
            if pattern.search(rest):
                rep.error(rel, f"line {number}: installs from a package registry ({what}) that no checksum here "
                               "covers; download a release asset and sha256sum -c it instead")


# --- plugins.toml ------------------------------------------------------------

def check_plugin_catalogs(data: dict, rel: str, rep) -> None:
    """The launcher's plugins.py _check_unique: one marketplace is one clone, so one source at one ref; and a
    [[repo]] named like a [[plugin]]'s marketplace would be cloned to the same .agentbox/sources/<name>."""
    plugins = data.get("plugin", [])
    plugins = [p for p in plugins if isinstance(p, dict)] if isinstance(plugins, list) else []
    catalogs: dict[str, tuple[str, str, str]] = {}
    for p in plugins:
        mk, src, ref, pid = (p.get(k) for k in ("marketplace", "source", "ref", "id"))
        if not all(isinstance(v, str) and v for v in (mk, src, ref)):
            continue
        first = catalogs.setdefault(mk, (str(pid), src, ref))
        if (first[1], first[2]) != (src, ref):
            rep.error(rel, f"plugin '{pid}': marketplace '{mk}' is declared at two different refs or sources "
                           f"({first[1]}@{first[2][:12]} for {first[0]}, {src}@{ref[:12]}); one catalog has one "
                           "source and commit")
    repos = data.get("repo", [])
    for r in repos if isinstance(repos, list) else []:
        name = r.get("name") if isinstance(r, dict) else None
        if isinstance(name, str) and name in catalogs:
            rep.error(rel, f"repo '{name}': name is also the marketplace of a [[plugin]] entry; both would be "
                           f"cloned to .agentbox/sources/{name}")


# --- seed/ -------------------------------------------------------------------

# A credential-like key anywhere on a line, in YAML, JSON or key=value form, flow mappings included:
# `apiKey: sk-...`, `{"token": "..."}`, `password = ...`, `X-Auth-Cookie: ...`. "author" is not "auth".
CREDENTIAL_PAIR = re.compile(
    r"""(?:^|(?<=[\s{,\[]))(?P<q>["']?)(?P<key>[A-Za-z0-9_.-]*(?:key|token|secret|passw|auth(?!ors?(?![A-Za-z]))|cookie)"""
    r"""[A-Za-z0-9_.-]*)(?P=q)\s*[:=]\s*(?P<value>"[^"]*"|'[^']*'|[^\s,}\]#]*)""",
    re.IGNORECASE)
# Values that hold no secret: empty (a nested mapping follows), a placeholder, a scalar of another type, a
# nested structure (its own keys are scanned), or an environment reference agentbox expands.
_NOT_A_SECRET = re.compile(r"^(?:|none|null|~|true|false|-?\d+(?:\.\d+)?|[{\[].*|\$\{?[A-Za-z_]\w*\}?)$", re.I)
# OMP's provider field `auth` names an auth method (`auth: apiKey`), not a secret: a short word there passes.
_AUTH_MODE = re.compile(r"^[A-Za-z][A-Za-z-]{0,31}$")
# The launcher's adapters/omp.py SECRET_HEADER: a header name it refuses in the model seed.
SECRET_HEADER = re.compile(r"auth|key|token|secret|cookie|session", re.I)


def _strip_comment(line: str) -> str:
    if line.lstrip().startswith("#"):
        return ""
    cut = line.find(" #")
    return line[:cut] if cut != -1 else line


def check_seed_text(name: str, text: str, rel: str, rep) -> None:
    """Seeds are keyless: they are mounted or copied into every session, where the agent can read them."""
    for n, raw in enumerate(text.splitlines(), 1):
        # JSON has no comments: a ` #` there is text, and cutting at it would hide the rest of the line.
        line = raw if name.endswith(".json") else _strip_comment(raw)
        for m in CREDENTIAL_PAIR.finditer(line):
            key, value = m.group("key"), m.group("value").strip("\"'")
            if name == "models.yml" and key.lower() == "apikey":
                rep.error(rel, f"line {n}: `apiKey` is refused in the model seed by agentbox itself; remove "
                               "it, keys live in ~/.config/agentbox/keys/ (`ab keys set <provider>`)")
                continue
            if _NOT_A_SECRET.match(value.strip()):
                continue
            if key.lower() == "auth" and _AUTH_MODE.match(value):
                continue
            rep.error(rel, f"line {n} looks like a credential ({key}: ...); seeds are keyless, keys go "
                           "through `ab keys set <provider>`")
    if name == "models.yml":
        check_models_seed(text, rel, rep)


def check_models_seed(text: str, rel: str, rep) -> None:
    """The launcher's build_models refusals (adapters/omp.py), so a seed it would refuse fails here: any `$`
    (an environment expansion, such as another provider's key), a `!command` value, a credential-like header
    name, and a baseUrl that is not plain http(s)://host[:port]/path."""
    header_indent = None
    for n, raw in enumerate(text.splitlines(), 1):
        line = _strip_comment(raw)
        if not line.strip():
            continue
        indent = len(line) - len(line.lstrip())
        if "$" in line:
            rep.error(rel, f"line {n}: `$` is not allowed in the model seed (it would expand an environment "
                           "variable, such as another provider's key); agentbox adds the key references")
        if re.search(r"""(?:^\s*-\s*|[:\[,{]\s*)["']?!""", line):
            rep.error(rel, f"line {n}: `!command` values are not allowed in the model seed")
        names: list[str] = []
        if header_indent is not None and indent > header_indent:
            m = re.match(r"""\s*(?:-\s*)?["']?([^"':]+?)["']?\s*:""", line)
            if m:
                names.append(m.group(1))
        else:
            header_indent = None
        m = re.match(r"""^(\s*)["']?headers["']?\s*:\s*(.*)$""", line)
        if m:
            if m.group(2).strip().startswith("{"):
                names += re.findall(r"""["']?([^"':,{}\s]+)["']?\s*:""", m.group(2))
            elif not m.group(2).strip():
                header_indent = len(m.group(1))
        for h in names:
            if SECRET_HEADER.search(h):
                rep.error(rel, f"line {n}: header {h!r} looks like a credential; use `ab keys set <provider>`")
        for url in re.findall(r"""baseUrl["']?\s*:\s*["']?([^"'\s,}]+)""", line):
            try:
                parts = _urlsplit(url)
                host = parts.hostname
                parts.port
            except ValueError:
                rep.error(rel, f"line {n}: bad baseUrl {url!r}")
                continue
            if parts.scheme not in ("http", "https") or not host:
                rep.error(rel, f"line {n}: baseUrl {url!r} must be http(s)://host/...")
            elif parts.username is not None or parts.password is not None:
                rep.error(rel, f"line {n}: baseUrl {url!r} carries credentials; keys live only in "
                               "~/.config/agentbox/keys/ (`ab keys set`)")
            elif parts.query or parts.fragment:
                rep.error(rel, f"line {n}: baseUrl {url!r} has a query or fragment; a base URL is "
                               "scheme://host[:port]/path only")
# ==== END shared rules ====


# --- reporting --------------------------------------------------------------


class Report:
    def __init__(self) -> None:
        self.problems: list[tuple[str, str, bool]] = []

    def error(self, path: object, msg: str) -> None:
        self.problems.append((str(path), msg, True))

    def warn(self, path: object, msg: str) -> None:
        self.problems.append((str(path), msg, False))

    @property
    def errors(self) -> int:
        return sum(1 for _, _, is_error in self.problems if is_error)

    @property
    def warnings(self) -> int:
        return len(self.problems) - self.errors

    def emit(self) -> None:
        for path, msg, is_error in self.problems:
            if is_error:
                print(f"{path}: {msg}")
            else:
                print(f"{path}: warning: {msg}")


# --- frontmatter ------------------------------------------------------------


class FrontmatterError(Exception):
    pass


KEY_RE = re.compile(r"^([A-Za-z_][A-Za-z0-9_-]*):(.*)$")
BLOCK_SCALAR_RE = re.compile(r"^[|>][+-]?$")


def _normkey(key: str) -> str:
    """Kebab-case to camelCase, as OMP's frontmatter parser normalizes keys."""
    return re.sub(r"-(\w)", lambda m: m.group(1).upper(), key)


def _scalar(text: str):
    text = text.strip()
    if not text:
        return ""
    if text[0] in "\"'":
        quote = text[0]
        end = text.find(quote, 1)
        if end == -1:
            raise FrontmatterError("unterminated quoted value")
        return text[1:end]
    # Strip a trailing YAML comment (" #" only, as YAML requires).
    cut = text.find(" #")
    if cut != -1:
        text = text[:cut].rstrip()
    if text.startswith("[") and text.endswith("]"):
        inner = text[1:-1].strip()
        if not inner:
            return []
        return [_scalar(part) for part in inner.split(",")]
    low = text.lower()
    if low in ("true", "yes", "on"):
        return True
    if low in ("false", "no", "off"):
        return False
    if low in ("null", "~"):
        return None
    if re.fullmatch(r"-?\d+", text):
        return int(text)
    return text


def _take_indented(lines: list[str], start: int) -> tuple[list[str], int]:
    out: list[str] = []
    i = start
    while i < len(lines):
        line = lines[i]
        if line.strip() == "":
            out.append("")
            i += 1
            continue
        if line[0] in " \t":
            out.append(line.strip())
            i += 1
            continue
        break
    while out and out[-1] == "":
        out.pop()
    return out, i


class Frontmatter:
    def __init__(self, values: dict[str, object]) -> None:
        self.raw = values
        self.norm = {_normkey(k): v for k, v in values.items()}

    def get(self, name: str, default=None):
        return self.norm.get(_normkey(name), default)

    def has(self, name: str) -> bool:
        return _normkey(name) in self.norm

    def nonempty_str(self, name: str) -> str | None:
        value = self.get(name)
        if isinstance(value, str) and value.strip():
            return value.strip()
        return None


def split_frontmatter(text: str) -> tuple[str | None, str]:
    """Return (raw frontmatter block, body). Frontmatter is None if absent.

    reference/omp/rulebook-matching-pipeline.md §3: frontmatter is parsed only
    when the content starts with `---` and has a closing `\\n---`.
    """
    lines = text.split("\n")
    if not lines or lines[0].strip() != "---":
        return None, text
    for i in range(1, len(lines)):
        if lines[i].strip() == "---":
            return "\n".join(lines[1:i]), "\n".join(lines[i + 1 :])
    raise FrontmatterError("opens with '---' but the frontmatter is never closed")


def parse_frontmatter(raw: str) -> Frontmatter:
    values: dict[str, object] = {}
    lines = raw.split("\n")
    i = 0
    while i < len(lines):
        line = lines[i]
        if line.strip() == "" or line.lstrip().startswith("#"):
            i += 1
            continue
        if line[0] in " \t":
            raise FrontmatterError(f"unexpected indentation on frontmatter line {i + 1}")
        match = KEY_RE.match(line)
        if not match:
            raise FrontmatterError(f"frontmatter line {i + 1} is not 'key: value'")
        key, rest = match.group(1), match.group(2).strip()
        if key in values:
            raise FrontmatterError(f"duplicate frontmatter key '{key}'")
        if BLOCK_SCALAR_RE.match(rest):
            block, i = _take_indented(lines, i + 1)
            if rest[0] == ">":
                values[key] = " ".join(part for part in block if part)
            else:
                values[key] = "\n".join(block)
            continue
        if rest == "":
            block, nxt = _take_indented(lines, i + 1)
            body = [part for part in block if part]
            if body and all(part.startswith("- ") or part == "-" for part in body):
                values[key] = [_scalar(part[1:]) for part in body]
            elif body:
                # A nested mapping. Recorded as present, contents unused.
                values[key] = {"_nested": body}
            else:
                values[key] = None
            i = nxt
            continue
        values[key] = _scalar(rest)
        i += 1
    return Frontmatter(values)


def read_frontmatter(path: Path, rel: str, rep: Report, required: bool) -> Frontmatter | None:
    """Read and parse a file's frontmatter, reporting problems against `rel`."""
    try:
        text = path.read_text(encoding="utf-8")
    except (OSError, UnicodeDecodeError) as exc:
        rep.error(rel, f"cannot read as UTF-8 text: {exc}")
        return None
    try:
        raw, _body = split_frontmatter(text)
    except FrontmatterError as exc:
        rep.error(rel, str(exc))
        return None
    if raw is None:
        if required:
            rep.error(rel, "no frontmatter (a '---' delimited block is required)")
        return None
    try:
        return parse_frontmatter(raw)
    except FrontmatterError as exc:
        rep.error(rel, f"frontmatter does not parse: {exc}")
        return None


# --- helpers ----------------------------------------------------------------


def rel_of(root: Path, path: Path) -> str:
    try:
        return str(path.relative_to(root))
    except ValueError:
        return str(path)


def listdir_sorted(path: Path) -> list[Path]:
    return sorted(path.iterdir(), key=lambda p: p.name)


def check_load_directories(root: Path, rep: Report) -> None:
    """Load directories hold only loadable items — no README*
    file at any depth (case-insensitive) — and all but skills/ are optional.

    agentbox mounts these directories straight onto a discovery path, so OMP
    loads whatever is in them: a `commands/README.md` becomes a `/README`
    command in every session, and a `prompts/README.md` becomes a prompt
    template. Documentation lives in `docs/<dirname>.md` instead. This is the
    one place a README* is reported; the per-directory checks skip them so one
    misplaced file does not produce two errors.
    """
    for dirname in LOAD_DIRECTORIES:
        directory = root / dirname
        if not directory.is_dir():
            if dirname == "skills":
                rep.error(dirname, "missing (skills/ is the one load directory that is not optional)")
            continue
        for dirpath, dirnames, filenames in os.walk(directory, followlinks=False):
            dirnames.sort()
            for name in sorted(filenames):
                if README_RE.match(name):
                    rep.error(
                        rel_of(root, Path(dirpath) / name),
                        f"load directories hold only loadable items: {dirname}/ is a discovery path, "
                        f"so OMP would load this as content. Move it to docs/{dirname}.md",
                    )


def flat_md_dir(root: Path, dirname: str, rep: Report, extensions: tuple[str, ...]) -> list[Path]:
    """Validate a flat, non-recursive load directory and return its files.

    Every load directory agentbox mounts is scanned non-recursively, so a
    subdirectory is never discovered and is therefore dead weight, not a
    feature.
    """
    directory = root / dirname
    files: list[Path] = []
    if not directory.is_dir():
        return files
    for entry in listdir_sorted(directory):
        rel = rel_of(root, entry)
        if entry.is_symlink():
            continue  # reported by check_hygiene
        if entry.is_dir():
            rep.error(rel, f"unexpected directory in {dirname}/ (discovery is non-recursive, so nothing here is found)")
            continue
        if README_RE.match(entry.name):
            continue  # reported by check_load_directories
        if entry.suffix not in extensions:
            allowed = " or ".join(f"*{ext}" for ext in extensions)
            rep.error(rel, f"unexpected file in {dirname}/ (only {allowed} is discovered)")
            continue
        files.append(entry)
    return files


# --- checks -----------------------------------------------------------------


def check_top_level(root: Path, rep: Report) -> None:
    for entry in listdir_sorted(root):
        if entry.name in ALLOWED_TOP_LEVEL:
            continue
        rep.error(
            entry.name,
            "unexpected top-level entry (the profile layout is fixed; see README.md)",
        )

    agents_md = root / "AGENTS.md"
    if not agents_md.is_file():
        rep.error("AGENTS.md", "missing (agentbox folds it into every session's instructions)")
    else:
        lines = len(agents_md.read_text(encoding="utf-8", errors="replace").splitlines())
        if lines > AGENTS_MD_WARN_LINES:
            rep.warn("AGENTS.md", f"{lines} lines, over {AGENTS_MD_WARN_LINES}: it rides on every request")

    if not (root / "README.md").is_file():
        rep.warn("README.md", "missing")

    build = root / "build.sh"
    if build.is_file() and not os.access(build, os.X_OK):
        rep.warn("build.sh", "not executable")


def check_skills(root: Path, rep: Report) -> None:
    """reference/omp/skills.md: skills/<name>/SKILL.md, one level, name and
    description both required (the native `.omp` provider discovers with
    requireDescription: true)."""
    directory = root / "skills"
    if not directory.is_dir():
        return
    for entry in listdir_sorted(directory):
        rel = rel_of(root, entry)
        if entry.is_symlink():
            continue  # reported by check_hygiene
        if not entry.is_dir():
            if README_RE.match(entry.name):
                continue  # reported by check_load_directories
            if entry.name == SKILLS_PLACEHOLDER:
                continue  # keeps an empty skills/ in git; nothing loads it
            rep.error(rel, "unexpected file in skills/ (every skill is a directory holding SKILL.md)")
            continue

        if not SKILL_NAME_RE.match(entry.name):
            rep.error(rel, "invalid skill directory name (must match ^[a-z0-9][a-z0-9-]{0,63}$)")

        skill_md = entry / "SKILL.md"
        skill_rel = f"{rel}/SKILL.md"
        if not skill_md.is_file():
            rep.error(skill_rel, "missing (a skill directory without SKILL.md is not discovered)")
        else:
            fm = read_frontmatter(skill_md, skill_rel, rep, required=True)
            if fm is not None:
                name = fm.nonempty_str("name")
                if name is None:
                    rep.error(skill_rel, "frontmatter is missing required key 'name'")
                else:
                    if "/" in name or "\\" in name:
                        rep.error(skill_rel, "frontmatter 'name' may not contain '/' or '\\' (reserved for namespaced skills)")
                    elif name != entry.name:
                        rep.error(skill_rel, f"frontmatter 'name' is '{name}' but the directory is '{entry.name}'")
                if fm.nonempty_str("description") is None:
                    rep.error(
                        skill_rel,
                        "frontmatter is missing required key 'description' (OMP's native loader requires it)",
                    )
                if fm.get("enabled") is False:
                    rep.warn(skill_rel, "'enabled: false' — this skill is not discovered")
                for key in fm.raw:
                    if _normkey(key) not in KNOWN_SKILL_KEYS:
                        rep.warn(
                            skill_rel,
                            f"unknown frontmatter key '{key}': OMP keeps it as metadata and ignores it, so check the spelling",
                        )

        # One level only: reference/omp/skills.md, "Directory layout".
        for dirpath, dirnames, filenames in os.walk(entry, followlinks=False):
            if Path(dirpath) == entry:
                continue
            if "SKILL.md" in filenames:
                nested = Path(dirpath) / "SKILL.md"
                rep.error(
                    rel_of(root, nested),
                    "nested skill directory (OMP discovers skills one level under skills/ only)",
                )


def check_rules(root: Path, rep: Report) -> None:
    """reference/omp/rulebook-matching-pipeline.md: rules/<name>.{md,mdc}, name
    from the filename, and §5/§9.3 — a rule with no description, no
    alwaysApply and no accepted trigger joins no bucket and is unreachable."""
    for path in flat_md_dir(root, "rules", rep, (".md", ".mdc")):
        rel = rel_of(root, path)
        stem = path.stem
        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]*", stem):
            rep.warn(rel, f"rule name '{stem}' comes from the filename; keep it to letters, digits, '.', '_' and '-'")

        fm = read_frontmatter(path, rel, rep, required=False)
        if fm is None:
            rep.error(rel, "no description, alwaysApply or TTSR trigger: the rule joins no bucket and is not addressable via rule://")
            continue

        if fm.get("enabled") is False:
            rep.warn(rel, "'enabled: false' — this rule is excluded before deduplication")
            continue

        has_description = fm.nonempty_str("description") is not None
        always = fm.get("alwaysApply") is True
        triggers = any(
            fm.get(key) not in (None, "", [], False) for key in ("condition", "astCondition", "question")
        )
        if not (has_description or always or triggers):
            rep.error(
                rel,
                "no description, alwaysApply or TTSR trigger: the rule joins no bucket and is not addressable via rule://",
            )

        mode = fm.get("interruptMode")
        if mode is not None and mode not in INTERRUPT_MODES:
            rep.error(rel, f"invalid interruptMode '{mode}' (expected one of {', '.join(sorted(INTERRUPT_MODES))})")

        for key in ("globs", "agents", "scope"):
            value = fm.get(key)
            if value is not None and not isinstance(value, (str, list)):
                rep.warn(rel, f"'{key}' should be a string or a list, not {type(value).__name__}")


def check_agents(root: Path, rep: Report) -> None:
    """reference/omp/task-agent-discovery.md: name and description are required
    and 'main'/'sub' are reserved; the name comes from frontmatter."""
    for path in flat_md_dir(root, "agents", rep, (".md",)):
        rel = rel_of(root, path)
        fm = read_frontmatter(path, rel, rep, required=True)
        if fm is None:
            continue
        name = fm.nonempty_str("name")
        if name is None:
            rep.error(rel, "frontmatter is missing required key 'name' (the definition is invalid without it)")
        else:
            if name.strip().lower() in ("main", "sub"):
                rep.error(rel, f"frontmatter 'name' is '{name}', which is reserved ('main' and 'sub' are rejected)")
            elif name != path.stem:
                rep.warn(rel, f"frontmatter 'name' is '{name}' but the file is '{path.stem}.md'; keep them equal")
        if fm.nonempty_str("description") is None:
            rep.error(rel, "frontmatter is missing required key 'description' (the definition is invalid without it)")


def check_commands(root: Path, rep: Report) -> None:
    """reference/omp/slash-command-internals.md: commands/<name>.md, the name is
    the filename, the description falls back to the first body line."""
    for path in flat_md_dir(root, "commands", rep, (".md",)):
        rel = rel_of(root, path)
        if re.search(r"\s", path.stem):
            rep.error(rel, "command name comes from the filename and is split at the first space, so it cannot contain whitespace")
        fm = read_frontmatter(path, rel, rep, required=False)
        if fm is None:
            rep.warn(rel, "no frontmatter 'description': autocomplete falls back to the first body line, truncated to 60 chars")
            continue
        if fm.nonempty_str("description") is None:
            rep.warn(rel, "no frontmatter 'description': autocomplete falls back to the first body line, truncated to 60 chars")
        side = fm.get("side")
        if side is not None and side is not True:
            rep.warn(rel, f"'side' must be the boolean true to route as a /btw side question; '{side}' does not count")


def check_prompts(root: Path, rep: Report) -> None:
    """The vendored OMP docs do not specify the prompt-template format (see
    docs/prompts.md), so only structural rules are enforced here."""
    for path in flat_md_dir(root, "prompts", rep, (".md",)):
        rel = rel_of(root, path)
        fm = read_frontmatter(path, rel, rep, required=False)
        if fm is None or fm.nonempty_str("description") is None:
            rep.warn(rel, "no frontmatter 'description' (the prompt-template format is not specified; see docs/prompts.md)")


def _https_problem(url: str) -> str | None:
    """Why `url` is not a plain https URL the launcher would clone, or None when it is (plugins.py
    _check_https): https:// only, no credentials in the host part, no `..` anywhere."""
    if not url.startswith("https://"):
        return "must be a plain https:// URL (no git://, http:// or ssh)"
    host = url[len("https://"):].split("/", 1)[0]
    if "@" in host:
        return "carries credentials; a credential never enters a sandbox"
    if not host or host.startswith(".") or ".." in url:
        return "is not a plain https URL"
    return None


def _check_npm_and_repo(data: dict, rel: str, rep: Report) -> None:
    """[[npm]] and [[repo]] entries, by the launcher's rules: every key known, the required ones present,
    an exact npm version, an https URL without credentials, a 40-character ref, and names that are unique
    across both kinds (each repo is checked out into a directory of that name, beside node_modules/)."""
    seen: dict[str, str] = {}
    for kind in ("npm", "repo"):
        entries = data.get(kind, [])
        if not isinstance(entries, list):
            rep.error(rel, f"'{kind}' must be a list of [[{kind}]] tables")
            continue
        for index, entry in enumerate(entries, start=1):
            label = f"{kind} #{index}"
            if not isinstance(entry, dict):
                rep.error(rel, f"{label}: not a table")
                continue
            name = entry.get("name")
            if isinstance(name, str) and name:
                label = f"{kind} '{name}'"
            for key in PLUGIN_REQUIRED[kind]:
                value = entry.get(key)
                if not isinstance(value, str) or not value.strip():
                    rep.error(rel, f"{label}: missing required key '{key}'")
            for key in entry:
                if key not in PLUGIN_SECTIONS[kind]:
                    # An error, as for the launcher: a typo'd key is an entry with a value missing.
                    rep.error(rel, f"{label}: unknown key '{key}' (allowed: {', '.join(PLUGIN_SECTIONS[kind])})")
            if not isinstance(name, str) or not name:
                continue
            if name in seen:
                rep.error(rel, f"{label}: duplicate name (already a {seen[name]} entry)")
            seen[name] = kind
            if kind == "npm":
                if not NPM_NAME_RE.match(name):
                    rep.error(rel, f"{label}: '{name}' is not an npm package name ('pkg' or '@scope/pkg')")
                version = entry.get("version")
                if isinstance(version, str) and version and not NPM_VERSION_RE.match(version):
                    rep.error(rel, f"{label}: version '{version}' must be exact (1.2.3), not a range or a tag")
                continue
            if name == "node_modules" or not REPO_NAME_RE.match(name):
                rep.error(rel, f"{label}: name must be a plain directory name (letters, digits, '.', '_', '-'), "
                               "and not 'node_modules'")
            url = entry.get("url")
            if isinstance(url, str) and url:
                problem = _https_problem(url)
                if problem is not None:
                    rep.error(rel, f"{label}: url '{url}' {problem}")
            ref = entry.get("ref")
            if isinstance(ref, str) and ref and not SHA1_RE.match(ref):
                rep.error(rel, f"{label}: ref '{ref}' must be a 40-character lowercase commit sha, not a branch or tag")
            ext = entry.get("extension_dir")
            if ext is None:
                continue
            # The launcher's rule (plugins.py _repo): joined onto the clone, so it must stay inside it. "." is
            # the default and nested paths are fine; an absolute path, a leading `..` or anything normpath
            # would rewrite (`a/../..`, `a//b`, `a/..`) is refused.
            if not isinstance(ext, str) or not ext.strip():
                rep.error(rel, f"{label}: extension_dir must be a non-empty string")
            elif ext.startswith("/") or ext.split("/")[0] == ".." or os.path.normpath(ext) != ext:
                rep.error(rel, f"{label}: extension_dir '{ext}' must be a plain relative path inside the repo")


def check_plugins(root: Path, rep: Report) -> None:
    """plugins.toml is declarative only: agentbox installs these. Names and ids
    follow reference/omp/marketplace.md, "Naming rules"; a ref must be a pinned
    commit sha because marketplace catalogs are mutable."""
    path = root / "plugins.toml"
    rel = "plugins.toml"
    if not path.is_file():
        rep.error(rel, "missing (declare plugins here even if the list is empty)")
        return
    try:
        with path.open("rb") as handle:
            data = tomllib.load(handle)
    except (OSError, tomllib.TOMLDecodeError) as exc:
        rep.error(rel, f"does not parse as TOML: {exc}")
        return

    for key in data:
        if key not in PLUGIN_SECTIONS:
            # An error, as for the launcher: a misspelt section is a set of entries nothing installs.
            rep.error(rel, f"unknown section [[{key}]] (only [[plugin]], [[npm]] and [[repo]] tables are read)")

    _check_npm_and_repo(data, rel, rep)
    check_plugin_catalogs(data, rel, rep)

    entries = data.get("plugin", [])
    if not isinstance(entries, list):
        rep.error(rel, "'plugin' must be a list of [[plugin]] tables")
        return

    seen: set[str] = set()
    for index, entry in enumerate(entries, start=1):
        label = f"plugin #{index}"
        if not isinstance(entry, dict):
            rep.error(rel, f"{label}: not a table")
            continue
        plugin_id = entry.get("id")
        if isinstance(plugin_id, str) and plugin_id:
            label = f"plugin '{plugin_id}'"
        for key in ("id", "marketplace", "source", "ref"):
            value = entry.get(key)
            if not isinstance(value, str) or not value.strip():
                rep.error(rel, f"{label}: missing required key '{key}'")
        for key in entry:
            if key not in PLUGIN_SECTIONS["plugin"]:
                rep.error(rel, f"{label}: unknown key '{key}' (allowed: {', '.join(PLUGIN_SECTIONS['plugin'])})")

        if not isinstance(plugin_id, str) or "@" not in plugin_id:
            if isinstance(plugin_id, str) and plugin_id:
                rep.error(rel, f"{label}: id must be '<name>@<marketplace>'")
            continue
        if plugin_id in seen:
            rep.error(rel, f"{label}: duplicate id")
        seen.add(plugin_id)

        name, _, marketplace = plugin_id.partition("@")
        if len(plugin_id) > 128:
            rep.error(rel, f"{label}: id is {len(plugin_id)} characters, over the 128-character limit")
        for part, what in ((name, "plugin name"), (marketplace, "marketplace name")):
            if not PLUGIN_NAME_RE.match(part) or not re.match(r"[A-Za-z0-9]$", part[-1:]):
                rep.error(
                    rel,
                    f"{label}: invalid {what} '{part}' (ASCII letters, digits, '-' and '.', starting and ending with a letter or digit)",
                )
            elif len(part) > 64:
                rep.error(rel, f"{label}: {what} '{part}' is {len(part)} characters, over the 64-character limit")

        declared = entry.get("marketplace")
        if isinstance(declared, str) and declared and declared != marketplace:
            rep.error(rel, f"{label}: marketplace is '{declared}' but the id says '{marketplace}'")

        source = entry.get("source")
        if isinstance(source, str) and source and not SHORTHAND_RE.match(source):
            problem = _https_problem(source)
            if problem is not None:
                rep.error(rel, f"{label}: source '{source}' is neither GitHub shorthand 'owner/repo' nor a plain "
                               f"https:// URL ({problem})")

        ref = entry.get("ref")
        if isinstance(ref, str) and ref and not SHA1_RE.match(ref):
            rep.error(rel, f"{label}: ref '{ref}' must be a 40-character lowercase commit sha, not a branch or tag")


def check_containerfile(root: Path, rep: Report) -> None:
    """The optional Containerfile against the agentbox contract (check_containerfile_rules, with ab passing
    the current agentbox-omp tag as BASE)."""
    path = root / "Containerfile"
    rel = "Containerfile"
    if not path.is_file():
        return  # optional
    text = path.read_text(encoding="utf-8", errors="replace")
    check_containerfile_rules(text, rel, rep, "agentbox-omp")


def check_hygiene(root: Path, rep: Report) -> None:
    """No symlinks (they would not survive a read-only mount and
    can escape the profile) and nothing over 1 MB in tracked paths; a name
    matching SECRET_PATTERNS, or named secrets, is an error anywhere, .dev/
    included; .dev/ is otherwise skipped, because it is gitignored and never
    deployed."""
    dev_dir = root / ".dev"

    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        here = Path(dirpath)
        if here == root:
            dirnames[:] = [d for d in dirnames if d != ".git"]
        dirnames.sort()
        in_dev = here == dev_dir or dev_dir in here.parents
        for name in dirnames:
            entry = here / name
            if name == SECRETS_NAME:
                rep.error(rel_of(root, entry), "a directory named secrets/: agentbox masks it whole; keys never "
                                               "live in the profile")
                continue
            if entry == dev_dir or in_dev:
                continue
            # os.walk(followlinks=False) never descends into it, so this one report covers its contents.
            if entry.is_symlink():
                rep.error(rel_of(root, entry), "symlink (the profile is mounted read-only; keep real directories)")
        for name in sorted(filenames):
            entry = here / name
            rel = rel_of(root, entry)

            # Secret-looking names are an error anywhere, .dev/ included.
            secret = secret_pattern(name)
            if name == SECRETS_NAME:
                secret = SECRETS_NAME
            if secret is not None:
                rep.error(rel, f"name matches '{secret}': secrets and keys never live in the profile")
                continue
            if in_dev:
                continue

            if entry.is_symlink():
                rep.error(rel, "symlink (the profile is mounted read-only; keep real files)")
                continue
            try:
                size = entry.stat().st_size
            except OSError as exc:
                rep.error(rel, f"cannot stat: {exc}")
                continue
            if size > MAX_FILE_BYTES:
                rep.error(rel, f"{size} bytes, over the {MAX_FILE_BYTES}-byte limit")


# --- seed/ -----------------------------------------------------------------

SEED_DIR = "seed"


def check_seed(root: Path, rep) -> None:
    """`seed/`: keyless copies of the files agentbox reads from ~/.config/agentbox/<agent>/ (OMP: models.yml,
    config.yml, mcp.json), which `build.sh deploy` installs when the live one is missing.
    Files only, and never a credential: agentbox refuses any `apiKey` in the model seed outright, and the
    rest are mounted read-only into every session, where the agent can read them. A `$VAR` reference and an
    empty or `none` value are not credentials."""
    seed = root / SEED_DIR
    if not seed.exists():
        return
    if not seed.is_dir():
        rep.error(SEED_DIR, "must be a directory of seed files")
        return
    for entry in sorted(seed.iterdir(), key=lambda p: p.name):
        rel = f"{SEED_DIR}/{entry.name}"
        if entry.is_symlink():
            rep.error(rel, "is a symlink; deploy refuses it (keep a real file in seed/)")
            continue
        if entry.is_dir():
            rep.error(rel, "seed/ holds files only: agentbox reads flat files from ~/.config/agentbox/<agent>/")
            continue
        try:
            text = entry.read_text(encoding="utf-8", errors="replace")
        except OSError as exc:
            rep.error(rel, f"cannot read: {exc}")
            continue
        check_seed_text(entry.name, text, rel, rep)


# --- entry point ------------------------------------------------------------


def list_plugins(root: Path) -> int:
    """`build.sh status` reads this: one 'name source ref' line per entry of every kind, so the list is what
    agentbox installs: [[plugin]] as 'id source sha', [[npm]] as 'name npm version', [[repo]] as 'name url sha'."""
    path = root / "plugins.toml"
    if not path.is_file():
        return 0
    try:
        with path.open("rb") as handle:
            data = tomllib.load(handle)
    except (OSError, tomllib.TOMLDecodeError) as exc:
        print(f"plugins.toml: does not parse as TOML: {exc}", file=sys.stderr)
        return 1
    columns = {"plugin": ("id", "source", "ref"), "npm": ("name", None, "version"), "repo": ("name", "url", "ref")}
    for kind, (first, second, third) in columns.items():
        entries = data.get(kind, [])
        if not isinstance(entries, list):
            continue
        for entry in entries:
            if isinstance(entry, dict):
                print(entry.get(first, "?"), entry.get(second, "?") if second else "npm", entry.get(third, "?"))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument(
        "--root",
        default=str(Path(__file__).resolve().parent.parent),
        help="profile directory to check (default: this repository)",
    )
    parser.add_argument(
        "--list-plugins",
        action="store_true",
        help="print 'id source ref' for each declared plugin instead of checking",
    )
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    if not root.is_dir():
        print(f"{args.root}: not a directory", file=sys.stderr)
        return 1

    if args.list_plugins:
        return list_plugins(root)

    rep = Report()
    check_top_level(root, rep)
    check_load_directories(root, rep)
    check_skills(root, rep)
    check_rules(root, rep)
    check_prompts(root, rep)
    check_agents(root, rep)
    check_commands(root, rep)
    check_plugins(root, rep)
    check_containerfile(root, rep)
    check_seed(root, rep)
    check_hygiene(root, rep)

    rep.emit()
    sys.stdout.flush()
    if rep.errors or rep.warnings:
        print(f"{rep.errors} error(s), {rep.warnings} warning(s)", file=sys.stderr)
    return 1 if rep.errors else 0


if __name__ == "__main__":
    sys.exit(main())
