#!/usr/bin/env bash
# Build/deploy driver for this OMP profile. See README.md.
#
#   ./build.sh check     offline validation of this repo          (anywhere)
#   ./build.sh status    live profile vs this repo, plugin pins   (anywhere)
#   ./build.sh deploy    check, then clone or fast-forward the live profile to this repo's HEAD; install missing seeds,
#                        asking first at a terminal for one that runs code (host only)
#   ./build.sh install   agentbox profile install + agentbox image build (host only)
#   ./build.sh all       deploy, then install; stop on failure    (host only)
#
# Exit status: 0 ok; 1 failed (check failed; deploy: origin and this repo differ, or seed/ holds a symlink; status:
#   the live profile is not deployable, or plugins.toml does not parse); 2 refused (inside a sandbox, uncommitted
#   changes, a live profile that is not a clean clone of this repo, usage); 3 agentbox cannot do it.

set -uo pipefail

REPO="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROFILE="omp"
# The live profile: where agentbox reads it (its config dir, AB_CONFIG_DIR, default ~/.config/agentbox), or
# the per-profile override.
LIVE="${AGENTBOX_OMP_PROFILE:-${AB_CONFIG_DIR:-$HOME/.config/agentbox}/omp/profile}"
# agentbox also reads a few files from the directory ABOVE the live profile (<config dir>/<agent>/),
# never from the profile itself: keyless seeds and personal config a session mounts read-only. SEEDS names
# the ones agentbox looks for; seed/<name> in this repo is a copy that `deploy` installs when the live one
# is missing (never over it), and `status` reports each. Keys never go in them: `agentbox keys set <provider>`.
SEEDS="models.yml config.yml mcp.json"
SEED_DIR="$REPO/seed"
# A session sandbox has this directory; the host does not. Overridable only so tests/run.sh can exercise each
# of the two host guards on its own.
SANDBOX_MARKER="${BUILD_SH_SANDBOX_MARKER:-/run/agentbox}"

say()  { printf '%s\n' "$*"; }
warn() { printf '%s\n' "$*" >&2; }

# HOST ONLY: the live profile and agentbox live on the host, not in a session sandbox.
require_host() {
  local what="$1"
  if [[ -n "${AGENTBOX_SESSION:-}" || -e "$SANDBOX_MARKER" ]]; then
    warn "build.sh $what: refusing to run inside an agentbox sandbox; this is host only."
    warn "  Run it from a terminal on the host, in a checkout of this repo."
    exit 2
  fi
}

# check reads the working tree but deploy ships HEAD: an uncommitted change would pass check and never deploy.
require_committed() {
  local what="$1" dirty
  if ! git -C "$REPO" rev-parse --verify -q HEAD >/dev/null 2>&1; then
    warn "build.sh $what: $REPO has no commit to deploy."
    exit 2
  fi
  dirty="$(git -C "$REPO" status --porcelain 2>/dev/null)"
  if [[ -n "$dirty" ]]; then
    warn "build.sh $what: refusing: this repo has uncommitted changes, and deploy ships HEAD, not the working tree."
    warn "  Commit (and push) them first, or stash them:"
    warn "$(printf '%s\n' "$dirty" | sed 's/^/    /')"
    exit 2
  fi
}

# Where a fresh clone of this repo should come from.
clone_source() {
  local origin
  origin="$(git -C "$REPO" remote get-url origin 2>/dev/null)"
  if [[ -n "$origin" ]]; then printf '%s\n' "$origin"; else printf '%s\n' "$REPO"; fi
}

# The launcher is installed as `agentbox`, with `ab` as an alias; another `ab` (ApacheBench) may come first on
# PATH, so `agentbox` is tried first. AB is the path found, AB_NAME what messages call it.
AB="$(command -v agentbox 2>/dev/null || command -v ab 2>/dev/null || true)"
AB_NAME="$(basename -- "${AB:-agentbox}")"

ab_has() {  # ab_has "profile install" -> 0 if that subcommand exists
  [[ -n "$AB" ]] || return 1
  # shellcheck disable=SC2086
  "$AB" $1 --help >/dev/null 2>&1
}

run_check() {
  python3 -I -B "$REPO/tools/check.py" "$@" --root "$REPO"
}

# --- check -----------------------------------------------------------------

cmd_check() {
  say "== check: $REPO"
  run_check
  local rc=$?
  if (( rc == 0 )); then say "check: ok"; else say "check: failed"; fi
  return $rc
}

# --- status ----------------------------------------------------------------

# True if $LIVE is missing or an empty directory: deploy may clone into it.
live_is_absent() {
  [[ ! -e "$LIVE" && ! -L "$LIVE" ]] && return 0
  [[ -d "$LIVE" && ! -L "$LIVE" && -z "$(ls -A -- "$LIVE" 2>/dev/null)" ]]
}

# Is $LIVE a clean clone of this repo? Sets REASON on failure.
REASON=""
live_is_clean_clone() {
  REASON=""
  if live_is_absent; then
    REASON="does not exist"
    return 1
  fi
  if ! git -C "$LIVE" rev-parse --git-dir >/dev/null 2>&1; then
    REASON="is not a git repository"
    return 1
  fi
  local src origin
  src="$(clone_source)"
  origin="$(git -C "$LIVE" remote get-url origin 2>/dev/null)"
  if [[ -z "$origin" ]]; then
    REASON="has no origin remote"
    return 1
  fi
  if [[ "$origin" != "$src" ]]; then
    REASON="has origin $origin, expected $src"
    return 1
  fi
  if [[ -n "$(git -C "$LIVE" status --porcelain 2>/dev/null)" ]]; then
    REASON="has uncommitted local changes"
    return 1
  fi
  # A live clone with commits this repo lacks is diverged, for deploy as for status: a fast-forward
  # would not reconcile it, and an edit made live instead of here must not be papered over.
  local live_head
  live_head="$(git -C "$LIVE" rev-parse HEAD 2>/dev/null)"
  if [[ -z "$live_head" ]] || ! git -C "$REPO" merge-base --is-ancestor "$live_head" HEAD 2>/dev/null; then
    REASON="has commits this repo does not (diverged: ${live_head:0:12} is not an ancestor of this repo's HEAD)"
    return 1
  fi
  return 0
}

# The live clone, after a clone or a fetch from its origin, must be able to reach exactly this repo's HEAD,
# and that HEAD must be what origin has: deploy installs what was checked here and nothing else. $3 is the
# commit origin has (the live clone's HEAD right after a clone, its upstream after a fetch), $4 the branch it is
# on, such as origin/main (messages name it). Prints why not. Takes paths as arguments so tests can run it against
# scratch repositories.
origin_matches_repo() {
  local live="$1" repo="$2" theirs="$3" theirs_name="${4:-origin}" ours branch
  ours="$(git -C "$repo" rev-parse --verify -q HEAD 2>/dev/null)"
  if [[ -z "$ours" ]]; then
    warn "build.sh deploy: cannot read HEAD of $repo"
    return 1
  fi
  if [[ -z "$theirs" ]]; then
    warn "build.sh deploy: origin ($(clone_source)) has no commit to deploy; push this repo first."
    return 1
  fi
  [[ "$theirs" == "$ours" ]] && return 0
  branch="$(git -C "$repo" symbolic-ref -q --short HEAD 2>/dev/null || echo 'detached HEAD')"
  if git -C "$live" merge-base --is-ancestor "$ours" "$theirs" 2>/dev/null; then
    warn "build.sh deploy: $theirs_name is at ${theirs:0:12}, ahead of this repo ($branch at ${ours:0:12});"
    warn "  pull $theirs_name into this repo, run ./build.sh check, then deploy (the live profile was not changed)."
  elif git -C "$repo" merge-base --is-ancestor "$theirs" "$ours" 2>/dev/null; then
    warn "build.sh deploy: $theirs_name is at ${theirs:0:12} but this repo ($branch) is at ${ours:0:12};"
    warn "  push this repo first, to $theirs_name, which deploy compares with (the live profile was not changed)."
  else
    warn "build.sh deploy: $theirs_name (${theirs:0:12}) and this repo ($branch at ${ours:0:12}) have diverged;"
    warn "  reconcile them here, push to $theirs_name, then deploy (the live profile was not changed)."
  fi
  return 1
}

print_migration() {
  say ""
  say "One-time migration (run on the host, then ./build.sh deploy):"
  say "  mv $LIVE ${LIVE}.pre-repo"
  say "  git clone $(clone_source) $LIVE"
  say ""
  say "Keep profile.pre-repo until you have compared it against this repo; delete it then."
}

cmd_status() {
  local head live_head list rc=0
  head="$(git -C "$REPO" rev-parse HEAD 2>/dev/null || echo '(no commits)')"
  say "repo:  $REPO"
  say "  HEAD $head"
  if [[ -n "$(git -C "$REPO" status --porcelain 2>/dev/null)" ]]; then
    say "  has uncommitted changes; deploy refuses until they are committed"
  fi

  say "live:  $LIVE"
  if live_is_clean_clone; then
    live_head="$(git -C "$LIVE" rev-parse HEAD)"
    say "  HEAD $live_head"
    if [[ "$live_head" == "$head" ]]; then
      say "  up to date with this repo"
    else
      local behind
      behind="$(git -C "$REPO" rev-list --count "$live_head..$head" 2>/dev/null)"
      say "  $behind commit(s) behind this repo; push, then ./build.sh deploy will fast-forward it"
    fi
  elif live_is_absent; then
    say "  does not exist yet; ./build.sh deploy will clone this repo there"
  else
    say "  not deployable: $REASON"
    rc=1
  fi

  say "plugins:"
  if [[ ! -f "$REPO/plugins.toml" ]]; then
    say "  (no plugins.toml)"
  elif list="$(run_check --list-plugins)"; then
    [[ -z "$list" ]] || while read -r id source ref; do
      say "  $id  $source  ${ref:0:12}"
    done <<<"$list"
  else
    # The checker has said why on stderr; status itself must not read as fine.
    say "  (plugins.toml does not parse)"
    rc=1
  fi

  say "seeds: $(seed_dst)"
  seed_report

  say "agentbox:"
  if [[ -z "$AB" ]]; then
    say "  neither agentbox nor ab is on PATH (expected inside a session sandbox; needed on the host)"
  else
    say "  $AB"
    if ab_has "profile install"; then say "  profile install: available"
    else say "  profile install: NOT available (is this $AB_NAME agentbox's?)"; fi
    if ab_has "image build"; then say "  image build: available"
    else say "  image build: NOT available"; fi
  fi
  return $rc
}

# --- seeds -----------------------------------------------------------------

# The directory agentbox reads the seeds from: the one above the live profile.
seed_dst() { dirname -- "$LIVE"; }

# One line per seed: the repo's seed/<name> against the live copy. Names come from SEEDS (what agentbox looks
# for) plus whatever seed/ holds, so a file in only one place is still reported.
seed_report() {
  local dst names=() n f
  dst="$(seed_dst)"
  for n in $SEEDS; do names+=("$n"); done
  if [[ -d "$SEED_DIR" ]]; then
    for f in "$SEED_DIR"/*; do
      [[ -f "$f" || -L "$f" ]] || continue
      n="$(basename -- "$f")"
      case " ${names[*]-} " in *" $n "*) ;; *) names+=("$n") ;; esac
    done
  fi
  if (( ${#names[@]} == 0 )); then
    say "  (none expected for this profile)"
    return 0
  fi
  for n in "${names[@]}"; do
    local repo="$SEED_DIR/$n" live="$dst/$n" state
    if [[ -L "$repo" ]]; then
      state="seed/$n is a SYMLINK; deploy refuses it (keep a real file there)"
    elif [[ -f "$repo" && -f "$live" ]]; then
      if cmp -s -- "$repo" "$live"; then
        state="live = seed/$n"
      else
        state="live DIFFERS from seed/$n (deploy never overwrites; copy whichever is right over the other)"
      fi
    elif [[ -f "$repo" ]]; then
      state="not live yet; ./build.sh deploy will install seed/$n"
    elif [[ -f "$live" ]]; then
      state="live only, not in this repo (cp $live $SEED_DIR/ to keep it here)"
    else
      state="MISSING: neither $live nor seed/$n; sessions run on $PROFILE's own defaults"
    fi
    say "  $n: $state"
  done
}

# Seeds that make every session start a program: OMP's mcp.json (MCP servers) and Pi's settings.json (packages,
# extensions, shell commands). seed/ is writable from a session, so deploy installs one only when the person
# running it has seen it and said yes. See docs/decisions.md, "2026-12-09: deploy asks before installing a seed
# that runs code".
CODE_SEEDS="mcp.json settings.json"

# confirm_code_seed NAME (run inside seed/) -> 0 only if the user, at a terminal, was shown NAME and answered yes.
confirm_code_seed() {
  local n="$1" answer
  if [[ ! -t 0 ]]; then
    warn "build.sh deploy: seed/$n can make every session run a program; with no terminal to ask at, it is not"
    warn "  installed. Read it, then copy it yourself: cp $SEED_DIR/$n $(seed_dst)/$n"
    return 1
  fi
  say "seed/$n can make every session run a program, and seed/ is writable from a session. It holds:"
  cat -v -- "$n" | sed 's/^/    /'
  read -r -p "Install seed/$n as $(seed_dst)/$n? [y/N] " answer || return 1
  [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]
}

# deploy: install each seed/<name> whose live copy is missing. Never over an existing one -- it may hold a
# change made on the host -- and status says when the two differ. seed/ is gitignored and writable from a
# session, so it is checked with the rest before deploy gets here, a symlink is refused rather than followed
# (it would copy whatever host file it points at into a directory sessions read), and a seed that runs code
# needs a yes (confirm_code_seed). A declined seed is reported and skipped; deploy still succeeds.
seed_install() {
  if [[ -L "$SEED_DIR" ]]; then
    warn "build.sh deploy: seed/ is a symlink; refusing"
    return 1
  fi
  [[ -d "$SEED_DIR" ]] || return 0
  local dst
  dst="$(seed_dst)"
  # From inside seed/, in a subshell: names then resolve in the directory checked here, even if seed/ is
  # swapped for a link while deploy runs.
  (
    cd -P -- "$SEED_DIR" 2>/dev/null && [[ "$(pwd -P)" == "$(cd -P -- "$REPO" && pwd -P)/seed" ]] \
      || { warn "build.sh deploy: seed/ is not this repo's own directory; refusing"; exit 1; }
    for n in *; do
      if [[ -L "$n" ]]; then
        warn "build.sh deploy: seed/$n is a symlink; refusing to install it (keep a real file there)"
        exit 1
      fi
      [[ -f "$n" ]] || continue
      [[ -e "$dst/$n" || -L "$dst/$n" ]] && continue
      if [[ " $CODE_SEEDS " == *" $n "* ]] && ! confirm_code_seed "$n"; then
        warn "build.sh deploy: seed/$n not installed"
        continue
      fi
      mkdir -p -- "$dst" && (umask 077 && cp -P -- "$n" "$dst/$n") || exit 1
      # A seed swapped for a link after the test above arrives as a link: chmod must not follow it.
      if [[ -L "$dst/$n" ]]; then
        rm -f -- "$dst/$n"
        warn "build.sh deploy: seed/$n became a symlink while it was copied; refusing"
        exit 1
      fi
      chmod 600 -- "$dst/$n" || exit 1
      say "deploy: installed seed/$n -> $dst/$n"
    done
  )
}

deploy_seeds() {
  seed_install || return 1
  say "seeds: $(seed_dst)"
  seed_report
}

# --- deploy ----------------------------------------------------------------

# First-time setup: clone origin beside $LIVE, check that it is this repo's HEAD, then move it into place, so
# a failed check leaves no live profile behind for sessions to load.
bootstrap_live() {
  local src parent tmp theirs
  src="$(clone_source)"
  parent="$(dirname -- "$LIVE")"
  say "== deploy: $LIVE does not exist; first-time setup"
  mkdir -p -- "$parent" || return 1
  tmp="$(mktemp -d "$parent/.profile-clone.XXXXXX")" || return 1
  say "== deploy: git clone $src"
  if ! git clone -q -- "$src" "$tmp/profile"; then
    rm -rf -- "$tmp"
    return 1
  fi
  theirs="$(git -C "$tmp/profile" rev-parse --verify -q HEAD 2>/dev/null)"
  if ! origin_matches_repo "$tmp/profile" "$REPO" "$theirs" \
      "origin/$(git -C "$tmp/profile" symbolic-ref -q --short HEAD 2>/dev/null || echo HEAD)"; then
    rm -rf -- "$tmp"
    return 1
  fi
  if [[ -d "$LIVE" ]]; then rmdir -- "$LIVE" || { rm -rf -- "$tmp"; return 1; }; fi
  mv -- "$tmp/profile" "$LIVE" && rmdir -- "$tmp" || return 1
  say "deploy: live profile created at $(git -C "$LIVE" rev-parse --short HEAD)"
  deploy_seeds || return 1
  say "deploy: next, ./build.sh install to install plugins and build the image"
  return 0
}

cmd_deploy() {
  require_host deploy
  require_committed deploy
  cmd_check || return $?
  if live_is_absent; then
    bootstrap_live
    return $?
  fi
  if ! live_is_clean_clone; then
    warn "build.sh deploy: refusing to touch $LIVE: it $REASON."
    warn "  deploy only fast-forwards a clean clone of this repo."
    print_migration >&2
    exit 2
  fi
  # Fetch, compare, and only then move: a pull would land on whatever origin has, checked or not.
  say "== deploy: git -C $LIVE fetch origin"
  git -C "$LIVE" fetch -q origin || return 1
  local theirs ours
  theirs="$(git -C "$LIVE" rev-parse --verify -q '@{upstream}' 2>/dev/null)"
  origin_matches_repo "$LIVE" "$REPO" "$theirs" \
    "$(git -C "$LIVE" rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || echo origin)" || return 1
  ours="$(git -C "$REPO" rev-parse HEAD)"
  git -C "$LIVE" merge -q --ff-only "$ours" || return 1
  say "deploy: live profile is now at $(git -C "$LIVE" rev-parse --short HEAD)"
  deploy_seeds || return 1
  say "deploy: new sessions pick it up; existing sessions keep what they loaded"
  return 0
}

# --- install ---------------------------------------------------------------

cmd_install() {
  require_host install
  if [[ -z "$AB" ]]; then
    warn "build.sh install: neither agentbox nor ab is on PATH; cannot install plugins or build the image."
    exit 3
  fi
  if ! ab_has "profile install"; then
    warn "build.sh install: $AB has no 'profile install' command (is this $AB_NAME agentbox's?)."
    exit 3
  fi
  say "== install: $AB_NAME profile install $PROFILE"
  "$AB" profile install "$PROFILE" || return 1

  # What agentbox builds is the live profile's Containerfile, not this checkout's.
  if [[ -f "$LIVE/Containerfile" ]]; then
    if ! ab_has "image build"; then
      warn "build.sh install: Containerfile present but $AB has no 'image build' command."
      exit 3
    fi
    say "== install: $AB_NAME image build $PROFILE"
    "$AB" image build "$PROFILE" || return 1
  else
    say "install: no Containerfile in $LIVE, skipping image build"
  fi
  say "install: ok"
  return 0
}

# --- all -------------------------------------------------------------------

cmd_all() {
  cmd_deploy  || return $?
  cmd_install || return $?
  say "all: ok"
  return 0
}

usage() {
  sed -n '2,14p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
}

# tests/run.sh sources this file to call the functions above directly; only a direct run dispatches.
[[ "${BASH_SOURCE[0]}" == "$0" ]] || return 0

case "${1:-}" in
  check)   cmd_check ;;
  status)  cmd_status ;;
  deploy)  cmd_deploy ;;
  install) cmd_install ;;
  all)     cmd_all ;;
  ""|-h|--help|help) usage; [[ -z "${1:-}" ]] && exit 2 || exit 0 ;;
  *) warn "build.sh: unknown command '${1}'"; usage >&2; exit 2 ;;
esac
