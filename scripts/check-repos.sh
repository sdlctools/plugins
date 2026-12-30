#!/usr/bin/env bash
# check-repos.sh — regression checks for how the scripts find the project, in
# projects that hold their repos as git submodules, and proof that a
# single-repo project sees no change.
#
#   1. jst_root (posix/_jst_root.sh) resolves the project root from every place
#      a skill can run: the root, a subfolder, a member submodule, a nested
#      submodule, a linked worktree and its members, a project vendored into an
#      unrelated repo, and outside any repo.
#   2. The single-repo regression: statuscheck's table from this checkout must
#      match the one from the commit this branch is based on — for a plain repo
#      and for a repo whose only submodule is vendored, each in the main
#      checkout and in a linked worktree — except for the `repo_strategy |
#      INFO | single` row, which must appear exactly once: added when the base
#      predates it (JST-322), unchanged once it has it. Submodules support must not
#      change anything else for a project that doesn't use it. Likewise the two
#      stack rows a project without a stack prints (`stack_doc | INFO | no …`,
#      `stack | INFO | no …`, onboarding slice 3): each exactly once, added when
#      the base predates them. A base from before
#      JST-331 (statuscheck still logging gh in) also may differ on the three gh
#      rows and the gh_auth remedy, which that change rewrote.
#      On Windows (the win/ port, --ports) the story_machine row too, exactly
#      once (JSW-93).
#   3. repos.sh (strategy, list) against golden output, and the statuscheck
#      rows built from it, on a parent with members, a pinned submodule, an
#      uninitialized member and invalid MEMBERS values (stack.d/stack.conf, JSW-151); on Windows
#      (STATUSCHECK_FORCE_OS=windows: repos.sh has no win/ twin, JSW-93), the
#      story_machine row and the members left unchecked.
#   4–5. prs and land's refusals; provision, sync, push, open-prs and
#      remove-check, with a fake gh and real git.
#   6. conflicts (JSW-32): dry-run merges against the base and between two
#      issue branches, a git too old for merge-tree, and the gitlink case: a
#      pointer both sides moved, a conflict only when neither contains the
#      other; resolutions and since (JSW-33).
#   7. the story base (JSW-72): a story's feature, its branches set up as cut
#      leaves them, reads the story's branch as every repo's base: provision
#      cuts from it, open-prs targets it, sync merges it, and provision --add
#      grows the story into a member. gate and plan went with repos.sh's win/
#      twin (JSW-93); cut decides through the story machine, and
#      scripts/check-machine.sh tests it.
#   8. playgrounds (JSW-120): playground (a workspace with a contract stack, its
#      instance recorded by its clone and started by ./stack start, and a single repo; its refusals), diff, to-issue
#      (refusals, then renamed and pushed, members first), and what
#      git worktree remove --force does to a member's unpushed commits.
#   9. deliver (JSW-132): a tool's local branch (the stack plugin's stack/build) pushed and given its PRs from the
#      main checkout, a member it moved first; again (the PRs exist), a new commit, a diverged branch refused under an
#      open PR and replaced once it merged (origin's tip that PR's head), a single repo, and the refusals: any branch
#      but stack/survey and stack/build, a diverged branch no merged or closed PR ended on, nothing to deliver, a
#      non-member's unpushed pointer; and a pointer the base moved, measured from the merge base.
#
# Builds throwaway repos in $TMPDIR with local bare remotes. No credentials,
# and no network beyond what statuscheck's own gh/Jira rows do (GITHUB_PAT_TOKEN
# is blank, as in check-ensure-local-env.sh, so gh is never even started; where
# a fake gh answers instead, the token is a fake one, since gh.sh refuses none).
#
# Usage:  bash scripts/check-repos.sh [--ports] [--sweep [<verb>…]] [--base <ref>]
#           --ports   also run the win/ ports (needs pwsh; skipped when absent):
#                     Get-JstRoot must agree with jst_root, statuscheck.ps1
#                     gets the same old-vs-new regression, and its repo rows
#                     match statuscheck.sh's (off Windows read from
#                     posix/repos.sh, as both ports do; on Windows the
#                     story_machine row). repos.sh itself is POSIX only: its
#                     win/ twin was retired with gate and plan (JSW-93)
#           --sweep   the verdict sweeps alone, instead of the default run (JSW-105,
#                     JSW-108): each git call of a verb failing in turn (vsweep,
#                     csweep). Name verbs to sweep only those: since, resolutions,
#                     remove-check, conflicts (none: every one).
#                     It builds only the fixtures the named verbs' sweeps need; the
#                     default run's checks on that path still run, as silent
#                     guards (a sweep on a broken fixture proves nothing).
#                     SWEEP_SHARD=k/n runs only the calls whose number is k
#                     modulo n, as check-machine.sh's. Minutes per verb (measured
#                     locally, JSW-108: conflicts 1 min 23 s, the rest under a
#                     minute), so not in the default run (1 min 16 s, JSW-93): CI's
#                     repos-sweep matrix runs one job per verb (validator.yml). A
#                     run that changed a verb sweeps only that verb (AGENTS.md).
#                     Each verb's sweep cases are declared (SWEEP_CASES, the one
#                     list; JSW-112): every case of a verb asked for (each named
#                     one, or every one) not reached fails the run, naming
#                     it (its line sat in no block the run went through;
#                     JSW-109 caught only a verb with none), and so does a case
#                     reached but not declared, or reached twice. A shard counts
#                     as having run a case once it reaches its line. A sweep whose
#                     healthy run counted no git call (a broken fixture, a counter
#                     that didn't record) fails, naming it. The default run checks
#                     that validator.yml's repos-sweep matrix has the declared verbs
#           --base    the commit to compare statuscheck against (default: the
#                     merge base of HEAD and origin/development, else development)
# Exit 0 — every check passed. Exit 1 — at least one failed, named on stdout.
# Exit 2 — a usage error (an unknown argument, verb or SWEEP_SHARD).

set -u
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
SCRIPTS=plugins/jira-sdlc/skills/_shared/scripts
HELPER="$ROOT/$SCRIPTS/posix/_jst_root.sh"
PSHELPER="$ROOT/$SCRIPTS/win/_jst_root.ps1"
PORTS="" BASE="" VSWEEP="" VONLY=""
# The sweeps' cases (JSW-112), `<verb>: <label>`, one per vsweep/csweep line, the label as that line passes it: the one
# list. The verbs are its own (SWEEP_VERBS), --sweep checks every case of each verb it sweeps against it, and a label
# names one case of its verb (a label used twice fails). A new sweep line is a new line here.
read -r -d '' SWEEP_CASES <<'CASES'
since: approved: the approved commit is the head
since: approved: a clean base merge since
since: resolution-review
since: full: a plain commit since
resolutions: an agent's merge, a hand merge and a clean one
remove-check: everything pushed (safe)
remove-check: a commit pushed nowhere (unpushed)
remove-check: commits on no remote, the head of a merged PR (safe)
conflicts: one migration number under two names, against the base and another branch
conflicts: a migration the merge base has, edited (sensitive)
conflicts: a pointer both sides moved, one containing the other (gitlink)
conflicts: pointers that diverged (conflict)
CASES
SWEEP_VERBS=$(printf '%s\n' "$SWEEP_CASES" | sed 's/: .*//' | awk '!seen[$0]++' | paste -sd' ' -)
while [ $# -gt 0 ]; do
  case "$1" in
    --ports) PORTS=1; shift ;;
    --sweep) VSWEEP=1; shift
             while [ $# -gt 0 ] && [ "${1#-}" = "$1" ]; do
               case " $SWEEP_VERBS " in
                 *" $1 "*) VONLY="${VONLY:+$VONLY }$1"; shift ;;
                 *) echo "check-repos: --sweep: no sweep for '$1' (one of: $SWEEP_VERBS)" >&2; exit 2 ;;
               esac
             done ;;
    --base)  BASE="${2:-}"; shift 2 ;;
    *) echo "check-repos: unknown argument '$1'" >&2; exit 2 ;;
  esac
done
if [ -n "${SWEEP_SHARD:-}" ]; then   # read by the sweeps only: the default run ignores it
  [[ "$SWEEP_SHARD" =~ ^[0-9]+/[0-9]+$ ]] && [ "${SWEEP_SHARD%/*}" -lt "${SWEEP_SHARD#*/}" ] \
    || { echo "check-repos: SWEEP_SHARD='$SWEEP_SHARD' is not k/n with 0 <= k < n" >&2; exit 2; }
fi
if [ -n "$PORTS" ] && ! command -v pwsh >/dev/null 2>&1; then
  echo "check-repos: pwsh not installed — skipping the win/ ports"; PORTS=""
fi

LAB=$(cd "$(mktemp -d)" && pwd -P)   # -P: git reports physical paths
export XDG_CONFIG_HOME="$LAB/xdg-config"   # no machine default profile (JSW-37) reaches the fixtures
cleanup() { rm -rf "$LAB"; }
trap cleanup EXIT

PASS=0; FAIL=0; REACHED=""   # REACHED: the sweep lines this run reached, `<verb>: <label>` (one line per sweep)
# With --sweep, a check that isn't a sweep's own line is a guard on a sweep's fixture (the default run's check, on the
# path that builds it): silent and uncounted when it passes, a failure when it doesn't.
ok() { case "$VSWEEP:$1" in 1:sweep:*|:*) PASS=$((PASS+1)); printf '  ok    %s\n' "$1" ;; esac; }
no() { FAIL=$((FAIL+1)); case "$VSWEEP:$1" in 1:sweep:*|:*) printf '  FAIL  %s\n' "$1" ;; *) printf '  FAIL  a sweep'"'"'s fixture: %s\n' "$1" ;; esac; }
# sw_on <verb…> — with --sweep, any of these verbs' sweeps asked for (every one when none was named); never without it
sw_on() { local x; [ -n "$VSWEEP" ] || return 1; [ -n "$VONLY" ] || return 0
  for x; do case " $VONLY " in *" $x "*) return 0 ;; esac; done; return 1; }
# runs [<verb>…] — does this run go through a block: the default run always; --sweep only when the block builds the
# fixture of one of these verbs' sweeps (none named: the default run's alone)
runs() { [ -z "$VSWEEP" ] && return 0; [ $# -gt 0 ] && sw_on "$@"; }
# shard_skip <i> — SWEEP_SHARD=k/n: call i is another shard's (i modulo n isn't k), as check-machine.sh's
shard_skip() { [ -n "${SWEEP_SHARD:-}" ] && [ $(( $1 % ${SWEEP_SHARD#*/} )) -ne "${SWEEP_SHARD%/*}" ]; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (want '$3', got '$2')"; fi; }
. "$ROOT/scripts/lib/contracts.sh"
dup=$(printf '%s\n' "$SWEEP_CASES" | sort | uniq -d | paste -sd';' -)
[ -z "$dup" ] || no "sweep: SWEEP_CASES declares a case twice (a label names one case of its verb): $dup"
# sw_reached <verb> <label> — this sweep line was reached, whatever SWEEP_SHARD left it to fail
sw_reached() { REACHED="$REACHED$1: $2
"; }
# sw_count <counter file> — the healthy run's call count; none (no file, an empty one, 0) prints 0 and returns 1: a
# fixture that broke before the verb ran, or a counter that didn't record, never a sweep of nothing that passes
sw_count() { local c; c=$(cat "$1" 2>/dev/null)
  case "$c" in ''|0|*[!0-9]*) printf '0'; return 1 ;; esac; printf '%s' "$c"; }   # contract_run: the contract files' cases (check-contracts.sh)
CONTRACT_SHAS=1                       # the fixtures' commits are new each run

# Fixtures — the same shapes as check-ensure-local-env.sh's mkproj/mkmember.
gsub() { git -c protocol.file.allow=always "$@"; }
mkrepo() { # mkrepo <dir> — a committed repo on development, no .jst/
  mkdir -p "$1"; git -C "$1" init -q -b development
  git -C "$1" config user.email t@t; git -C "$1" config user.name t
  echo x > "$1/README.md"; git -C "$1" add README.md; git -C "$1" commit -qm init
}
# mkbranches <dir> [<members>] — commit the repo's stack.d/stack.conf (stack contract 4, JSW-148, JSW-151: the one
# source of a repo's base and production branch, and of a workspace's members; a member's base is its own stack.conf's)
mkbranches() { sconf "$1" "${2:-none}" main; git -C "$1" add stack.d; git -C "$1" commit -qm "stack: stack.conf"; }
# sconf <dir> <members> <production> — write <dir>/stack.d/stack.conf (base development), uncommitted
sconf() {
  mkdir -p "$1/stack.d"
  printf 'MEMBERS=%s\nBASE_BRANCH=development\nPRODUCTION_BRANCH=%s\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' "$2" "$3" > "$1/stack.d/stack.conf"
}
mkproj() { # mkproj <dir> — a repo with .jst/ as jst-install leaves it (untracked), and no branch record
  mkrepo "$1"; mkdir -p "$1/.jst" "$1/src"
  printf 'PROJECT-KEY=XX\n' > "$1/.jst/jira-sdlc-tools.env"
  printf 'jira-sdlc-tools.local.env\n' > "$1/.jst/.gitignore"
  printf 'JIRA_ACCOUNT_URL=example.invalid\nGITHUB_PAT_TOKEN=\n' > "$1/.jst/jira-sdlc-tools.local.env"
}
mkremote() { # mkremote <remotes-dir> <name> [<nested-name>] — a bare repo, optionally holding a submodule
  local r="$1" n="$2"
  mkrepo "$r/seed-$n"; mkbranches "$r/seed-$n"
  if [ -n "${3:-}" ]; then
    gsub -C "$r/seed-$n" submodule add -q "$r/$3.git" "$3"; git -C "$r/seed-$n" commit -qm "add $3"
  fi
  git clone -q --bare "$r/seed-$n" "$r/$n.git"
}
addsub() { # addsub <project> <remote> <path> — add, init, commit (.jst/ stays untracked)
  gsub -C "$1" submodule add -q -b development "$2" "$3"
  gsub -C "$1" submodule update -q --init --recursive
  git -C "$1" commit -qm "add $3"
}
wtsub() { git -C "$1" worktree add -q "$2" -b "$3"; gsub -C "$2" submodule update -q --init --recursive; }

R="$LAB/remotes"; mkdir -p "$R"
mkremote "$R" lib; mkremote "$R" app lib; mkremote "$R" vendored

if runs; then   # sections 1 to 3's checks: no sweep's fixture (not with --sweep)
# --- 1. jst_root ----------------------------------------------------------------
echo "jst_root — the project root from every place a skill can run"

root_sh() { ( cd "$1" && bash -c ". '$HELPER'; jst_root" 2>/dev/null ) || true; }
root_ps() { ( cd "$1" && pwsh -NoProfile -Command ". '$PSHELPER'; Get-JstRoot" 2>/dev/null ) || true; }
expect_root() { # expect_root <label> <run-in> <want>
  is "$1" "$(root_sh "$2")" "$3"
  [ -n "$PORTS" ] && is "$1 (win)" "$(root_ps "$2")" "$3"
}

mkproj "$LAB/single"; mkbranches "$LAB/single"
expect_root "single repo"                      "$LAB/single"     "$LAB/single"
expect_root "single repo, subfolder"           "$LAB/single/src" "$LAB/single"

mkproj "$LAB/c"; addsub "$LAB/c" "$R/app.git" app
expect_root "parent"                           "$LAB/c"          "$LAB/c"
expect_root "member"                           "$LAB/c/app"      "$LAB/c"
expect_root "nested submodule"                 "$LAB/c/app/lib"  "$LAB/c"
mkdir "$LAB/c/app/.jst"
expect_root "member with a .jst/ of its own"   "$LAB/c/app"      "$LAB/c"
rmdir "$LAB/c/app/.jst"

wtsub "$LAB/c" "$LAB/d" feature/XX-1-a   # .jst/ is untracked, so the worktree is born without it
expect_root "worktree member, no .jst/ yet"    "$LAB/d/app"      "$LAB/d"
mkdir "$LAB/d/.jst"
expect_root "worktree"                         "$LAB/d"          "$LAB/d"
expect_root "worktree member"                  "$LAB/d/app"      "$LAB/d"
expect_root "worktree nested submodule"        "$LAB/d/app/lib"  "$LAB/d"

mkrepo "$LAB/outer"; mkremote "$R" proj; addsub "$LAB/outer" "$R/proj.git" proj; mkdir "$LAB/outer/proj/.jst"
expect_root "project vendored into a repo without .jst/" "$LAB/outer/proj" "$LAB/outer/proj"

mkdir -p "$LAB/norepo"
expect_root "outside any git repository"       "$LAB/norepo"     ""

# --- 2. single-repo regression ----------------------------------------------------
echo "statuscheck — single-repo tables match the base, plus repo_strategy if it predates it"

if [ -z "$BASE" ]; then
  BASE=$(git merge-base HEAD origin/development 2>/dev/null || git merge-base HEAD development 2>/dev/null || true)
fi
if [ -z "$BASE" ] || ! git cat-file -e "$BASE^{commit}" 2>/dev/null; then
  no "no base commit to compare against (pass --base <ref>)"
else
  echo "  (comparing against $(git rev-parse --short "$BASE"))"
  mkdir -p "$LAB/old"
  git archive "$BASE" "$SCRIPTS" | tar -x -C "$LAB/old"
  # JST-331 replaced statuscheck's gh login with the per-request gh.sh, which
  # rewords gh_auth (and its remedy) and the two rows skipped behind it. Against
  # a base that still logs in, those differ by design; drop them from both sides.
  if grep -q 'gh auth login --with-token' "$LAB/old/$SCRIPTS/posix/statuscheck.sh"; then
    gh_filt() { grep -vE '^\| (gh_auth|gh_repo_access|current_pr) \||^- `gh_auth`:'; }
  else
    gh_filt() { cat; }
  fi
  # JSW-37 added the credentials row. The fixtures hold no credential at all, so
  # against a base without it the row FAILs, and gh_auth and jira_auth say "fix
  # the credentials row first" — by design; drop those from both sides. (The
  # behaviour with credentials is check-credentials.sh's.)
  if ! grep -q 'row credentials' "$LAB/old/$SCRIPTS/posix/statuscheck.sh"; then
    cred_filt() { grep -vE '^\| (credentials|gh_auth) \||^- `(credentials|gh_auth|jira_auth)`:'; }
  else
    cred_filt() { cat; }
  fi

  # JSW-148 moved the base and production branch from the .jst keys to stack.d/STACK.md (and dropped branch_pair): the
  # fixtures here have no branch record, so against a base that still reads the keys the branch rows differ by design
  # (base_branch FAILs here); drop them from both sides. (The rows with a record are check-credentials.sh's cases.)
  if grep -q 'cfg DEFAULT_BASE_BRANCH' "$LAB/old/$SCRIPTS/posix/statuscheck.sh"; then
    br_filt() { grep -vE '^\| (branch|base_branch|production_branch|branch_pair|parent_branch) \||^- `(base_branch|branch_pair)`:'; }
  else
    br_filt() { cat; }
  fi
  # JSW-151 moved the branches and members to stack.d/stack.conf (stack contract 4) and stopped statuscheck parsing
  # stack.d/STACK.md. The fixtures below hold both (a stack.conf, and a STACK.md with the old line), so a base that
  # predates it reads its branches too; the rows that name their source (branch, base_branch, production_branch,
  # stack_doc) differ by design until the base has it: drop them from both sides.
  if ! grep -q 'stackconf_read' "$LAB/old/$SCRIPTS/posix/_jst_config.sh"; then
    conf_filt() { grep -vE '^\| (branch|base_branch|production_branch|stack_doc) \|'; }
  else
    conf_filt() { cat; }
  fi

  # Each run gets a freshly built fixture at the same path: statuscheck
  # provisions .jst/ in a worktree, so a second run would start from another state.
  f_conf()   { mkbranches "$1"; printf '# Stack\n\nBranches: . base=development production=main\n' > "$1/stack.d/STACK.md"
               git -C "$1" add stack.d; git -C "$1" commit -qm "stack: the old line too"; }
  f_main()   { mkproj "$1"; f_conf "$1"; }
  f_wt()     { mkproj "$1.main"; f_conf "$1.main"; git -C "$1.main" worktree add -q "$1" -b feature/XX-2-a; }
  f_vmain()  { mkproj "$1"; f_conf "$1"; addsub "$1" "$R/vendored.git" vendor/lib; }
  f_vwt()    { f_vmain "$1.main"; wtsub "$1.main" "$1" feature/XX-3-a; }

  run_sc() { # run_sc <scripts-root> <port> <dir> <out-prefix> — stdout, stderr and exit code, apart
    # A skill's step 1: ensure_local_env first (it provisions a fresh worktree's
    # .jst/ — without it, statuscheck stops at its jst_dir gate and nothing
    # past the first row gets compared), then statuscheck.
    if [ "$2" = sh ]; then
      ( cd "$3" && bash "$1/$SCRIPTS/posix/ensure_local_env.sh" \
          && GITHUB_PAT_TOKEN= bash "$1/$SCRIPTS/posix/statuscheck.sh" --role executor ) >"$4.out" 2>"$4.err"
    else
      ( cd "$3" && pwsh -NoProfile -File "$1/$SCRIPTS/win/ensure_local_env.ps1" \
          && GITHUB_PAT_TOKEN= TEMP=/tmp STATUSCHECK_FORCE_OS=windows \
          pwsh -NoProfile -File "$1/$SCRIPTS/win/statuscheck.ps1" --role executor ) >"$4.out" 2>"$4.err"
    fi
    echo "exit=$?" >>"$4.out"
  }
  # The table and the exit code are the contract the skills read, so they must
  # be identical. stderr is compared for bash only: under pwsh on Linux,
  # statuscheck.ps1 can't launch "$PSHOME\pwsh.exe" for its ensure_local_env
  # child, and that error quotes the script's path and line number — which
  # moves with any edit above it. (AGENTS.md: Linux-under-pwsh noise.)
  same() { # same <label> <fixture-fn> <port>
    local d="$LAB/rx" i
    for i in old new; do
      rm -rf "$d" "$d.main"; "$2" "$d"
      if [ "$i" = old ]; then run_sc "$LAB/old" "$3" "$d" "$LAB/sc.old"
      else                    run_sc "$ROOT"    "$3" "$d" "$LAB/sc.new"; fi
    done
    # Allowed: the new table is the old one, plus exactly one repo_strategy row
    # when the base predates it (JST-322) — once the base has the row, nothing.
    local stack_none='^\| (stack_doc \| INFO \| no (\.jst|stack\.d)/STACK\.md|stack \| INFO \| no \./stack) '
    # JSW-86: the story machine's requirement rows, git_version and jq, each exactly once (added when the base predates them).
    local machine_rows='^\| (git_version|jq) \| '
    # JSW-89: the CI gate's two rows, ci_required and ci_required_features, and JSW-178's ci_after_land, each exactly once
    # (INFO: none declared here).
    local ci_rows='^\| (ci_required|ci_required_features|ci_after_land) \| INFO \| none: '
    # JSW-90: story QA's settings row, story_qa, exactly once (INFO: every default here).
    local qa_row='^\| story_qa \| INFO \| JST_QA=reported \(default\) '
    # JSW-91: the user's commands' ask rule row, user_ask, exactly once (WARN: these fixtures write no Claude settings).
    local ask_row='^\| user_ask \| WARN \| no Bash'
    # JSW-93: on Windows (the win/ port), the story_machine row, exactly once: repos.sh has no win/ twin.
    # JSW-117: the PAT's permissions named, gh_permissions, exactly once (INFO: never probed).
    local perm_row='^\| gh_permissions \| INFO \| '
    local win_row='^\| story_machine \| INFO \| not supported on Windows yet' win_want=0
    [ "$3" = ps ] && win_want=1
    grep -v '^| repo_strategy | INFO | single' "$LAB/sc.new.out" | grep -Ev "$stack_none" | grep -Ev "$machine_rows" | grep -Ev "$ci_rows" | grep -Ev "$qa_row" | grep -Ev "$ask_row" | grep -Ev "$perm_row" | grep -Ev "$win_row" | gh_filt | cred_filt | br_filt | conf_filt > "$LAB/sc.new.base"
    grep -v '^| repo_strategy | INFO | single' "$LAB/sc.old.out" | grep -Ev "$stack_none" | grep -Ev "$machine_rows" | grep -Ev "$ci_rows" | grep -Ev "$qa_row" | grep -Ev "$ask_row" | grep -Ev "$perm_row" | grep -Ev "$win_row" | gh_filt | cred_filt | br_filt | conf_filt > "$LAB/sc.old.base"
    added=$(( $(grep -c '^| repo_strategy | INFO | single' "$LAB/sc.new.out") - $(grep -c '^| repo_strategy | INFO | single' "$LAB/sc.old.out") ))
    if [ "$(grep -c '^| repo_strategy | INFO | single' "$LAB/sc.new.out")" = 1 ] && [ "$added" -ge 0 ] \
       && [ "$(grep -cE "$stack_none" "$LAB/sc.new.out")" = 1 ] \
       && [ "$(grep -cE "$machine_rows" "$LAB/sc.new.out")" = 2 ] \
       && [ "$(grep -cE "$ci_rows" "$LAB/sc.new.out")" = 3 ] \
       && [ "$(grep -cE "$qa_row" "$LAB/sc.new.out")" = 1 ] \
       && [ "$(grep -cE "$ask_row" "$LAB/sc.new.out")" = 1 ] \
       && [ "$(grep -cE "$perm_row" "$LAB/sc.new.out")" = 1 ] \
       && [ "$(grep -cE "$win_row" "$LAB/sc.new.out")" = "$win_want" ] \
       && cmp -s "$LAB/sc.old.base" "$LAB/sc.new.base" \
       && { [ "$3" = ps ] || cmp -s "$LAB/sc.old.err" "$LAB/sc.new.err"; }; then ok "$1 — $(grep '^| repo_strategy' "$LAB/sc.new.out" | cut -d'|' -f4 | sed 's/^ //; s/ $//')"
    else no "$1 (repo_strategy rows added: $added)"; diff "$LAB/sc.old.out" "$LAB/sc.new.out" | sed 's/^/        /'
         [ "$3" = ps ] || diff "$LAB/sc.old.err" "$LAB/sc.new.err" | sed 's/^/        /'; fi
  }
  for port in sh ${PORTS:+ps}; do
    sfx=""; [ "$port" = ps ] && sfx=" (win)"
    same "plain repo, main checkout$sfx"                f_main  "$port"
    same "plain repo, linked worktree$sfx"              f_wt    "$port"
    same "vendored submodule, main checkout$sfx"        f_vmain "$port"
    same "vendored submodule, linked worktree$sfx"      f_vwt   "$port"
  done
fi
fi   # sections 1 and 2

# --- 3. repos.sh and the rows built from it ---------------------------------------
REPOS_SH="$ROOT/$SCRIPTS/posix/repos.sh"
# norm: the lab path → <LAB>, so the golden output is stable.
norm() { sed "s#$LAB#<LAB>#g"; }
repos_sh() { ( cd "$1" && bash "$REPOS_SH" "$2" 2>&1; echo "exit=$?" ) | norm; }
golden() { # golden <label> <dir> <verb> <expected, \t for tabs> — repos.sh (POSIX only, JSW-93)
  local want; want=$(printf '%b' "$4")
  is "$1" "$(repos_sh "$2" "$3")" "$want"
}
setmembers() { # setmembers <project> <value> — rewrite MEMBERS in its stack.d/stack.conf (empty: none)
  sed -i "s|^MEMBERS=.*|MEMBERS=${2:-none}|" "$1/stack.d/stack.conf"
}
# The whole credential group (JSW-37: a partial set is refused), dummy values.
FAKE_JIRA='JIRA_ASSIGNER_EMAIL=a@example.invalid\nJIRA_ASSIGNER_TOKEN=fake\nJIRA_EXECUTOR_EMAIL=e@example.invalid\nJIRA_EXECUTOR_TOKEN=fake\nJIRA_REVIEWER_EMAIL=r@example.invalid\nJIRA_REVIEWER_TOKEN=fake\n'

if runs; then   # section 3's checks
echo "repos.sh — strategy and list, golden output"

# A parent with two members (app holds a nested submodule), one vendored
# submodule left pinned, and GitHub-shaped origins. .jst/ is committed, so the
# root reads clean.
mkremote "$R" server
M="$LAB/m"
mkproj "$M"; mkbranches "$M"; git -C "$M" remote add origin git@github.com:acme/parent.git
addsub "$M" "$R/app.git" app; addsub "$M" "$R/server.git" server; addsub "$M" "$R/vendored.git" vendor/lib
git -C "$M" config -f .gitmodules submodule.server.url ../server.git   # relative, resolved against origin
git -C "$M/app" remote set-url origin git@github.com:acme/app.git
git -C "$M/server" remote set-url origin https://github.com/acme/server.git
setmembers "$M" "app server"
git -C "$M" add .gitmodules .jst/.gitignore .jst/jira-sdlc-tools.env stack.d; git -C "$M" commit -qm "members"

H='repo\trole\tinitialized\tslug\tbase\tbranch\tdirty\tahead'
mkbranches "$LAB/outer"   # MEMBERS=none: a single repo, its submodule pinned
golden "single: no members, submodules pinned" "$LAB/outer" strategy \
  'strategy=single\nroot=<LAB>/outer\nmembers=\npinned=proj\nexit=0'
golden "single: one row" "$LAB/single" list \
  "$H\n.\troot\tyes\t-\tdevelopment\tdevelopment\tyes\t-\nexit=0"
golden "submodules: members and pinned" "$M" strategy \
  'strategy=submodules\nroot=<LAB>/m\nmembers=app server\npinned=vendor/lib\nexit=0'
golden "submodules: root then members" "$M" list \
  "$H\n.\troot\tyes\tacme/parent\tdevelopment\tdevelopment\tno\t-\napp\tmember\tyes\tacme/app\tdevelopment\tdevelopment\tno\t0\nserver\tmember\tyes\tacme/server\tdevelopment\tdevelopment\tno\t0\nexit=0"
golden "from inside a member: the same set" "$M/app" strategy \
  'strategy=submodules\nroot=<LAB>/m\nmembers=app server\npinned=vendor/lib\nexit=0'

wtsub "$M" "$LAB/mw" feature/XX-9-a
golden "worktree: members detached" "$LAB/mw" list \
  "$H\n.\troot\tyes\tacme/parent\tdevelopment\tfeature/XX-9-a\tno\t-\napp\tmember\tyes\t-\tdevelopment\t(detached)\tno\t-\nserver\tmember\tyes\t-\tdevelopment\t(detached)\tno\t-\nexit=0"

gsub -C "$M" submodule deinit -q -f server
golden "uninitialized member: slug from .gitmodules, relative URL resolved" "$M" list \
  "$H\n.\troot\tyes\tacme/parent\tdevelopment\tdevelopment\tno\t-\napp\tmember\tyes\tacme/app\tdevelopment\tdevelopment\tno\t0\nserver\tmember\tno\tacme/server\t-\t-\t-\t-\nexit=0"
gsub -C "$M" submodule update -q --init server
git -C "$M/server" switch -q development   # re-init leaves it detached at the gitlink
git -C "$M/server" remote set-url origin https://github.com/acme/server.git

setmembers "$M" "app nope"
golden "invalid: not a submodule" "$M" strategy \
  "strategy=submodules\nroot=<LAB>/m\nmembers=\npinned=\nerror=stack.d/stack.conf's MEMBERS lists 'nope', which isn't a top-level submodule in .gitmodules\nexit=2"
setmembers "$M" "app/lib"
golden "invalid: a nested submodule" "$M" list \
  "error=stack.d/stack.conf's MEMBERS lists 'app/lib', which isn't a top-level submodule in .gitmodules\nexit=2"
setmembers "$M" "app app"
golden "invalid: listed twice (refused by the reader)" "$M" list "error=stack.d/stack.conf:1: MEMBERS names app twice\nexit=2"
rm "$M/stack.d/stack.conf"
golden "no stack.d/stack.conf: refused, never a single repo assumed" "$M" strategy \
  "strategy=submodules\nroot=<LAB>/m\nmembers=\npinned=\nerror=no stack.d/stack.conf: it records the repo's members, branches and release (stack contract 4); run /stack:survey\nexit=2"
git -C "$M" checkout -q -- stack.d/stack.conf
setmembers "$LAB/single" "app"
golden "invalid: no .gitmodules" "$LAB/single" strategy \
  "strategy=submodules\nroot=<LAB>/single\nmembers=\npinned=\nerror=stack.d/stack.conf's MEMBERS names members, but the project has no .gitmodules — list the submodule paths that take part in issues, or MEMBERS=none for a single repo\nexit=2"
setmembers "$LAB/single" ""
golden "usage: no verb" "$M" "" "repos: a verb is required — one of: strategy, list, prs, conflicts, resolutions, since, land, provision, sync, push, open-prs, remove-check, cut, next, story, advance, lease, record, refresh, dismiss, fixes, release-hold, merge, relink, playground, diff, to-issue, deliver\nexit=2"
golden "usage: outside a repo" "$LAB/norepo" strategy "repos: not inside a git repository\nexit=2"
setmembers "$M" "app server"

echo "statuscheck — repo_strategy and member_repo rows (fake gh)"

# A fake gh that answers only what statuscheck asks, so the rows' OK / 404 /
# missing-base paths run without a network. GH_CONFIG_DIR points at the lab
# too, so even a real gh reached by mistake can't touch your login.
mkdir -p "$LAB/bin" "$LAB/ghcfg"
cat > "$LAB/bin/gh" <<'GH'
#!/usr/bin/env bash
[ "${GH_TOKEN:-}" = fake-token ] || { echo "fake gh: GH_TOKEN is not the project's PAT" >&2; exit 1; }
case "$1 $2" in
  "auth "*)      echo "fake gh: statuscheck must not log gh in or out: $*" >&2; exit 1 ;;
  "pr list")     case " $* " in *" --json number,state,baseRefName,url "*) ;; *) echo "fake gh: bad --json: $*" >&2; exit 1 ;; esac
                 echo "[]"; exit 0 ;;
  "api user")    echo fake; exit 0 ;;
esac
[ "$1" = api ] || { echo "fake gh: unexpected: $*" >&2; exit 1; }
shift; [ "$1" = --paginate ] && shift
case "$1" in
  repos/acme/parent|repos/acme/app|repos/acme/server|repos/acme/nobase) echo '{}' ;;
  repos/acme/app/branches)    printf 'development\nmain\n' ;;
  repos/acme/server/branches) printf 'development\n' ;;
  repos/acme/nobase/branches) printf 'main\n' ;;
  *) echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
esac
GH
chmod +x "$LAB/bin/gh"
sed -i 's/^GITHUB_PAT_TOKEN=.*/GITHUB_PAT_TOKEN=fake-token/' "$M/.jst/jira-sdlc-tools.local.env"
printf '%b' "$FAKE_JIRA" >> "$M/.jst/jira-sdlc-tools.local.env"

sc_rows() { # sc_rows <dir> <port> [<os>] — the repo rows of statuscheck's table (STATUSCHECK_FORCE_OS=<os>: windows
  # adds story_machine). The win/ port off Windows reads posix/repos.sh as statuscheck.sh does (JSW-93: no win/ twin).
  if [ "$2" = sh ]; then
    ( cd "$1" && PATH="$LAB/bin:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" STATUSCHECK_FORCE_OS="${3:-}" \
        bash "$ROOT/$SCRIPTS/posix/statuscheck.sh" --role executor 2>/dev/null )
  else
    ( cd "$1" && PATH="$LAB/bin:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" TEMP=/tmp STATUSCHECK_FORCE_OS="${3:-}" \
        pwsh -NoProfile -File "$ROOT/$SCRIPTS/win/statuscheck.ps1" --role executor 2>/dev/null )
  fi | grep -E '^\| (story_machine|gh_auth|repo_strategy|member_repo)' | norm
}
rows() { # rows <label> <expected rows, \n-separated> [<os>]
  local want port sfx; want=$(printf '%b' "$2")
  for port in sh ${PORTS:+ps}; do
    sfx=""; [ "$port" = ps ] && sfx=" (win)"
    is "$1$sfx" "$(sc_rows "$M" "$port" "${3:-}")" "$want"
  done
}
GHA="| gh_auth | OK | GITHUB_PAT_TOKEN authenticates as fake (GET /user, per request — gh's own login is never read or changed) |"
RSOK='| repo_strategy | OK | submodules — members: app server · pinned: vendor/lib |'
APPOK='| member_repo[app] | OK | acme/app · base development · on development |'
rows "every member usable (server has no main: WARN)" \
  "$GHA\n$RSOK\n$APPOK\n| member_repo[server] | WARN | acme/server · base development · on development — no 'main' branch there (its production, server/stack.d/stack.conf), so a hotfix can't touch this member |"
# On Windows repos.sh doesn't run (JSW-93): story_machine says so, MEMBERS names the members, none is checked.
SMW="| story_machine | INFO | not supported on Windows yet: repos.sh has no Windows port, and the executor and the reviewer run it for every issue, a single repo's too (provision, push, prs, open-prs; the reviewer's state check is next, its verdict record review), as the story machine does (next, story, advance, refresh, record, land, merge, cut): stories-spec.md §13, backlog item 160 — run the executor and the reviewer under WSL, for any issue |"
rows "on Windows: story_machine, and the members named, unchecked" \
  "$SMW\n$GHA\n| repo_strategy | WARN | submodules (MEMBERS: app server) — the member repos aren't checked on Windows: repos.sh is POSIX only for now (see story_machine) |" windows
for port in sh ${PORTS:+ps}; do
  sfx=""; [ "$port" = ps ] && sfx=" (win)"
  is "on Windows, a single repo: single, as anywhere$sfx" "$(sc_rows "$LAB/single" "$port" windows | grep '^| repo_strategy')" "| repo_strategy | INFO | single |"
done
if [ -n "$PORTS" ]; then   # the whole table, not just these rows: no filtering needed with the fake gh
  full() { ( cd "$M" && PATH="$LAB/bin:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" TEMP=/tmp STATUSCHECK_FORCE_OS=windows "$@" --role executor 2>/dev/null; echo "exit=$?" ); }
  full bash "$ROOT/$SCRIPTS/posix/statuscheck.sh" > "$LAB/t.sh"
  full pwsh -NoProfile -File "$ROOT/$SCRIPTS/win/statuscheck.ps1" > "$LAB/t.ps"
  if cmp -s "$LAB/t.sh" "$LAB/t.ps"; then ok "the whole table is identical in both ports"
  else no "the whole table differs between ports"; diff "$LAB/t.sh" "$LAB/t.ps" | norm | sed 's/^/        /'; fi
fi
git -C "$M/server" remote set-url origin git@github.com:acme/hidden.git
rows "the PAT can't see a member (404)" \
  "$GHA\n$RSOK\n$APPOK\n| member_repo[server] | FAIL | the PAT authenticates but 404s on acme/hidden — the fine-grained token's 'only selected repositories' list probably doesn't include this member |"
git -C "$M/server" remote set-url origin git@github.com:acme/nobase.git
rows "a member's base isn't on GitHub" \
  "$GHA\n$RSOK\n$APPOK\n| member_repo[server] | FAIL | base branch 'development' isn't on acme/nobase — issue branches are cut from it and PRs target it |"
git -C "$M/server" remote set-url origin /not/github
rows "a member whose origin isn't GitHub" \
  "$GHA\n$RSOK\n$APPOK\n| member_repo[server] | WARN | origin is not a github.com remote — can't probe it with gh, and 'gh pr create' won't work against it |"
# A member's base is its own stack.d/stack.conf's (JSW-148, JSW-151), never .gitmodules' branch: none there FAILs,
# naming the survey.
rm "$M/server/stack.d/stack.conf"
rows "a member with no stack.conf" \
  "$GHA\n$RSOK\n$APPOK\n| member_repo[server] | FAIL | no server/stack.d/stack.conf: it records the repo's members, branches and release (stack contract 4); run /stack:survey |"
git -C "$M/server" checkout -q -- stack.d/stack.conf
gsub -C "$M" submodule deinit -q -f server
rows "a member not checked out" "$GHA\n$RSOK\n$APPOK\n| member_repo[server] | FAIL | not checked out |"
setmembers "$M" "app nope"
rows "invalid MEMBERS" "$GHA\n| repo_strategy | FAIL | stack.d/stack.conf's MEMBERS lists 'nope', which isn't a top-level submodule in .gitmodules |"
fi   # section 3's checks

# --- 4. prs, and land's refusals ---------------------------------------------------------
echo "repos.sh — prs and land's refusals (fake gh, real git)"

# Members with GitHub-shaped origins that really fetch from local bare repos:
# url.*.insteadOf in a lab-only global config. The fake gh reads its answers
# from $FGH: prs/<owner_repo>@<branch> holds `gh pr list`'s rows.
export GIT_CONFIG_GLOBAL="$LAB/gitconfig"
LR="$LAB/lr"; mkdir -p "$LR"
git config --global protocol.file.allow always
git config --global user.email t@t; git config --global user.name t
for n in parent app server solo; do
  git config --global "url.$LR/$n.git.insteadOf" "git@github.com:acme/$n.git"
done
for n in app server; do mkremote "$LR" "$n"; done
mkrepo "$LR/seed-parent"; mkbranches "$LR/seed-parent"; git clone -q --bare "$LR/seed-parent" "$LR/parent.git"
mkrepo "$LR/seed-solo";   mkbranches "$LR/seed-solo";   git clone -q --bare "$LR/seed-solo"   "$LR/solo.git"

L="$LAB/L"
git clone -q git@github.com:acme/parent.git "$L"
mkdir -p "$L/.jst"
printf 'PROJECT-KEY=XX\n' > "$L/.jst/jira-sdlc-tools.env"
printf 'jira-sdlc-tools.local.env\n' > "$L/.jst/.gitignore"
printf 'JIRA_ACCOUNT_URL=example.atlassian.net\nGITHUB_PAT_TOKEN=fake-token\n%b' "$FAKE_JIRA" > "$L/.jst/jira-sdlc-tools.local.env"
git -C "$L" submodule add -q -b development git@github.com:acme/app.git app
git -C "$L" submodule add -q -b development git@github.com:acme/server.git server
setmembers "$L" "app server"
git -C "$L" add .jst/.gitignore .jst/jira-sdlc-tools.env stack.d; git -C "$L" commit -qm "members"; git -C "$L" push -q origin development

B=feature/XX-5-land
git -C "$L" branch "$B"; git -C "$L" push -q origin "$B"
git -C "$L/app" switch -qc "$B"; echo change > "$L/app/f.txt"; git -C "$L/app" add f.txt; git -C "$L/app" commit -qm "XX-5 change"; git -C "$L/app" push -q origin "$B"
FEATURE=$(git -C "$L/app" rev-parse HEAD)
W="$LAB/W"; git -C "$L" worktree add -q "$W" "$B"
( cd "$W" && bash "$ROOT/$SCRIPTS/posix/ensure_local_env.sh" >/dev/null )   # a skill's step 1: the worktree's credentials
git -C "$W" submodule update -q --init
git -C "$W/app" fetch -q origin; git -C "$W/app" switch -q "$B"

FGH="$LAB/fgh"; mkdir -p "$FGH/prs" "$FGH/merge" "$FGH/branches" "$FGH/ahead" "$LAB/bin4" "$LAB/ghcfg"
export FGH
cat > "$LAB/bin4/gh" <<'GH'
#!/usr/bin/env bash
[ "${GH_TOKEN:-}" = fake-token ] || { echo "fake gh: GH_TOKEN is not the project's PAT" >&2; exit 1; }
D="$FGH"; key() { local b="${2//\//%}"; printf '%s@%s' "${1//\//_}" "$b"; }
dec() { printf '%s' "$1" | sed 's#%2F#/#g'; }
opt() { local want="$1"; shift; while [ $# -gt 0 ]; do [ "$1" = "$want" ] && { printf '%s' "$2"; return; }; shift; done; }
case "$1 $2" in
  "pr list")
    case "$(opt --json "$@")" in   # an unquoted a,b,c that reached gh split apart (win) lands here
      headRefOid|number,state,baseRefName,url) ;; *) echo "fake gh: bad --json: $*" >&2; exit 1 ;; esac
    k=$(key "$(opt -R "$@")" "$(opt --head "$@")"); echo "pr list $k" >> "$D/calls"
    if [ "$(opt --json "$@")" = headRefOid ]; then cat "$D/heads/$k" 2>/dev/null; exit 0; fi
    [ -f "$D/prs/$k.error" ] && { cat "$D/prs/$k.error" >&2; exit 1; }
    [ -f "$D/prs/$k.emptyonce" ] && { rm "$D/prs/$k.emptyonce"; exit 0; }
    [ -f "$D/prs/$k" ] && cat "$D/prs/$k"; exit 0 ;;
  "pr view")
    s=$(opt -R "$@")
    if [ "$(opt --json "$@")" = body ]; then cat "$D/body/${s//\//_}#$3" 2>/dev/null; exit 0; fi
    cat "$D/merge/${s//\//_}#$3"; exit 0 ;;
  "pr edit")
    s=$(opt -R "$@"); cp "$(opt --body-file "$@")" "$D/body/${s//\//_}#$3"
    echo "$s#$3" >> "$D/edited"; exit 0 ;;
  "pr create")
    s=$(opt -R "$@"); h=$(opt --head "$@"); b=$(opt --base "$@")
    cp "$(opt --body-file "$@")" "$D/created.body"
    printf '%s %s %s %s\n' "$s" "$b" "$h" "$(opt --title "$@")" >> "$D/created"
    n=99; [ -f "$D/next" ] && n=$(cat "$D/next")
    mkdir -p "$D/body"; cp "$(opt --body-file "$@")" "$D/body/${s//\//_}#$n"
    u="https://github.com/$s/pull/$n"
    case " $* " in *" --draft "*) echo "$s#$n" >> "$D/drafts" ;; esac
    printf '%s\tOPEN\t%s\t%s\n' "$n" "$b" "$u" >> "$D/prs/$(key "$s" "$h")"
    echo "$u"; exit 0 ;;
esac
if [ "$1" = api ]; then
  p=$2; s=$(printf '%s' "$p" | cut -d/ -f2,3)
  case "$p" in
    repos/*/branches/*)
      [ -f "$D/branches/$(key "$s" "$(dec "$(printf '%s' "$p" | cut -d/ -f5-)")")" ] && { echo '{}'; exit 0; }
      echo "gh: Not Found (HTTP 404)" >&2; exit 1 ;;
    repos/*/compare/*)
      spec=${p#*/compare/}; f="$D/ahead/$(key "$s" "$(dec "${spec#*...}")")"
      if [ -f "$f" ]; then cat "$f"; else echo 0; fi; exit 0 ;;
  esac
fi
echo "fake gh: unexpected: $*" >&2; exit 1
GH
chmod +x "$LAB/bin4/gh"
K() { printf '%s@%s' "acme_$1" "${2//\//%}"; }            # K <repo> <branch> — a fake-gh data key ('/' → '%')
setpr() { printf '%b\n' "$3" > "$FGH/prs/$(K "$1" "$2")"; } # setpr <repo> <branch> <rows, \t \n escapes>
clearfgh() { rm -f "$FGH"/prs/* "$FGH"/branches/* "$FGH"/ahead/* "$FGH"/merge/* "$FGH/calls"; }

withtok() { # withtok <dir> — the fake PAT gh.sh needs, in the dir's project root,
  # kept out of git status through info/exclude so no verb sees a dirty tree
  local r f; r=$(cd "$1" && bash -c ". '$HELPER'; jst_root") || return 0
  f="$r/.jst/jira-sdlc-tools.local.env"
  grep -q '^GITHUB_PAT_TOKEN=fake-token' "$f" 2>/dev/null && return 0
  mkdir -p "$r/.jst"; printf 'GITHUB_PAT_TOKEN=fake-token\n%b' "$FAKE_JIRA" >> "$f"
  printf '/.jst/jira-sdlc-tools.local.env\n' >> "$(git -C "$r" rev-parse --path-format=absolute --git-path info/exclude)"
}
rp() { # rp <dir> <args…> — run repos.sh with the fake gh; stdout, then exit=<rc>
  local dir="$1"; shift
  withtok "$dir"
  ( cd "$dir" && PATH="${RP_PRE:-}$LAB/bin4:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" bash "$REPOS_SH" "$@" 2>/dev/null; echo "exit=$?" ) | norm
}
rpis() { # rpis <label> <dir> <expected, \t \n escapes> <args…> — repos.sh's output is the expected
  local label="$1" dir="$2" want; want=$(printf '%b' "$3"); shift 3
  is "$label" "$(rp "$dir" "$@")" "$want"
}
rpc() { # rpc <dir> <args…> — repos.sh (posix) with the fake gh, stderr kept: what contract_run compares
  local dir="$1"; shift; withtok "$dir"
  ( cd "$dir" && PATH="${RP_PRE:-}$LAB/bin4:$PATH" GH_CONFIG_DIR="$LAB/ghcfg" bash "$REPOS_SH" "$@" )
}
cr() { [ -z "$VSWEEP" ] && contract_run "$@"; return 0; }   # not with --sweep
PH='repo\tslug\tpr\tstate\tbase\turl'
U='https://github.com/acme'

REAL_GIT=$(command -v git)
# A git whose calls fail as git does (128, a fatal line) (JSW-104): those matching FAIL_GIT (a glob over " <args> "), or
# the FAIL_GIT_NTH-th, counted in $FAIL_GIT_DIR/n (each call traced, $FAIL_GIT_DIR/failed written when one was failed).
mkdir -p "$LAB/failgit"
cat > "$LAB/failgit/git" <<GIT
#!/usr/bin/env bash
[ -n "\${FAIL_GIT:-}" ] && case " \$* " in \$FAIL_GIT) echo "fatal: injected" >&2; exit 128 ;; esac
if [ -n "\${FAIL_GIT_NTH:-}" ]; then
  n=\$(( \$(cat "\$FAIL_GIT_DIR/n" 2>/dev/null || echo 0) + 1 )); echo "\$n" > "\$FAIL_GIT_DIR/n"; echo "\$n \$*" >> "\$FAIL_GIT_DIR/trace"
  [ "\$n" = "\$FAIL_GIT_NTH" ] && { echo "\$n \$*" > "\$FAIL_GIT_DIR/failed"; echo "fatal: injected" >&2; exit 128; }
fi
exec "$REAL_GIT" "\$@"
GIT
chmod +x "$LAB/failgit/git"
failing() { local rc; export FAIL_GIT="$1"; shift; RP_PRE="$LAB/failgit:"; "$@"; rc=$?; RP_PRE=""; unset FAIL_GIT; return "$rc"; }   # failing <glob> <cmd…>
# vsweep <verb> <judge> <label> <dir> <off> <args…> — csweep's sweep for any verb that answers a verdict (JSW-105): the
# verb read plainly, then with each of its git calls failing in turn. A failure must show (the output changes), except
# for s_list's columns no verdict reads and <off> (a glob, `-` for none); and what it shows, <judge> <plain> <out> says
# is unknown (it prints what's wrong, nothing when it's right). A git call on the verdict's path added later without its
# exit checked fails it. The calls s_list makes, which the allowlist excuses, are also made by some verbs themselves
# (remove-check's status, unpushed_ok's branch): those get a targeted `failing` test each.
vsweep() { local verb="$1" judge="$2" label="$3" dir="$4" off="$5" d="$LAB/vsweep" n i plain out call v bad="" hit=0; shift 5
  sw_on "$verb" || return 0   # --sweep only: minutes (JSW-105); the verbs it names (JSW-108)
  rm -rf "$d"; mkdir -p "$d"; export FAIL_GIT_DIR="$d" FAIL_GIT_NTH=0; RP_PRE="$LAB/failgit:"
  rp "$dir" "$verb" "$@" >/dev/null; rm -f "$d/n"   # once to fetch, then counted
  plain=$(rp "$dir" "$verb" "$@")
  n=$(sw_count "$d/n") || bad="the healthy run counted no git call: its fixture broke before $verb ran, or the counter didn't record
"
  i=1
  while [ "$i" -le "$n" ]; do
    if shard_skip "$i"; then i=$((i + 1)); continue; fi
    rm -f "$d/n" "$d/failed"; FAIL_GIT_NTH=$i; out=$(rp "$dir" "$verb" "$@")
    if [ -f "$d/failed" ]; then
      hit=$((hit + 1)); call=$(cut -d' ' -f2- "$d/failed" | cut -c1-140)
      if [ "$out" = "$plain" ]; then
        case " $call " in
          *" config --get remote.origin.url "*|*" remote get-url origin "*|*" branch --show-current "*|*" status --porcelain"*|*" rev-list --count @{u}..HEAD "*) ;;
          # gh.sh's own root lookup for its credentials (_jst_config: $PWD when it fails, the same root here): no verdict
          " rev-parse --show-toplevel "|*" rev-parse --show-superproject-working-tree "*) ;;
          $off) ;;
          *) bad="$bad$call → unseen
" ;;
        esac
      else
        v=$("$judge" "$plain" "$out")
        [ -z "$v" ] || bad="$bad$call → $v
"
      fi
    fi
    i=$((i + 1))
  done
  RP_PRE=""; unset FAIL_GIT_NTH FAIL_GIT_DIR; sw_reached "$verb" "$label"
  is "sweep: $verb, $label$(shard_of "$n"): each of its $hit git calls failing in turn: seen, and never an answer but unknown" "$bad" ""; }
# shard_of <n> — the sweep line's shard, with SWEEP_SHARD: which share of the <n> calls this job failed
shard_of() { [ -z "${SWEEP_SHARD:-}" ] || printf ' (shard %s of %s calls)' "$SWEEP_SHARD" "$1"; }
# The judges: <plain> <out> → what's wrong with <out>, a failed read's answer, or nothing.
xit() { printf '%s\n' "$1" | sed -n 's/^exit=//p' | tail -1; }
j_since() {   # since: verdict=error, exit 4; never approved, full or resolution-review
  case "$(xit "$2")" in 4) ;; 0|1) echo "verdict=$(printf '%s\n' "$2" | sed -n 's/^verdict=//p') exit=$(xit "$2")"; return ;; *) return ;; esac
  [ "$(printf '%s\n' "$2" | sed -n 's/^verdict=//p')" = error ] || echo "verdict=$(printf '%s\n' "$2" | sed -n 's/^verdict=//p') exit=4"; }
j_rows() {   # j_rows <plain> <out> <result column> — a table's rows (keyed by their first two columns): exit 4 (a run that
  # fails as a whole, another exit than 0, 1 or 4, is seen too), every row it changes `error`, a row dropped only from a
  # repo that reads error
  case "$(xit "$2")" in 4) ;; 0|1) echo "exit=$(xit "$2"), the output changed: $(diff <(printf '%s\n' "$1") <(printf '%s\n' "$2") | grep '^>' | head -1)"; return ;; *) return ;; esac
  printf '%s\n' "$2" | awk -F'\t' -v col="$3" 'NR == FNR { if (NF >= col) p[$1 FS $2] = $col; next }
    NF >= col { seen[$1 FS $2] = 1; if ($col == "error") err[$1] = 1; else if (p[$1 FS $2] != $col) print $1 " " $2 " " $col }
    END { for (k in p) if (!(k in seen)) { split(k, f, FS); if (!(f[1] in err)) print f[1] " " f[2] " dropped" } }' <(printf '%s\n' "$1") - | paste -sd';' -; }
j_resolutions() {   # j_rows, or the run stopped as a whole (git's version unread: one root error row, exit 4)
  [ "$(printf '%s\n' "$2" | sed 1d)" = "$(printf '.\t-\terror\tgit version failed: fatal: injected\nexit=4')" ] && return
  j_rows "$1" "$2" 3; }
j_remove() {   # remove-check: safe=no, exit 1, and every row it changes reads unknown (its result column, the second)
  case "$(xit "$2")" in 0) echo "safe=yes"; return ;; 1) ;; *) return ;; esac
  printf '%s\n' "$2" | awk -F'\t' 'NR == FNR { if (NF >= 3) p[$1] = $2 FS $3; next }
    NF >= 3 && (p[$1] != $2 FS $3) && $2 != "unknown" { print $1 " " $2 }' <(printf '%s\n' "$1") - | paste -sd';' -; }
if runs; then   # prs: no sweep's fixture
clearfgh; setpr app "$B" "11\tOPEN\tdevelopment\t$U/app/pull/11"
rpis "prs: a member's open PR, none elsewhere" "$W" \
  "$PH\n.\tacme/parent\t-\tnone\t-\t-\napp\tacme/app\t11\tOPEN\tdevelopment\t$U/app/pull/11\nserver\tacme/server\t-\tnone\t-\t-\nexit=0" prs
touch "$FGH/prs/$(K app "$B").emptyonce"
rpis "prs: an empty answer is asked again before it counts" "$W" \
  "$PH\n.\tacme/parent\t-\tnone\t-\t-\napp\tacme/app\t11\tOPEN\tdevelopment\t$U/app/pull/11\nserver\tacme/server\t-\tnone\t-\t-\nexit=0" prs
echo "gh: HTTP 502" > "$FGH/prs/$(K server "$B").error"
rpis "prs: a gh failure is unknown, not none (exit 4)" "$W" \
  "$PH\n.\tacme/parent\t-\tnone\t-\t-\napp\tacme/app\t11\tOPEN\tdevelopment\t$U/app/pull/11\nserver\tacme/server\t-\terror\t-\t-\nexit=4" prs
rm "$FGH/prs/$(K server "$B").error"
rpis "prs --state open drops the rest" "$W" \
  "$PH\n.\tacme/parent\t-\tnone\t-\t-\napp\tacme/app\t-\tnone\t-\t-\nserver\tacme/server\t-\tnone\t-\t-\nexit=0" prs --state open --branch feature/XX-6-other
clearfgh
SO="$LAB/solo"; git clone -q git@github.com:acme/solo.git "$SO"; mkdir -p "$SO/.jst"
printf 'PROJECT-KEY=XX\n' > "$SO/.jst/jira-sdlc-tools.env"
# land — the lander (JSW-88) is POSIX only, and a single repo has nothing to land; its scenarios are
# scripts/check-machine.sh's (stateful fakes of GitHub and Jira).
is "single: land has nothing to land" "$(rp "$SO" land XX-7 --role reviewer)" \
  "$(printf 'result=nothing\nkey=XX-7\nbranch=-\ncommit=-\nmembers=-\npr=-\nreason=a single repo: its PR'"'"'s merge is the landing\nexit=0')"
cr repos-land single rpc "$SO" land XX-7 --role reviewer
is "land: a key is required" "$( (cd "$W" && bash "$REPOS_SH" land --role reviewer 2>&1; echo "exit=$?") | paste -sd' ' -)" "repos: land needs an issue key (got '') exit=2"
is "land --check: a commit is required" "$( (cd "$W" && bash "$REPOS_SH" land --check 2>&1; echo "exit=$?") | paste -sd' ' -)" "repos: land --check needs --commit <sha>: the commit to check exit=2"
fi   # section 4
# --- 5. the executor's verbs: provision, sync, push, open-prs ----------------------
runs remove-check && echo "repos.sh — provision, sync, push, open-prs and remove-check (fake gh, real git)"

# These verbs change state, so each case gets a workspace of its own: a parent
# with members app and server, and bare remotes, under GitHub owner <ns>.
E=feature/XX-8-exec
mk5() { # mk5 <ns> [none] — build $LAB/<ns>/W, the issue worktree, with app on $E (none: no member on it yet)
  local ns="$1" r="$LAB/$1/remotes" n
  mkdir -p "$r"
  for n in parent app server; do git config --global "url.$r/$n.git.insteadOf" "git@github.com:$ns/$n.git"; done
  mkremote "$r" app; mkremote "$r" server
  mkrepo "$r/seed-parent"; mkbranches "$r/seed-parent"; git clone -q --bare "$r/seed-parent" "$r/parent.git"
  git clone -q "git@github.com:$ns/parent.git" "$LAB/$ns/main"
  mkdir -p "$LAB/$ns/main/.jst"
  printf 'PROJECT-KEY=XX\n' > "$LAB/$ns/main/.jst/jira-sdlc-tools.env"
  git -C "$LAB/$ns/main" submodule add -q -b development "git@github.com:$ns/app.git" app
  git -C "$LAB/$ns/main" submodule add -q -b development "git@github.com:$ns/server.git" server
  setmembers "$LAB/$ns/main" "app server"
  git -C "$LAB/$ns/main" add .jst stack.d; git -C "$LAB/$ns/main" commit -qm members; git -C "$LAB/$ns/main" push -q origin development
  git -C "$LAB/$ns/main" branch "$E"; git -C "$LAB/$ns/main" push -q -u origin "$E"
  if [ "${2:-}" != none ]; then
    git -C "$LAB/$ns/main/app" switch -qc "$E"; git -C "$LAB/$ns/main/app" push -q -u origin "$E"   # app takes part
  fi
  git -C "$LAB/$ns/main" worktree add -q "$LAB/$ns/W" "$E"
}
if runs; then   # provision, sync, push, open-prs: no sweep's fixture
ns="e"; mk5 "$ns"; W5="$LAB/$ns/W"
is "provision: app onto the branch, server pinned" "$(rp "$W5" provision)" "$(printf 'provisioned=app\npinned=server\nexit=0')"
is "  …app is on $E" "$(git -C "$W5/app" branch --show-current)" "$E"
is "  …its parentbranch is set inside the worktree's member" "$(git -C "$W5/app" config "branch.$E.parentbranch")" development
is "  …the push-order guard is on" "$(git -C "$W5" config push.recurseSubmodules)" check
is "provision again: the same, nothing changed" "$(rp "$W5" provision)" "$(printf 'provisioned=app\npinned=server\nexit=0')"
is "provision --add a non-member" "$(rp "$W5" provision --add nope)" "$(printf "error=--add nope: not a member (stack.d/stack.conf's MEMBERS lists the members)\nexit=1")"
is "provision --add server: scope growth" "$(rp "$W5" provision --add server)" "$(printf 'provisioned=app server\npinned=\nexit=0')"
is "  …server's branch is on its origin" "$(git -C "$W5/server" ls-remote --heads origin "$E" | wc -l | tr -d ' ')" 1
is "sync: both current" "$(rp "$W5" sync)" "$(printf 'synced=app server\nexit=0')"
cr repos-sync synced rpc "$W5" sync
# A conflict: app's base and app's branch change the same line.
echo base > "$LAB/$ns/seed-tmp"; git clone -q "git@github.com:$ns/app.git" "$LAB/$ns/c"
echo "from base" > "$LAB/$ns/c/README.md"; git -C "$LAB/$ns/c" commit -qam base; git -C "$LAB/$ns/c" push -q origin development
echo "from the branch" > "$W5/app/README.md"; git -C "$W5/app" commit -qam branch
is "sync: a conflict stops the run and names it" "$(rp "$W5" sync)" "$(printf 'conflict=app\nfiles=README.md\nsynced=\nexit=1')"
cr repos-sync conflict rpc "$W5" sync
git -C "$W5/app" merge --abort
git -C "$W5/app" reset -q --hard "origin/$E"   # back to the pushed branch
echo work > "$W5/app/work.txt"; git -C "$W5/app" add work.txt; git -C "$W5/app" commit -qm "XX-8 work"
is "push: the member with work, not the root" "$(rp "$W5" push)" "$(printf 'pushed=app\nexit=0')"
is "  …it reached the member's origin" "$(git -C "$W5/app" rev-list --count "origin/$E..HEAD")" 0
is "push again: nothing to push" "$(rp "$W5" push)" "$(printf 'pushed=\nexit=0')"
cr repos-sync pushed-nothing rpc "$W5" push
# open-prs: app has commits ahead of its base; server's branch is empty, so it gets no PR.
clearfgh; rm -rf "$FGH/body" "$FGH/created" "$FGH/edited"; echo 7 > "$FGH/next"
printf 'XX-8: the work.\n' > "$LAB/$ns/body.md"
is "open-prs: one PR, for the member with commits" "$(rp "$W5" open-prs --title "XX-8: work" --body-file "$LAB/$ns/body.md")" \
  "$(printf 'repo\tslug\tpr\taction\turl\napp\t%s/app\t7\tcreated\thttps://github.com/%s/app/pull/7\nexit=0' "$ns" "$ns")"
is "  …it went to the member's base" "$(cat "$FGH/created")" "$ns/app development $E XX-8: work"
grep -q "^- $ns/app#7 — OPEN$" "$FGH/body/${ns}_app#7" && ok "  …its body carries the PR set" || no "  …PR-set section: $(cat "$FGH/body/${ns}_app#7")"
is "open-prs again: it exists, nothing created" "$(rp "$W5" open-prs --title "XX-8: work" --body-file "$LAB/$ns/body.md")" \
  "$(printf 'repo\tslug\tpr\taction\turl\napp\t%s/app\t7\texists\thttps://github.com/%s/app/pull/7\nexit=0' "$ns" "$ns")"
# Scope grew: server gets a commit, and its new PR joins the set in both bodies.
echo more > "$W5/server/more.txt"; git -C "$W5/server" add more.txt; git -C "$W5/server" commit -qm "XX-8 more"; rp "$W5" push >/dev/null
echo 8 > "$FGH/next"
rp "$W5" open-prs --title "XX-8: work" --body-file "$LAB/$ns/body.md" >/dev/null
grep -q "^- $ns/server#8 — OPEN$" "$FGH/body/${ns}_app#7" && ok "  …a new PR is added to the set in the older PR" || no "  …app body: $(cat "$FGH/body/${ns}_app#7")"
is "  …and the section isn't duplicated" "$(grep -c '<!-- jst:pr-set -->' "$FGH/body/${ns}_app#7")" 1
# The assigner's case: no member has the branch yet, and --add names the in-scope ones.
ns="a"; mk5 "$ns" none; WA="$LAB/$ns/W"
is "provision --add with a non-member in the list stops first" "$(rp "$WA" provision --add "app,nope")" \
  "$(printf "error=--add nope: not a member (stack.d/stack.conf's MEMBERS lists the members)\nexit=1")"
is "  …and created nothing" "$(git ls-remote --heads "$LAB/$ns/remotes/app.git" "$E" | wc -l | tr -d ' ')" 0   # the remote itself: the member isn't checked out yet
is "provision --add \"app server\": both branches cut and pushed" "$(rp "$WA" provision --add "app server")" \
  "$(printf 'provisioned=app server\npinned=\nexit=0')"
is "  …both on their origins" "$(for m in app server; do git -C "$WA/$m" ls-remote --heads origin "$E"; done | wc -l | tr -d ' ')" 2
is "  …the main checkout's members didn't move" "$(git -C "$LAB/$ns/main/app" branch --show-current)" development
is "provision --add again: idempotent" "$(rp "$WA" provision --add "app server")" "$(printf 'provisioned=app server\npinned=\nexit=0')"
# The assigner's workspace-only case (JST-329): no member in scope, so plain provision.
# `git worktree add` leaves member folders empty, and statuscheck FAILs any member
# list reports uninitialized — provision must check them all out, pinned.
inits() { ( cd "$1" && bash "$REPOS_SH" list ) | awk -F'\t' '$2 == "member" { printf "%s=%s ", $1, $3 }'; }
ns="wo"; mk5 "$ns" none; WO="$LAB/$ns/W"
is "workspace-only: a fresh worktree's members aren't checked out" "$(inits "$WO")" "app=no server=no "
is "workspace-only: provision pins every member" "$(rp "$WO" provision)" "$(printf 'provisioned=\npinned=app server\nexit=0')"
is "  …all checked out now, so statuscheck passes them" "$(inits "$WO")" "app=yes server=yes "
is "  …each detached at its recorded gitlink" \
  "$(for m in app server; do printf '%s:%s ' "$(git -C "$WO/$m" branch --show-current)" "$( [ "$(git -C "$WO/$m" rev-parse HEAD)" = "$(git -C "$WO" rev-parse "HEAD:$m")" ] && echo pinned )"; done)" ":pinned :pinned "
is "  …and no member branch was created" "$(for m in app server; do git ls-remote --heads "$LAB/$ns/remotes/$m.git" "$E"; done | wc -l | tr -d ' ')" 0
# The work is the root's alone: it gets the PR, straight into --base, with no landing step.
echo w > "$WO/w.txt"; git -C "$WO" add w.txt; git -C "$WO" commit -qm "XX-8 root work"
is "workspace-only: push pushes the root" "$(rp "$WO" push)" "$(printf 'pushed=.\nexit=0')"
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 5 > "$FGH/next"; printf 'XX-8.\n' > "$LAB/$ns/body.md"
is "workspace-only: open-prs opens the root's PR into --base" \
  "$(rp "$WO" open-prs --title "XX-8: root" --body-file "$LAB/$ns/body.md" --base development)" \
  "$(printf 'repo\tslug\tpr\taction\turl\n.\t%s/parent\t5\tcreated\thttps://github.com/%s/parent/pull/5\nexit=0' "$ns" "$ns")"
is "  …prs reads it: the root's one PR, open" "$(rp "$WO" prs | grep '^\.')" \
  "$(printf '.\t%s/parent\t5\tOPEN\tdevelopment\thttps://github.com/%s/parent/pull/5' "$ns" "$ns")"
grep -q 'jst:pr-set' "$FGH/body/${ns}_parent#5" && no "  …a PR-set section on a set of one" || ok "  …no PR-set section on a set of one"
# A workspace-only sub-task: its own worktree, provisioned plain, its PR into the parent branch.
ES=feature/XX-9-sub; WS="$LAB/$ns/WS"
git -C "$LAB/$ns/main" worktree add -q -b "$ES" "$WS" "$E"
is "workspace-only sub-task: provision pins every member" "$(rp "$WS" provision)" "$(printf 'provisioned=\npinned=app server\nexit=0')"
echo s > "$WS/s.txt"; git -C "$WS" add s.txt; git -C "$WS" commit -qm "XX-9 sub work"; rp "$WS" push >/dev/null
echo 6 > "$FGH/next"
is "workspace-only sub-task: open-prs opens the root's PR into the parent branch" \
  "$(rp "$WS" open-prs --title "XX-9: sub" --body-file "$LAB/$ns/body.md" --base "$E")" \
  "$(printf 'repo\tslug\tpr\taction\turl\n.\t%s/parent\t6\tcreated\thttps://github.com/%s/parent/pull/6\nexit=0' "$ns" "$ns")"
is "  …based on the parent branch" "$(tail -1 "$FGH/created")" "$ns/parent $E $ES XX-9: sub"
# A member in scope "when unsure" (assigner 5D) that stayed empty doesn't take part either:
# the root's work still gets its PR (JST-329 review).
ns="ie"; mk5 "$ns" none; WI="$LAB/$ns/W"
rp "$WI" provision --add app >/dev/null
echo w > "$WI/w.txt"; git -C "$WI" add w.txt; git -C "$WI" commit -qm "XX-8 root only"; rp "$WI" push >/dev/null
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 5 > "$FGH/next"; printf 'XX-8.\n' > "$LAB/$ns/body.md"
is "an empty in-scope member: open-prs still opens the root's PR" \
  "$(rp "$WI" open-prs --title "XX-8: x" --body-file "$LAB/$ns/body.md" --base development)" \
  "$(printf 'repo\tslug\tpr\taction\turl\n.\t%s/parent\t5\tcreated\thttps://github.com/%s/parent/pull/5\nexit=0' "$ns" "$ns")"
is "  …and prs lists that one PR, none in the members" "$(rp "$WI" prs)" \
  "$(printf 'repo\tslug\tpr\tstate\tbase\turl\n.\t%s/parent\t5\tOPEN\tdevelopment\thttps://github.com/%s/parent/pull/5\napp\t%s/app\t-\tnone\t-\t-\nserver\t%s/server\t-\tnone\t-\t-\nexit=0' "$ns" "$ns" "$ns" "$ns")"
# The other side: a member whose PR already merged (a merge commit, so nothing is ahead)
# still takes part — and the root's own work gets its own PR (JSW-88), merged last, after the lander.
ns="mm"; mk5 "$ns"; WM="$LAB/$ns/W"
rp "$WM" provision >/dev/null
echo a > "$WM/app/a.txt"; git -C "$WM/app" add a.txt; git -C "$WM/app" commit -qm "XX-8 app"; rp "$WM" push >/dev/null
git -C "$WM/app" push -q origin "HEAD:development"   # merged: the base now holds it
echo w > "$WM/w.txt"; git -C "$WM" add w.txt; git -C "$WM" commit -qm "XX-8 root"; git -C "$WM" push -q origin "$E"
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 99 > "$FGH/next"; printf 'XX-8.\n' > "$LAB/$ns/body.md"
printf '11\tMERGED\tdevelopment\thttps://github.com/%s/app/pull/11\n' "$ns" > "$FGH/prs/${ns}_app@${E//\//%}"
is "a member's merged PR: the root's own commits still get their PR" \
  "$(rp "$WM" open-prs --title "XX-8: x" --body-file "$LAB/$ns/body.md" --base development)" \
  "$(printf 'repo\tslug\tpr\taction\turl\n.\t%s/parent\t99\tcreated\thttps://github.com/%s/parent/pull/99\nexit=0' "$ns" "$ns")"
is "  …into the root's base" "$(cat "$FGH/created" 2>/dev/null)" "$ns/parent development $E XX-8: x"
fi   # provision, sync, push, open-prs
# remove-check: is a worktree safe to delete? Squash merges leave commits on no remote.
if runs remove-check; then   # the remove-check sweeps' fixture
ns="rc"; mk5 "$ns"; WR="$LAB/$ns/W"
rp "$WR" provision >/dev/null
echo w > "$WR/app/w.txt"; git -C "$WR/app" add w.txt; git -C "$WR/app" commit -qm w; rp "$WR" push >/dev/null
RCH='repo\tresult\tdetail'
is "remove-check: everything pushed → safe" "$(rp "$WR" remove-check)" \
  "$(printf "$RCH"'\n.\tok\tclean, everything pushed\napp\tok\tclean, everything pushed\nserver\tok\tclean, everything pushed\nsafe=yes\nexit=0')"
cr repos-remove-check safe rpc "$WR" remove-check
# JSW-105: a git read remove-check makes failing in turn: unknown (safe=no), never safe=yes. Its own status and branch
# reads are the same calls as s_list's columns, which the sweep excuses unseen: each also fails on its own.
vsweep remove-check j_remove "everything pushed (safe)" "$WR" "* --get submodule.*.branch *"
is "remove-check: …git status failing: unknown, never clean" "$(failing "* status --porcelain*" rp "$WR" remove-check | grep -E '^\.|^app|^safe')" \
  "$(printf '.\tunknown\tgit status failed: fatal: injected\napp\tunknown\tgit status failed: fatal: injected\nsafe=no')"
is "remove-check: …git branch failing: unknown, never every branch pushed" "$(failing "* branch --show-current *" rp "$WR" remove-check | grep -E '^\.|^app|^safe')" \
  "$(printf '.\tunknown\tgit branch failed: fatal: injected\napp\tunknown\tgit branch failed: fatal: injected\nsafe=no')"
# The root's git dir is the main checkout's: another branch's unpushed commits outlive this worktree (JSW-14).
git -C "$LAB/$ns/main" switch -qc side; echo s > "$LAB/$ns/main/s.txt"; git -C "$LAB/$ns/main" add s.txt
git -C "$LAB/$ns/main" commit -qm side; git -C "$LAB/$ns/main" switch -q development
is "remove-check: another branch's unpushed commits in the shared root aren't this worktree's" \
  "$(rp "$WR" remove-check | grep -E '^\.|^safe')" "$(printf '.\tok\tclean, everything pushed\nsafe=yes')"
echo r > "$WR/r.txt"; git -C "$WR" add r.txt; git -C "$WR" commit -qm r
is "  …but its own branch's are" "$(rp "$WR" remove-check | grep -E '^\.|^safe')" \
  "$(printf ".\tunpushed\t$E has commits on no remote (1), and no merged PR covers them\nsafe=no")"
git -C "$WR" reset -q --hard HEAD~1
echo stray > "$WR/server/stray.txt"
is "remove-check: an untracked file in a member is work" "$(rp "$WR" remove-check | grep -E '^server|^safe|^exit')" \
  "$(printf 'server\tdirty\t1 uncommitted or untracked path(s)\nsafe=no\nexit=1')"
cr repos-remove-check dirty rpc "$WR" remove-check
rm "$WR/server/stray.txt"
echo u > "$WR/app/u.txt"; git -C "$WR/app" add u.txt; git -C "$WR/app" commit -qm u
is "remove-check: a commit pushed nowhere" "$(rp "$WR" remove-check | grep -E '^app|^safe')" \
  "$(printf "app\tunpushed\t$E has commits on no remote (1), and no merged PR covers them\nsafe=no")"
vsweep remove-check j_remove "a commit pushed nowhere (unpushed)" "$WR" "* --get submodule.*.branch *"
# The squash case: the PR merged as a new commit and its branch was deleted.
git -C "$WR/app" push -q origin "$E"; git -C "$WR/app" push -q origin --delete "$E"; git -C "$WR/app" fetch -q --prune
mkdir -p "$FGH/heads"; git -C "$WR/app" rev-parse HEAD > "$FGH/heads/$(printf '%s@%s' "${ns}_app" "${E//\//%}")"
is "remove-check: commits on no remote, but the head of a merged PR → safe" "$(rp "$WR" remove-check | grep -E '^app|^safe')" \
  "$(printf 'app\tok\tcommits on no remote are the head of a merged PR\nsafe=yes')"
vsweep remove-check j_remove "commits on no remote, the head of a merged PR (safe)" "$WR" "* --get submodule.*.branch *"
git -C "$WR/app" rev-parse HEAD~1 > "$FGH/heads/$(printf '%s@%s' "${ns}_app" "${E//\//%}")"
is "remove-check: a merged PR whose head is older doesn't cover newer commits" "$(rp "$WR" remove-check | grep -E '^safe')" "safe=no"
fi   # the remove-check sweeps' fixture
# Single repo: push always pushes, open-prs opens the root's PR with no PR-set section.
if runs; then
S5="$LAB/solo5"
git clone -q git@github.com:acme/solo.git "$S5"; mkdir -p "$S5/.jst"; printf 'PROJECT-KEY=XX\n' > "$S5/.jst/jira-sdlc-tools.env"
git -C "$S5" switch -qc "feature/XX-9-solo"; echo x > "$S5/x.txt"; git -C "$S5" add x.txt; git -C "$S5" commit -qm x
is "single: provision has nothing to do" "$(rp "$S5" provision)" "$(printf 'provisioned=\npinned=\nexit=0')"
is "single: push pushes the branch" "$(rp "$S5" push)" "$(printf 'pushed=.\nexit=0')"
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 3 > "$FGH/next"; printf 'XX-9.\n' > "$LAB/b9.md"
# An older run's PR body, under the name every run shared (backlog item 435): refused by gh.sh, so no PR is opened with it.
mkdir -p "$LAB/tmp9" "$LAB/cc9/projects/p"; printf '{"timestamp":"2026-12-25T08:00:00.000Z"}\n' > "$LAB/cc9/projects/p/conv-9.jsonl"
printf 'THE OLD BODY\n' > "$LAB/tmp9/XX-9-pr-body.md"; touch -t 202612201200 "$LAB/tmp9/XX-9-pr-body.md"
got=$( export TMPDIR="$LAB/tmp9" CLAUDE_CONFIG_DIR="$LAB/cc9" CLAUDE_CODE_SESSION_ID=conv-9
       rp "$S5" open-prs --title "XX-9: x" --body-file "$LAB/tmp9/XX-9-pr-body.md" --base development )
case "$got" in
  *"error=acme/solo: gh pr create failed: jst-gh: <LAB>/tmp9/XX-9-pr-body.md is an older run's: written 2026-12-"*"exit=1") got=refused ;; esac
[ -e "$FGH/created" ] && got="$got, but a PR was created"
is "single: open-prs refuses an older run's body file: no PR opened" "$got" refused
is "single: open-prs opens the root's PR into --base" "$(rp "$S5" open-prs --title "XX-9: x" --body-file "$LAB/b9.md" --base development)" \
  "$(printf 'repo\tslug\tpr\taction\turl\n.\tacme/solo\t3\tcreated\thttps://github.com/acme/solo/pull/3\nexit=0')"
grep -q 'jst:pr-set' "$FGH/body/acme_solo#3" && no "single: a PR-set section was added" || ok "  …no PR-set section on a single repo"
fi

# --- 6. conflicts, resolutions, since and the gitlink case (JSW-32, JSW-33, JSW-88) -----
runs resolutions since conflicts && echo "repos.sh — conflicts, resolutions, since and the gitlink case (fake gh, real git)"

mkdir -p "$LAB/oldgit"   # a git too old for merge-tree --write-tree: only `git version` lies
printf '#!/usr/bin/env bash\n[ "$1" = version ] && { echo "git version 2.30.0"; exit 0; }\nexec "%s" "$@"\n' "$REAL_GIT" > "$LAB/oldgit/git"
chmod +x "$LAB/oldgit/git"
mkdir -p "$LAB/nofetch"   # a git that can't reach any origin: ls-remote fails, the rest is real
printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = ls-remote ] && { echo "fatal: unable to access origin" >&2; exit 128; }; done\nexec "%s" "$@"\n' "$REAL_GIT" > "$LAB/nofetch/git"
chmod +x "$LAB/nofetch/git"
# csweep <label> <dir> <conflicts args…> — `conflicts` read plainly, then with each of its git calls failing in turn:
# a failure shows (the output changes), and every row it changes reads `error`, never another
# result (clean, behind, gitlink, conflict); a row of the plain run that a failure drops counts as changed, unless its
# repo reads error (a repo that can't be read at all is one error row, its other rows not printed). The calls whose output `conflicts` never reads (s_list's slug, branch,
# dirty and ahead columns), and <off> (a glob, `-` for none: a read this case doesn't use), may fail unseen; a run that
# exits other than 0 or 4 failed as a whole, which is seen. A git call
# added later without its exit checked fails it. csweep <label> <dir> <off> <conflicts args…>
csweep() { local label="$1" dir="$2" off="$3" d="$LAB/csweep" n i plain out call bad="" hit=0; shift 3
  sw_on conflicts || return 0   # --sweep only (JSW-108: it ran in the default run, JSW-104)
  rm -rf "$d"; mkdir -p "$d"; export FAIL_GIT_DIR="$d" FAIL_GIT_NTH=0; RP_PRE="$LAB/failgit:"
  rp "$dir" conflicts "$@" >/dev/null; rm -f "$d/n"   # once to fetch, then counted
  plain=$(rp "$dir" conflicts "$@"); printf '%s\n' "$plain" > "$d/plain"
  n=$(sw_count "$d/n") || bad="the healthy run counted no git call: its fixture broke before conflicts ran, or the counter didn't record
"
  i=1
  while [ "$i" -le "$n" ]; do
    if shard_skip "$i"; then i=$((i + 1)); continue; fi
    rm -f "$d/n" "$d/failed"; FAIL_GIT_NTH=$i; out=$(rp "$dir" conflicts "$@")
    if [ -f "$d/failed" ]; then
      hit=$((hit + 1)); call=$(cut -d' ' -f2- "$d/failed" | cut -c1-140)
      if [ "$out" = "$plain" ]; then   # unseen: allowed only for a read this run doesn't use
        case " $call " in
          *" config --get remote.origin.url "*|*" remote get-url origin "*|*" branch --show-current "*|*" status --porcelain"*|*" rev-list --count @{u}..HEAD "*) ;;
          $off) ;;
          *) bad="$bad$call → unseen
" ;;
        esac
      elif case "$out" in *exit=0|*exit=4) false ;; *) true ;; esac; then
        :   # the run failed as a whole (another exit): a failed read, seen; what it printed is no table
      else
        bad="$bad$(printf '%s\n' "$out" | awk -F'\t' -v c="$call" 'NR == FNR { if (NF >= 3) p[$1 FS $2] = $3; next }
          NF >= 3 { seen[$1 FS $2] = 1; if ($3 == "error") err[$1] = 1; else if (p[$1 FS $2] != $3) print c " → " $1 " " $3 }
          END { for (k in p) if (!(k in seen)) { split(k, f, FS); if (!(f[1] in err)) print c " → " f[1] " " f[2] " dropped" } }' "$d/plain" -)"
        case "$bad" in *[!$'\n']) bad="$bad
" ;; esac
      fi
    fi
    i=$((i + 1))
  done
  RP_PRE=""; unset FAIL_GIT_NTH FAIL_GIT_DIR; sw_reached conflicts "$label"
  is "sweep: conflicts, $label$(shard_of "$n"): each of its $hit git calls failing in turn: seen, and never a result but error" "$bad" ""; }
CFH='repo\tagainst\tresult\tfiles\tsensitive\trecipe'
RSH='repo\tcommit\tby\tfiles'
SNH=$(printf 'commit\tkind')
edit() { # edit <dir> <file> <text> <message> — commit one change and push it to the current branch
  printf '%s\n' "$3" > "$1/$2"; git -C "$1" add "$2"; git -C "$1" commit -qm "$4"; git -C "$1" push -q origin HEAD
}
if runs resolutions since conflicts; then   # their sweeps' fixture: one issue's branch through merges, then pointers
ns="cf"; mk5 "$ns" none; MN="$LAB/$ns/main"
C1=feature/XX-11-one; C2=feature/XX-12-two
for b in "$C1" "$C2"; do git -C "$MN" branch "$b"; git -C "$MN" push -q origin "$b"; done
# Two issues editing the same line of app's README, each on its own branch.
git -C "$MN/app" switch -qc "$C1"; edit "$MN/app" README.md one "XX-11 one"
git -C "$MN/app" switch -q development; git -C "$MN/app" switch -qc "$C2"; edit "$MN/app" README.md two "XX-12 two"
git -C "$MN/app" switch -q development
W1="$LAB/$ns/W1"; git -C "$MN" worktree add -q "$W1" "$C1"; rp "$W1" provision >/dev/null
clearfgh
is "conflicts: against the base, clean; a member without the branch takes no part" "$(rp "$W1" conflicts)" \
  "$(printf "$CFH"'\n.\torigin/development\tclean\t-\t-\t-\napp\torigin/development\tclean\t-\t-\t-\nexit=0')"
cr repos-conflicts clean rpc "$W1" conflicts
is "conflicts --against: two open branches conflict (P9), the base doesn't" "$(rp "$W1" conflicts --against "$C2")" \
  "$(printf "$CFH"'\n.\torigin/development\tclean\t-\t-\t-\n.\t%s\tclean\t-\t-\t-\napp\torigin/development\tclean\t-\t-\t-\napp\t%s\tconflict\tREADME.md\t-\t-\nexit=0' "$C2" "$C2")"
cr repos-conflicts against-branch rpc "$W1" conflicts --against "$C2"
is "  …the dry run touched nothing" "$(git -C "$W1/app" status --porcelain; git -C "$W1/app" rev-parse --abbrev-ref HEAD)" "$C1"
is "conflicts: an --against branch the root's origin lacks is an error (exit 4), the member no row" \
  "$(rp "$W1" conflicts --against feature/XX-99-gone)" \
  "$(printf "$CFH"'\n.\torigin/development\tclean\t-\t-\t-\n.\tfeature/XX-99-gone\terror\torigin has no feature/XX-99-gone\t-\t-\napp\torigin/development\tclean\t-\t-\t-\nexit=4')"
cr repos-conflicts error rpc "$W1" conflicts --against feature/XX-99-gone
# The base moves: a clean change makes it behind, then a change to the same line conflicts.
SC="$LAB/$ns/scratch-app"; git clone -q "git@github.com:$ns/app.git" "$SC"
edit "$SC" other.txt x "base: another file"
is "conflicts: behind, when it merges clean but lacks the base" "$(rp "$W1" conflicts | grep '^app')" "$(printf 'app\torigin/development\tbehind\t-\t-\t-')"
cr repos-conflicts behind rpc "$W1" conflicts
edit "$SC" README.md base "base: the same line"
is "conflicts: the base changed the same line" "$(rp "$W1" conflicts | grep '^app')" "$(printf 'app\torigin/development\tconflict\tREADME.md\t-\t-')"
cr repos-conflicts conflict rpc "$W1" conflicts
RP_PRE="$LAB/oldgit:"
is "conflicts: a git older than 2.38 is an error per repo, never clean" "$(rp "$W1" conflicts)" \
  "$(printf "$CFH"'\n.\torigin/development\terror\tgit 2.30.0 has no merge-tree --write-tree (needs 2.38 or later)\t-\t-\napp\torigin/development\terror\tgit 2.30.0 has no merge-tree --write-tree (needs 2.38 or later)\t-\t-\nserver\torigin/development\terror\tgit 2.30.0 has no merge-tree --write-tree (needs 2.38 or later)\t-\t-\nexit=4')"
RP_PRE=""
# The hand resolution: merge the base, resolve, push. The pause lifts.
git -C "$W1/app" merge -q origin/development >/dev/null 2>&1; echo "one and base" > "$W1/app/README.md"
git -C "$W1/app" add README.md; git -C "$W1/app" commit -qm "XX-11 merge development"; git -C "$W1/app" push -q origin "$C1"
is "conflicts: resolved and pushed, clean against the base again" "$(rp "$W1" conflicts | grep '^app')" "$(printf 'app\torigin/development\tclean\t-\t-\t-')"
echo "unpushed" > "$W1/app/README.md"; git -C "$W1/app" commit -qam "XX-11 local only"
is "  …it reads origin's branch, not the local one" "$(rp "$W1" conflicts | grep '^app')" "$(printf 'app\torigin/development\tclean\t-\t-\t-')"
git -C "$W1/app" reset -q --hard "origin/$C1"
# JSW-33: the resolutions verb lists the merges that resolved a conflict, newest first.
is "resolutions: the hand merge, by=hand, with the file it resolved" "$(rp "$W1" resolutions)" \
  "$(printf "$RSH"'\napp\t%s\thand\tREADME.md\nexit=0' "$(git -C "$W1/app" rev-parse "origin/$C1")")"
cr repos-resolutions resolutions-hand rpc "$W1" resolutions
HANDM=$(git -C "$W1/app" rev-parse "origin/$C1")
edit "$SC" README.md "base again" "base: the same line again"
git -C "$W1/app" fetch -q origin; git -C "$W1/app" merge -q origin/development >/dev/null 2>&1; echo "one, base again" > "$W1/app/README.md"
git -C "$W1/app" add README.md
git -C "$W1/app" commit -qm "XX-11 merge development: resolve 1 conflicted file" -m "Conflict-Resolved: README.md"
git -C "$W1/app" push -q origin "$C1"
is "  …the resolve mode's merge (its trailer) is by=agent, listed first" "$(rp "$W1" resolutions)" \
  "$(printf "$RSH"'\napp\t%s\tagent\tREADME.md\napp\t%s\thand\tREADME.md\nexit=0' "$(git -C "$W1/app" rev-parse HEAD)" "$HANDM")"
edit "$SC" other2.txt y "base: a clean change"
git -C "$W1/app" fetch -q origin; git -C "$W1/app" merge -q --no-edit origin/development >/dev/null 2>&1; git -C "$W1/app" push -q origin "$C1"
is "  …a merge that merged clean isn't one" "$(rp "$W1" resolutions | sed -n 2p | cut -f3)" "agent"
# JSW-105: each git read resolutions makes failing in turn is an error row (exit 4), never a shorter clean listing.
# server has no branch of this issue: it takes no part, and its base is never read.
vsweep resolutions j_resolutions "an agent's merge, a hand merge and a clean one" "$W1" ""
is "resolutions: …git rev-list failing: an error row, never no resolutions" \
  "$(failing "* rev-list --merges *" rp "$W1" resolutions | grep -E '^app|^exit')" \
  "$(printf 'app\t-\terror\tgit rev-list failed: fatal: injected\nexit=4')"
# JSW-33: since — does an approval still cover the branch? Only resolutions and clean base merges keep it.
AGENTM=$(git -C "$W1/app" rev-parse HEAD^1); BASEM=$(git -C "$W1/app" rev-parse HEAD)
is "since: the approved commit is the head, approved" "$(rp "$W1" since --repo app --commit "$BASEM")" \
  "$(printf 'verdict=approved\nreason=origin/%s is the approved commit\n%s\nexit=0' "$C1" "$SNH")"
cr repos-resolutions since-approved rpc "$W1" since --repo app --commit "$BASEM"
is "  …only a clean merge of the base since, approved" "$(rp "$W1" since --repo app --commit "$AGENTM")" \
  "$(printf 'verdict=approved\nreason=only clean merges of origin/development since the approval\n%s\n%s\tbase-merge\nexit=0' "$SNH" "$BASEM")"
is "  …a resolution and a clean base merge since, the resolution review" "$(rp "$W1" since --repo app --commit "$HANDM")" \
  "$(printf 'verdict=resolution-review\nreason=1 conflict-resolving merge(s) since the approval, the rest clean merges of origin/development\n%s\n%s\tresolution\n%s\tbase-merge\nexit=0' "$SNH" "$AGENTM" "$BASEM")"
cr repos-resolutions since-resolution-review rpc "$W1" since --repo app --commit "$HANDM"
# JSW-105: each git read since makes failing in turn is verdict=error (exit 4): never approved, never another verdict.
vsweep since j_since "approved: the approved commit is the head" "$W1" "" --repo app --commit "$BASEM"
vsweep since j_since "approved: a clean base merge since" "$W1" "" --repo app --commit "$AGENTM"
vsweep since j_since "resolution-review" "$W1" "" --repo app --commit "$HANDM"
is "since: …git rev-list failing: verdict=error, never no commits since (approved)" \
  "$(failing "* rev-list --reverse *" rp "$W1" since --repo app --commit "$AGENTM" | sed -n '1,2p;$p')" \
  "$(printf 'verdict=error\nreason=git rev-list failed: fatal: injected\nexit=4')"
is "since: …an approved commit this clone hasn't: full, as a force push that dropped it" \
  "$(rp "$W1" since --repo app --commit 1234567890abcdef1234567890abcdef12345678 | sed -n '1p;$p')" "$(printf 'verdict=full\nexit=0')"
edit "$W1/app" extra.txt late "XX-11 a commit after the approval"; PLAIN=$(git -C "$W1/app" rev-parse HEAD)
is "  …a plain commit since is a full re-review" "$(rp "$W1" since --repo app --commit "$BASEM")" \
  "$(printf 'verdict=full\nreason=1 commit(s) since the approval no review read (a commit, or a merge that isn'"'"'t a clean one of origin/development)\n%s\n%s\tcommit\nexit=0' "$SNH" "$PLAIN")"
cr repos-resolutions since-full rpc "$W1" since --repo app --commit "$BASEM"
vsweep since j_since "full: a plain commit since" "$W1" "" --repo app --commit "$BASEM"
edit "$SC" other3.txt z "base: another clean change"
git -C "$W1/app" fetch -q origin; git -C "$W1/app" merge -q --no-commit origin/development >/dev/null 2>&1
echo "slipped in" > "$W1/app/README.md"; git -C "$W1/app" add README.md; git -C "$W1/app" commit -qm "XX-11 merge development"
git -C "$W1/app" push -q origin "$C1"; EDITM=$(git -C "$W1/app" rev-parse HEAD)
is "  …a clean base merge carrying edits of its own is a merge, a full re-review" "$(rp "$W1" since --repo app --commit "$PLAIN" | sed -n '1p;4p')" \
  "$(printf 'verdict=full\n%s\tmerge' "$EDITM")"
git -C "$W1/app" reset -q --hard "$AGENTM"; echo "rebased" > "$W1/app/extra.txt"; git -C "$W1/app" add extra.txt
git -C "$W1/app" commit -qm "XX-11 rewritten"; git -C "$W1/app" push -qf origin "$C1"
is "  …a force push that drops the approved commit is a full re-review" "$(rp "$W1" since --repo app --commit "$EDITM" | sed -n '1,2p')" \
  "$(printf 'verdict=full\nreason=origin/%s doesn'"'"'t contain the approved %s (a rebase or a force push)' "$C1" "$EDITM")"
is "  …--repo names one of the project's repos" "$(rp "$W1" since --repo nope --commit "$EDITM")" "exit=2"
is "  …and --commit is a sha" "$(rp "$W1" since --repo app --commit HEAD)" "exit=2"
if runs conflicts; then   # the rest is the conflicts sweeps' fixture (since's and resolutions' are done)
  # Sensitive files ask, recipes don't (JSW-33): a CI workflow and a numbered migration both sides added.
  C3=feature/XX-16-sens; git -C "$MN" branch "$C3"; git -C "$MN" push -q origin "$C3"
  git -C "$MN/app" fetch -q origin; git -C "$MN/app" switch -qc "$C3" origin/development
  mkdir -p "$MN/app/.github/workflows" "$MN/app/core/migrations"
  printf 'ours\n' > "$MN/app/.github/workflows/ci.yml"; printf 'ours\n' > "$MN/app/core/migrations/0002_ours.py"
  git -C "$MN/app" add .github core; git -C "$MN/app" commit -qm "XX-16 ci and a migration"
  git -C "$MN/app" push -q origin "$C3"; git -C "$MN/app" switch -q development
  git -C "$SC" pull -q origin development
  mkdir -p "$SC/.github/workflows" "$SC/core/migrations"
  printf 'theirs\n' > "$SC/.github/workflows/ci.yml"; printf 'theirs\n' > "$SC/core/migrations/0002_ours.py"
  git -C "$SC" add .github core; git -C "$SC" commit -qm "base: ci and a migration"; git -C "$SC" push -q origin HEAD
  W3="$LAB/$ns/W3"; git -C "$MN" worktree add -q "$W3" "$C3"; rp "$W3" provision >/dev/null
  is "conflicts: a CI workflow is sensitive, a migration both sides added is the migration-number recipe" \
    "$(rp "$W3" conflicts | grep '^app')" \
    "$(printf 'app\torigin/development\tconflict\t.github/workflows/ci.yml core/migrations/0002_ours.py\t.github/workflows/ci.yml\tmigration-number:core/migrations/0002_ours.py')"
  cr repos-conflicts sensitive-recipe rpc "$W3" conflicts
  # Origin unreachable (a git whose ls-remote fails, as a network outage does): the check can't be read.
  RP_PRE="$LAB/nofetch:"
  is "conflicts: an origin it can't reach is an error, never clean" "$(rp "$W3" conflicts | grep '^app' | cut -f3 | sort -u)" "error"
  RP_PRE=""
  # JSW-36: one migration number under two names, one per side. Git merges it clean; Django's migrate doesn't.
  mig() { # mig <branch> <file…> — a root branch, and app's branch off origin/development adding to each file, pushed
    local b="$1" f; shift; git -C "$MN" branch "$b"; git -C "$MN" push -q origin "$b"
    git -C "$MN/app" fetch -q origin; git -C "$MN/app" switch -qc "$b" origin/development
    for f; do mkdir -p "$MN/app/${f%/*}"; printf '%s\n' "$b" >> "$MN/app/$f"; git -C "$MN/app" add "$f"; done
    git -C "$MN/app" commit -qm "$b migrations"; git -C "$MN/app" push -q origin "$b"; git -C "$MN/app" switch -q development
  }
  onbase() { # onbase <file…> — the base adds to each file
    local f; git -C "$SC" pull -q origin development
    for f; do mkdir -p "$SC/${f%/*}"; printf 'base\n' >> "$SC/$f"; git -C "$SC" add "$f"; done
    git -C "$SC" commit -qm "base: migrations"; git -C "$SC" push -q origin HEAD
  }
  C4=feature/XX-17-mig-a; C5=feature/XX-18-mig-c
  mig "$C4" shop/migrations/0002_a.py; mig "$C5" shop/migrations/0002_c.py; onbase shop/migrations/0002_b.py
  W4="$LAB/$ns/W4"; git -C "$MN" worktree add -q "$W4" "$C4"; rp "$W4" provision >/dev/null
  is "conflicts: 0002_a and the base's 0002_b in one folder are the migration-number recipe, ours named" \
    "$(rp "$W4" conflicts --against "$C5" | grep '^app')" \
    "$(printf 'app\torigin/development\tconflict\tshop/migrations/0002_a.py shop/migrations/0002_b.py\t-\tmigration-number:shop/migrations/0002_a.py\napp\t%s\tconflict\tshop/migrations/0002_a.py shop/migrations/0002_c.py\t-\tmigration-number:shop/migrations/0002_a.py' "$C5")"
  C6=feature/XX-19-mig-apps; mig "$C6" blog/migrations/0003_x.py; onbase news/migrations/0003_z.py
  is "conflicts: one number in two apps' folders is no conflict" "$(rp "$W4" conflicts --branch "$C6" | grep '^app')" \
    "$(printf 'app\torigin/development\tbehind\t-\t-\t-')"
  C7=feature/XX-20-mig-numbers; mig "$C7" shop/migrations/0005_y.py; onbase shop/migrations/0006_w.py
  is "conflicts: two numbers in one folder are no conflict" "$(rp "$W4" conflicts --branch "$C7" | grep '^app')" \
    "$(printf 'app\torigin/development\tbehind\t-\t-\t-')"
  C8=feature/XX-21-mig-edit; mig "$C8" core/migrations/0002_ours.py; onbase core/migrations/0002_ours.py core/migrations/0002_other.py
  is "conflicts: a migration the merge base has, only edited, is sensitive, never the recipe" \
    "$(rp "$W4" conflicts --branch "$C8" | grep '^app')" \
    "$(printf 'app\torigin/development\tconflict\tcore/migrations/0002_ours.py\tcore/migrations/0002_ours.py\t-')"
  # JSW-104 revision 1: a git read classify makes that fails is an error row, never read as an answer: the migrations a
  # side added (a clash missed: behind), whether the merge base has a migration (absent: the recipe, not sensitive),
  # whether the base is already in (behind).
  is "conflicts: …git diff-tree failing: error, never the clash missed" "$(failing "* diff-tree *" rp "$W4" conflicts | grep '^app')" \
    "$(printf 'app\torigin/development\terror\tgit diff-tree failed: fatal: injected\t-\t-')"
  is "conflicts: …git failing to read the merge base's migration: error, never the recipe" \
    "$(failing "*0002_ours.py*" rp "$W4" conflicts --branch "$C8" | grep '^app')" \
    "$(printf 'app\torigin/development\terror\tgit ls-tree failed: fatal: injected\t-\t-')"
  is "conflicts: …git merge-base --is-ancestor failing: error, never behind" \
    "$(failing "* merge-base --is-ancestor *" rp "$W4" conflicts --branch "$C6" | grep '^app')" \
    "$(printf 'app\torigin/development\terror\tgit merge-base failed: fatal: injected\t-\t-')"
  # server has no branch of these issues: it takes no part, and its base is never read.
  csweep "one migration number under two names, against the base and another branch" "$W4" "" --against "$C5"
  csweep "a migration the merge base has, edited (sensitive)" "$W4" "" --branch "$C8"

  # Member pointers (P16). Another issue's landing moved app's pointer on the root's base to A1;
  # this issue's app PR merged after it, so its merge commit MC contains A1.
  LB=feature/XX-13-land; git -C "$MN" branch "$LB"; git -C "$MN" push -q origin "$LB"
  git -C "$MN/app" switch -qc "$LB"; edit "$MN/app" f.txt feature "XX-13 change"; FEAT=$(git -C "$MN/app" rev-parse HEAD)
  git -C "$MN/app" switch -q development; git -C "$MN/app" pull -q origin development
  edit "$MN/app" g.txt a1 "XX-10 landed"; A1=$(git -C "$MN/app" rev-parse HEAD)
  git -C "$MN" add app; git -C "$MN" commit -qm "XX-10: land app"; git -C "$MN" push -q origin development
  git -C "$MN/app" merge -q --no-ff "$LB" -m "Merge pull request #31 (XX-13)"; git -C "$MN/app" push -q origin development
  MC=$(git -C "$MN/app" rev-parse HEAD)
  WL="$LAB/$ns/WL"; git -C "$MN" worktree add -q "$WL" "$LB"; rp "$WL" provision >/dev/null
  # A branch whose pointer contains the base's: git fast-forwards it, GitHub calls it a conflict.
  ptr() { # ptr <branch> <sha> — a scratch root branch off $LB with app's pointer at <sha>, pushed
    git -C "$WL" switch -qc "$1" "$LB" 2>/dev/null; git -C "$WL" update-index --cacheinfo "160000,$2,app"
    git -C "$WL" commit -qm "pointer"; git -C "$WL" push -q origin "$1"; git -C "$WL" switch -q "$LB"
  }
  ptr feature/XX-14-ff "$MC"; ptr feature/XX-15-diverged "$FEAT"
  is "conflicts: a pointer that contains the other side's is gitlink" "$(rp "$WL" conflicts --branch feature/XX-14-ff | grep '^\.')" \
    "$(printf '.\torigin/development\tgitlink\tapp\t-\tgitlink:app')"
  cr repos-conflicts gitlink rpc "$WL" conflicts --branch feature/XX-14-ff
  # JSW-104: git diff hides a pointer's move when told to (submodule.<name>.ignore, in the config or .gitmodules, or
  # diff.ignoreSubmodules): the pointer both sides moved is still read, and still a gitlink, never a real conflict.
  for how in config:submodule.app.ignore .gitmodules:submodule.app.ignore config:diff.ignoreSubmodules; do
    cf="$WL/.gitmodules"; [ "${how%%:*}" = config ] && cf="$(git -C "$WL" rev-parse --path-format=absolute --git-common-dir)/config"
    git config -f "$cf" "${how#*:}" all
    is "conflicts: …with ${how#*:}=all in the ${how%%:*}, still gitlink" "$(rp "$WL" conflicts --branch feature/XX-14-ff | grep '^\.')" \
      "$(printf '.\torigin/development\tgitlink\tapp\t-\tgitlink:app')"
    git config -f "$cf" --unset "${how#*:}"; git -C "$WL" checkout -q -- .gitmodules
  done
  # JSW-104 revision 1 (review run 487): a git diff that fails prints nothing, which read as "no pointer moved": behind.
  cf="$(git -C "$WL" rev-parse --path-format=absolute --git-common-dir)/config"
  git config -f "$cf" diff.orderFile no-such-orderfile
  is "conflicts: …diff.orderFile naming a missing file (git diff exits 128): error, never behind" \
    "$(rp "$WL" conflicts --branch feature/XX-14-ff | grep '^\.')" \
    "$(printf '.\torigin/development\terror\tgit diff failed: fatal: failed to read orderfile '"'"'no-such-orderfile'"'"': No such file or directory\t-\t-')"
  git config -f "$cf" --unset diff.orderFile
  # JSW-104 revision 2: the containment check failing (git merge-base, both commits here) read as a conflict: now error.
  is "conflicts: …whether one pointer contains the other, git merge-base failing: error, never conflict" \
    "$(failing "* merge-base --is-ancestor *" rp "$WL" conflicts --branch feature/XX-14-ff | grep '^\.')" \
    "$(printf '.\torigin/development\terror\tapp: git can'"'"'t tell whether one of its pointers contains the other\t-\t-')"
  # Neither member has a branch of these two issues: neither takes part, and their bases are never read.
  csweep "a pointer both sides moved, one containing the other (gitlink)" "$WL" "* --get submodule.*.branch *" --branch feature/XX-14-ff
  csweep "pointers that diverged (conflict)" "$WL" "* --get submodule.*.branch *" --branch feature/XX-15-diverged
  is "conflicts: pointers that diverged are a real conflict" "$(rp "$WL" conflicts --branch feature/XX-15-diverged | grep '^\.')" \
    "$(printf '.\torigin/development\tconflict\tapp\t-\t-')"
  is "usage: --against belongs to conflicts" "$(cd "$WL" && bash "$REPOS_SH" prs --against x 2>&1; echo "exit=$?")" \
    "$(printf 'repos: --against is for conflicts only\nexit=2')"
fi   # the conflicts sweeps' fixture
fi   # section 6

# --- 7. the story base (JSW-72) ---------------------------------------------------------
# A story's feature, with members: its branches set up as repos.sh cut leaves them (cut decides through the story
# machine since JSW-93, and scripts/check-machine.sh tests it): the story's branch in the root and in app, the
# feature's cut from it in the root, its parentbranch the story's. The rest of repos.sh reads the story's branch as
# every repo's base: provision cuts a member's feature branch from it, open-prs targets it, sync merges it, and
# provision --add grows the story into a member that hasn't its branch yet.
if runs; then
echo "repos.sh — the story base: provision, open-prs, sync (fake gh, real git)"
ns="sb"; mk5 "$ns" none; SM="$LAB/$ns/main"; SB=$E; F=feature/XX-61-app-piece; W61="$LAB/$ns/W61"
git -C "$SM" config "branch.$SB.parentbranch" development
SCA="$LAB/$ns/scratch-app"; git clone -q "git@github.com:$ns/app.git" "$SCA"; git -C "$SCA" switch -qc "$SB"
edit "$SCA" story.txt s "XX-8 the story's own commit in app"; STIP=$(git -C "$SCA" rev-parse HEAD)
git -C "$SM" branch "$F" "$SB"; git -C "$SM" push -q -u origin "$F"; git -C "$SM" config "branch.$F.parentbranch" "$SB"
git -C "$SM" worktree add -q "$W61" "$F"
is "provision --add app: a story's feature — app's branch cut, server pinned" "$(rp "$W61" provision --add app)" \
  "$(printf 'provisioned=app\npinned=server\nexit=0')"
is "  …from the story's branch, not development, its parentbranch the story's" \
  "$(git -C "$W61/app" branch --show-current) $(git -C "$W61/app" rev-parse HEAD) $(git -C "$W61/app" config "branch.$F.parentbranch")" \
  "$F $STIP $SB"
echo w > "$W61/app/w.txt"; git -C "$W61/app" add w.txt; git -C "$W61/app" commit -qm "XX-61 work"
is "push: the member with work" "$(rp "$W61" push)" "$(printf 'pushed=app\nexit=0')"
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 5 > "$FGH/next"; printf 'XX-61.\n' > "$LAB/$ns/body.md"
is "open-prs: app's PR, into the story's branch" "$(rp "$W61" open-prs --title "XX-61: x" --body-file "$LAB/$ns/body.md")" \
  "$(printf 'repo\tslug\tpr\taction\turl\napp\t%s/app\t5\tcreated\thttps://github.com/%s/app/pull/5\nexit=0' "$ns" "$ns")"
is "  …based on the story's branch, not development" "$(cat "$FGH/created")" "$ns/app $SB $F XX-61: x"
edit "$SCA" story2.txt s2 "XX-8 the story moves on"; STIP=$(git -C "$SCA" rev-parse HEAD)
is "sync: merges the story's branch, not development" "$(rp "$W61" sync)" "$(printf 'synced=app\nexit=0')"
git -C "$W61/app" merge-base --is-ancestor "$STIP" HEAD && ok "  …the story's new commit is in app's branch" \
  || no "  …the story's new commit $STIP isn't in app's branch"
is "provision --add server: the story grows into server first" "$(rp "$W61" provision --add server)" \
  "$(printf 'provisioned=app server\npinned=\nexit=0')"
is "  …server's origin has the story's branch (from its base) and the feature's, its parentbranch the story's" \
  "$(git ls-remote --heads "$LAB/$ns/remotes/server.git" "$SB" "$F" | wc -l | tr -d ' ') $(git -C "$W61/server" config "branch.$F.parentbranch")" "2 $SB"
fi   # section 7

# --- 7b. a hotfix with members (JSW-149) ------------------------------------------------------------------------------
# Every repo's base is its own production branch: the root's main, app's main, server's live (its own stack.d/stack.conf,
# JSW-148), each cut there with development's unreleased work left out. provision --add cuts each member's hotfix branch
# from it, open-prs targets it (and refuses a root --base that isn't production), prs reads it, sync merges it.
if runs; then
echo "repos.sh — a hotfix with members: each repo's production branch (fake gh, real git)"
ns="hf"; r="$LAB/$ns/remotes"; HM="$LAB/$ns/main"; H=hotfix/XX-70-prod-fix; WH="$LAB/$ns/WH"
mkdir -p "$r"
for n in parent app server; do git config --global "url.$r/$n.git.insteadOf" "git@github.com:$ns/$n.git"; done
mkremote "$r" app; mkremote "$r" server
git clone -q "git@github.com:$ns/server.git" "$LAB/$ns/srv"   # server's production is called live
sconf "$LAB/$ns/srv" none live
git -C "$LAB/$ns/srv" commit -qam "stack: production live"; git -C "$LAB/$ns/srv" push -q origin development
mkrepo "$r/seed-parent"; mkbranches "$r/seed-parent"; git clone -q --bare "$r/seed-parent" "$r/parent.git"
git clone -q "git@github.com:$ns/parent.git" "$HM"; mkdir -p "$HM/.jst"
printf 'PROJECT-KEY=XX\n' > "$HM/.jst/jira-sdlc-tools.env"
git -C "$HM" submodule add -q -b development "git@github.com:$ns/app.git" app
git -C "$HM" submodule add -q -b development "git@github.com:$ns/server.git" server
setmembers "$HM" "app server"
git -C "$HM" add .jst stack.d; git -C "$HM" commit -qm members; git -C "$HM" push -q origin development
# Released: each repo's production at what development has now; then the sprint goes on, unreleased.
git -C "$HM" push -q origin development:main
git -C "$HM/app" push -q origin development:main; git -C "$HM/server" push -q origin development:live
APROD=$(git -C "$HM/app" rev-parse HEAD); SPROD=$(git -C "$HM/server" rev-parse HEAD)
edit "$HM/app" sprint.txt s "XX-69 sprint work, unreleased"; edit "$HM/server" sprint.txt s "XX-69 sprint work, unreleased"
git -C "$HM" add app server; git -C "$HM" commit -qm "XX-69: land app server"; git -C "$HM" push -q origin development
# The assigner's hotfix: cut from origin/main, its parentbranch main (jira-task-assigner 5C).
git -C "$HM" fetch -q origin; git -C "$HM" branch "$H" origin/main; git -C "$HM" push -q -u origin "$H"
git -C "$HM" config "branch.$H.parentbranch" main; git -C "$HM" worktree add -q "$WH" "$H"
is "hotfix: provision --add \"app server\": each member's hotfix branch cut and pushed" "$(rp "$WH" provision --add "app server")" \
  "$(printf 'provisioned=app server\npinned=\nexit=0')"
is "  …from each member's own production, never development (its sprint work left out)" \
  "$(git -C "$WH/app" rev-parse HEAD) $(git -C "$WH/server" rev-parse HEAD)" "$APROD $SPROD"
is "  …each one's parentbranch its production" \
  "$(git -C "$WH/app" config "branch.$H.parentbranch") $(git -C "$WH/server" config "branch.$H.parentbranch")" "main live"
for m in app server; do echo f > "$WH/$m/fix.txt"; git -C "$WH/$m" add fix.txt; git -C "$WH/$m" commit -qm "XX-70 the fix in $m"; done
is "hotfix: push: both members" "$(rp "$WH" push)" "$(printf 'pushed=app server\nexit=0')"
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 20 > "$FGH/next"; printf 'XX-70.\n' > "$LAB/$ns/body.md"
is "hotfix: open-prs refuses a root --base that isn't production, opening nothing" \
  "$(rp "$WH" open-prs --title "XX-70: fix" --body-file "$LAB/$ns/body.md" --base development)" \
  "$(printf 'error=%s is a hotfix: its PRs go into each repo'"'"'s production branch, the root'"'"'s main, not '"'"'development'"'"' — nothing opened\nexit=1' "$H")"
is "  …nothing created" "$(cat "$FGH/created" 2>/dev/null)" ""
is "hotfix: open-prs: each member's PR, into its own production" \
  "$(rp "$WH" open-prs --title "XX-70: fix" --body-file "$LAB/$ns/body.md" --base main | cut -f1,2,4)" \
  "$(printf 'repo\tslug\taction\napp\t%s/app\tcreated\nserver\t%s/server\tcreated\nexit=0' "$ns" "$ns")"
is "  …app's into main, server's into live" "$(cut -d' ' -f1-3 "$FGH/created")" "$(printf '%s/app main %s\n%s/server live %s' "$ns" "$H" "$ns" "$H")"
is "hotfix: open-prs with no --base: the root's production too" \
  "$(rp "$WH" open-prs --title "XX-70: fix" --body-file "$LAB/$ns/body.md" | cut -f1,4)" "$(printf 'repo\taction\napp\texists\nserver\texists\nexit=0')"
is "hotfix: prs reads each repo's PR on its production" "$(rp "$WH" prs | cut -f1,4,5)" \
  "$(printf 'repo\tstate\tbase\n.\tnone\t-\napp\tOPEN\tmain\nserver\tOPEN\tlive\nexit=0')"
git -C "$LAB/$ns/srv" fetch -q origin; git -C "$LAB/$ns/srv" switch -qc live origin/live
edit "$LAB/$ns/srv" live.txt l "a fix straight on live"
LTIP=$(git -C "$LAB/$ns/srv" rev-parse HEAD)
is "hotfix: sync merges each member's production, not development" "$(rp "$WH" sync)" "$(printf 'synced=app server\nexit=0')"
is "  …server has live's new commit, and still none of development's sprint work" \
  "$(git -C "$WH/server" merge-base --is-ancestor "$LTIP" HEAD && echo live) $(git -C "$WH/server" ls-files sprint.txt | wc -l | tr -d ' ')" "live 0"
# A member whose document names no production can't take part in a hotfix: provision says which, and why.
git -C "$WH/app" switch -q --detach; git -C "$WH/app" branch -q -D "$H"; git -C "$WH/app" push -q origin --delete "$H"
sed -i '/^PRODUCTION_BRANCH=/d' "$WH/app/stack.d/stack.conf"
is "hotfix: a member with no production recorded is refused, naming it" \
  "$(rp "$WH" provision --add app | grep -c "^error=app: its production branch (a hotfix's base) can't be read: app/stack.d/stack.conf sets no PRODUCTION_BRANCH")" 1
git -C "$WH/app" checkout -q -- stack.d/stack.conf
fi   # section 7b

# --- 8. playgrounds: playground, diff, to-issue (JSW-120) -------------------------------------------------------------
# A worktree with no issue, from the main checkout: its branch in every repo, nothing pushed; its instance recorded (a
# stack under the contract, a scratch HOME) and started (./stack start, no hook: JSW-133); diff per repo; to-issue renames
# it into an issue's.
if runs; then
echo "repos.sh — playground, diff, to-issue (fake gh, real git)"
PGHOME="$LAB/pghome"; mkdir -p "$PGHOME"
pgrp() { HOME="$PGHOME" rp "$@"; }      # the instance's claims under a scratch HOME
pgrpc() { HOME="$PGHOME" rpc "$@"; }
ns="pg"; mk5 "$ns" none; PM="$LAB/$ns/main"; PWT="$LAB/$ns/wts"; mkdir -p "$PWT"
# The project's stack under the contract (a resources.conf no other check uses). Its clone is the contract's (stack
# contract 4): playground/<name> in the root and every member from origin, the worktree in STACK_WORKTREES_DIR,
# PLAYGROUND_RANGE's lowest free N recorded in its home's owner file (exclusively), its last stdout line the playground;
# FAKE_CLONE_FAIL fails its bootstrap step (the worktree stands, the line printed). Its start says what it got and ends
# on the contract's {"instance": N, "urls": …} line; FAKE_START_FAIL fails it.
cat > "$PM/stack" <<'STACK'
#!/usr/bin/env bash
# stack-contract: 4
set -u
if [ "${1:-}" = start ]; then
  [ "${2:-}" = --instance ] || exit 2
  echo "start: instance=$3 in $(basename "$PWD")" >&2
  [ -z "${FAKE_START_FAIL:-}" ] || echo "NOT DONE: an earlier step's, not why this one failed" >&2
  echo "::step::Start the services" >&2
  [ -z "${FAKE_START_FAIL:-}" ] || { echo "start: failing on purpose" >&2; echo "NOT DONE: the main checkout's database isn't running: start it there, then start again" >&2; echo "::step-failed::Start the services (exit 1)" >&2; exit 1; }
  printf '{"instance": %s, "urls": {"web app": "http://i%s.localhost:1"}}\n' "$3" "$3"; exit 0
fi
[ "${1:-}" = clone ] || exit 2
name=$2 base=development; [ "${3:-}" = --base ] && base=$4
b="playground/$name" wt="${STACK_WORKTREES_DIR:?}/worktree-playground-$name"
for m in . $(git config -f .gitmodules --get-regexp '\.path$' | awk '{print $2}'); do
  ! git -C "$m" show-ref -q --verify "refs/heads/$b" || { echo "refused: the branch $b already exists in $m" >&2; exit 2; }
done
echo "::step::Make the worktree" >&2
git fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" && git worktree add -q --no-track -b "$b" "$wt" "refs/remotes/origin/$base" \
  && git -C "$wt" submodule update -q --init --recursive || exit 1
for m in $(git config -f .gitmodules --get-regexp '\.path$' | awk '{print $2}'); do
  mb=$(git config -f .gitmodules "submodule.$m.branch" || echo "$base")
  git -C "$wt/$m" fetch -q origin "+refs/heads/$mb:refs/remotes/origin/$mb" && git -C "$wt/$m" switch -q --no-track -c "$b" "refs/remotes/origin/$mb" || exit 1
done
[ -z "${FAKE_CLONE_OFFBRANCH:-}" ] || git -C "$wt/server" switch -q -c elsewhere   # a clone that left a member off it
for ((n = 128; n <= 191; n++)); do
  mkdir -p "$HOME/.local/state/jstpg/i$n" && ( set -C; readlink -f "$wt" > "$HOME/.local/state/jstpg/i$n/owner" ) 2>/dev/null && break
done
echo "::step::Bootstrap instance $n" >&2
rc=0; [ -z "${FAKE_CLONE_FAIL:-}" ] || { echo "::step-failed::Bootstrap instance $n (exit 1)" >&2; rc=1; }
printf '{"playground": {"name": "%s", "path": "%s", "branch": "%s", "instance": %s}}\n' "$name" "$wt" "$b" "$n"
exit $rc
STACK
chmod +x "$PM/stack"
mkdir -p "$PM/stack.d"; printf 'NAME_PREFIX=jstpg\nISSUE_RANGE=64-127\nPLAYGROUND_RANGE=128-191\nJOB_RANGE=192-223\nTRIAL_RANGE=224-239\n' > "$PM/stack.d/resources.conf"
# A hook a stack project may still carry: never run (no hook for a stack project, JSW-133).
printf '#!/usr/bin/env bash\necho "boot: ran" >&2; exit 9\n' > "$PM/.jst/bootstrap.sh"
git -C "$PM" add stack stack.d .jst/bootstrap.sh; git -C "$PM" commit -qm "the stack"; git -C "$PM" push -q origin development
withtok "$PM"; printf 'WORKTREES_DIR=%s\n' "$PWT" >> "$PM/.jst/jira-sdlc-tools.local.env"
PG="$PWT/worktree-playground-tab-layout"; PB=playground/tab-layout
cr repos-playground made pgrpc "$PM" playground tab-layout
is "playground: the worktree, on $PB" "$(git -C "$PG" branch --show-current)" "$PB"
is "  …every member on $PB too" "$(git -C "$PG/app" branch --show-current) $(git -C "$PG/server" branch --show-current)" "$PB $PB"
is "  …each repo's parentbranch its base" \
  "$(for d in "$PG" "$PG/app" "$PG/server"; do git -C "$d" config "branch.$PB.parentbranch"; done | paste -sd' ' -)" "development development development"
is "  …tracking nothing, pushed nowhere" \
  "$(for d in "$PG" "$PG/app" "$PG/server"; do git -C "$d" rev-parse -q --verify '@{u}' >/dev/null 2>&1 && echo tracks; git -C "$d" ls-remote --heads origin "$PB"; done | wc -l | tr -d ' ')" 0
is "  …the main checkout's members didn't move" "$(git -C "$PM/app" branch --show-current)" development
# owned_by <checkout>: the Ns whose owner file names it (./stack's own record, stack contract 4)
owned_by() { grep -lx "$(readlink -f "$1")" "$PGHOME/.local/state/jstpg"/i*/owner 2>/dev/null | sed 's|.*/i\([0-9]*\)/owner|\1|' | paste -sd' ' -; }
is "  …its instance recorded for the worktree's path" "$(owned_by "$PG")" 128   # PLAYGROUND_RANGE's lowest free N
cr repos-playground exists pgrpc "$PM" playground tab-layout
cr repos-playground invalid-name pgrpc "$PM" playground Tab_Layout
cr repos-playground not-main pgrpc "$PG" playground other
git -C "$PM/server" branch -q playground/taken
cr repos-playground clone-refused pgrpc "$PM" playground taken   # a branch already in a member: ./stack clone refuses
is "  …no worktree, no branch in the root" "$([ -e "$PWT/worktree-playground-taken" ] && echo wt; git -C "$PM" branch --list playground/taken)" ""
git -C "$PM/server" branch -q -D playground/taken
# diff: nothing yet, then a commit in one member (and a stray file in the root's .jst/, which isn't work)
cr repos-diff clean pgrpc "$PG" diff
echo ok > "$PG/.jst/scratch.txt"   # untracked under .jst/: a provisioning copy's place, never work
echo tabs > "$PG/app/tabs.txt"; git -C "$PG/app" add tabs.txt; git -C "$PG/app" commit -qm "tab layout"
echo note > "$PG/app/notes.txt"
cr repos-diff member pgrpc "$PG" diff --fetch
is "diff: the untouched repos changed nothing" "$(pgrp "$PG" diff | grep -E '^(repo|changed)=' | paste -sd' ' -)" \
  "repo=. changed=no repo=app changed=yes repo=server changed=no"
cr repos-diff error pgrpc "$PG" diff --base nope
# to-issue: refused while a repo is dirty, or the target exists; then renamed and pushed, members first.
cr repos-to-issue dirty pgrpc "$PG" to-issue XX-1 x
rm "$PG/app/notes.txt"
git -C "$PG/server" branch -q feature/XX-1-x
cr repos-to-issue exists pgrpc "$PG" to-issue XX-1 x
git -C "$PG/server" branch -q -D feature/XX-1-x
is "to-issue: not a playground's worktree refuses" "$(pgrp "$PM" to-issue XX-1 x)" \
  "$(printf "error=the root is on 'development', not a playground/* branch: nothing renamed\nexit=1")"
cr repos-to-issue pushed pgrpc "$PG" to-issue XX-1 x --push
is "  …every repo on feature/XX-1-x, its parentbranch kept" \
  "$(for d in "$PG" "$PG/app" "$PG/server"; do printf '%s:%s ' "$(git -C "$d" branch --show-current)" "$(git -C "$d" config branch.feature/XX-1-x.parentbranch)"; done)" \
  "feature/XX-1-x:development feature/XX-1-x:development feature/XX-1-x:development "
is "  …on every origin, tracked" \
  "$(for d in "$PG" "$PG/app" "$PG/server"; do git -C "$d" rev-parse --abbrev-ref '@{u}'; done | paste -sd' ' -)" \
  "origin/feature/XX-1-x origin/feature/XX-1-x origin/feature/XX-1-x"
is "  …no playground branch left" "$(for d in "$PG" "$PG/app" "$PG/server"; do git -C "$d" branch --list "$PB"; done)" ""
is "  …the instance's record stays" "$(owned_by "$PG")" 128
is "  …and the issue's own verbs take it: provision" "$(pgrp "$PG" provision)" "$(printf 'provisioned=app server\npinned=\nexit=0')"
# A start that fails leaves the playground made (exit 3); git worktree remove --force then loses a member's
# playground commits: its git dir is inside the worktree's (the web app's Discard says so, JSW-122).
FAKE_START_FAIL=1 cr repos-playground start-failed pgrpc "$PM" playground scratch
PS="$PWT/worktree-playground-scratch"
# ./stack clone failing after the worktree (its bootstrap step): made, not ready, nothing started (exit 3); refused (its
# reason relayed): nothing made (exit 1).
FAKE_CLONE_FAIL=1 cr repos-playground clone-failed pgrpc "$PM" playground broken
is "  …the clone's worktree stands" "$(git -C "$PWT/worktree-playground-broken" branch --show-current)" playground/broken
# jira-sdlc's part failing after a clone that worked: the worktree stands, so made, not ready (exit 3), never error=.
FAKE_CLONE_OFFBRANCH=1 cr repos-playground after-clone-failed pgrpc "$PM" playground offbranch
is "  …its worktree stands" "$(git -C "$PWT/worktree-playground-offbranch" branch --show-current)" playground/offbranch
echo lost > "$PS/app/lost.txt"; git -C "$PS/app" add lost.txt; git -C "$PS/app" commit -qm lost; LOST=$(git -C "$PS/app" rev-parse HEAD)
is "  …a member's git dir lives in the worktree's" "$(git -C "$PS/app" rev-parse --git-dir | sed "s#$LAB#<LAB>#")" \
  "<LAB>/$ns/main/.git/worktrees/worktree-playground-scratch/modules/app"
git -C "$PM" worktree remove --force "$PS" 2>/dev/null
is "git worktree remove --force: the worktree is gone" "$([ -e "$PS" ] && echo there)" ""
is "  …and with it the member's playground commit (in no other clone)" \
  "$(for d in "$PM/app" "$LAB/$ns/remotes/app.git"; do git -C "$d" cat-file -e "$LOST^{commit}" 2>/dev/null && echo "$d"; done)" ""
is "  …the root's branch stays (delete it by hand)" "$(git -C "$PM" branch --list playground/scratch | tr -d ' *')" playground/scratch
# A single repo: the root alone, with no stack and no bootstrap.
SP="$LAB/solopg"; git clone -q git@github.com:acme/solo.git "$SP"; mkdir -p "$SP/.jst" "$LAB/solopg-wts"
printf 'PROJECT-KEY=XX\n' > "$SP/.jst/jira-sdlc-tools.env"
withtok "$SP"; printf 'WORKTREES_DIR=%s\n' "$LAB/solopg-wts" >> "$SP/.jst/jira-sdlc-tools.local.env"
printf '/.jst/\n' >> "$(git -C "$SP" rev-parse --path-format=absolute --git-path info/exclude)"   # a project that keeps .jst/ untracked
# A ./stack under an older contract: refused, nothing made (no compatibility: /stack:build regenerates it), never the
# git path.
printf '#!/usr/bin/env bash\n# stack-contract: 2\n' > "$SP/stack"; chmod +x "$SP/stack"
cr repos-playground old-stack pgrpc "$SP" playground tab-layout
is "  …nothing made" "$([ -e "$LAB/solopg-wts/worktree-playground-tab-layout" ] && echo there; git -C "$SP" branch --list "$PB")" ""
rm -f "$SP/stack"
cr repos-playground single pgrpc "$SP" playground tab-layout
SPG="$LAB/solopg-wts/worktree-playground-tab-layout"
is "single: the worktree on $PB, its parentbranch the base" "$(git -C "$SPG" branch --show-current) $(git -C "$SPG" config "branch.$PB.parentbranch")" "$PB development"
is "  …its .jst/ provisioned (untracked, not work)" "$([ -f "$SPG/.jst/jira-sdlc-tools.env" ] && echo yes) $(pgrp "$SPG" diff | grep '^changed=')" "yes changed=no"
echo x > "$SPG/x.txt"; git -C "$SPG" add x.txt; git -C "$SPG" commit -qm "x"
is "single: diff names the root's commit and file" "$(pgrp "$SPG" diff | grep -E '^(repo|changed|ahead|file)=' | paste -sd' ' -)" \
  "$(printf 'repo=. changed=yes ahead=1 file=A\tx.txt')"
is "single: to-issue --push renames and pushes the root" "$(pgrp "$SPG" to-issue XX-2 solo --push)" \
  "$(printf 'from=%s\nbranch=feature/XX-2-solo\nbase=development\nrenamed=.\npushed=.\nexit=0' "$PB")"
is "  …it's on the origin" "$(git -C "$SPG" ls-remote --heads origin feature/XX-2-solo | wc -l | tr -d ' ')" 1
fi   # section 8

# --- 9. deliver (JSW-132) ---------------------------------------------------------------------------------------------
# A tool's local branch (the stack plugin's stack/build), never pushed, delivered from the main checkout: members whose
# pointer it moved first (their own stack/build, into their own base), the root last; again: the PRs exist; a diverged
# origin branch replaced once its PR merged (its tip that PR's head), refused while one is open, or when no merged or
# closed PR ended on it; a single repo; the refusals (any other branch, nothing to deliver, a non-member's pointer); the
# merge base, not the base's tip; a member set to ignore = all still delivered.
if runs; then
echo "repos.sh — deliver (fake gh, real git)"
ns="dl"; mk5 "$ns" none; DM="$LAB/$ns/main"; DW="$LAB/$ns/wt-build"; SB=stack/build
withtok "$DM"
git -C "$DM" submodule update -q --init
git -C "$DM" worktree add -q -b "$SB" "$DW" development
mkdir -p "$DW/stack.d"; echo "# stack" > "$DW/stack.d/README.md"; git -C "$DW" add stack.d; git -C "$DW" commit -qm "stack build: new stack"
rmdir "$DW/app" 2>/dev/null; git -C "$DM/app" worktree add -q -B "$SB" "$DW/app" "$(git -C "$DW" ls-tree HEAD -- app | awk '{print $3}')"
echo hook > "$DW/app/hook.sh"; git -C "$DW/app" add hook.sh; git -C "$DW/app" commit -qm "stack build: app's hook"
git -C "$DW" add app; git -C "$DW" commit -qm "stack build: app at its stack/build"
clearfgh; rm -rf "$FGH/body" "$FGH/created" "$FGH/edited" "$FGH/drafts"; echo 21 > "$FGH/next"
printf 'The stack, built.\n' > "$LAB/$ns/body.md"
cr repos-deliver delivered rpc "$DM" deliver --branch "$SB" --title "stack build: new stack" --body-file "$LAB/$ns/body.md"
is "  …app's PR into its base, then the root's (in that order)" "$(cut -d' ' -f1-3 "$FGH/created" | paste -sd';' -)" \
  "$ns/app development $SB;$ns/parent development $SB"
is "  …each branch on its origin, the local one's commit" \
  "$(for d in "$DM" "$DM/app"; do [ "$(git -C "$d" ls-remote origin "refs/heads/$SB" | cut -f1)" = "$(git -C "$d" rev-parse "$SB")" ] && echo on; done | paste -sd' ' -)" "on on"
is "  …server, whose pointer didn't move, takes no part" "$(git -C "$DM/server" ls-remote --heads origin "$SB" | wc -l | tr -d ' ')" 0
cr repos-deliver again rpc "$DM" deliver --branch "$SB" --title "stack build: new stack" --body-file "$LAB/$ns/body.md"
is "  …nothing created again" "$(wc -l < "$FGH/created" | tr -d ' ')" 2
# A run continued on the branch (state=continue): its new commit fast-forwards the open PR's branch.
echo more >> "$DW/stack.d/README.md"; git -C "$DW" commit -qam "stack build: more"
is "deliver: a new commit on the branch updates the open PRs" \
  "$(rp "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md" | sed -n '4,5p' | cut -f1,4 | paste -sd' ' -)" \
  "$(printf 'app\texists .\texists')"
is "  …origin's branch is the local one" "$(git -C "$DM" ls-remote origin "refs/heads/$SB" | cut -f1)" "$(git -C "$DM" rev-parse "$SB")"
# Someone's commit on the open PR's branch, and the local branch cut again (diverged): refused while the PR is open.
git -C "$DM" fetch -q origin "$SB"; git -C "$DM" worktree add -q --detach "$LAB/$ns/other" "origin/$SB"
echo theirs > "$LAB/$ns/other/theirs.txt"; git -C "$LAB/$ns/other" add theirs.txt; git -C "$LAB/$ns/other" commit -qm theirs
git -C "$LAB/$ns/other" push -q origin "HEAD:refs/heads/$SB"
git -C "$DW" reset -q --hard HEAD~1   # the local branch now lacks origin's two commits: diverged once it moves on
echo other > "$DW/stack.d/other.md"; git -C "$DW" add stack.d/other.md; git -C "$DW" commit -qm "stack build: other"
cr repos-deliver diverged-open rpc "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md"
is "  …nothing of the root pushed: origin's branch is theirs" \
  "$(git -C "$DM" ls-remote origin "refs/heads/$SB" | cut -f1)" "$(git -C "$LAB/$ns/other" rev-parse HEAD)"
# The PRs merged (the last delivery), origin's branch their head: the diverged branch is replaced, and new PRs opened.
echo 22 > "$FGH/next"; mkdir -p "$FGH/heads"
for r in app parent; do sed -i 's/\tOPEN\t/\tMERGED\t/' "$FGH/prs/$(printf '%s@%s' "${ns}_$r" "${SB//\//%}")"; done
git -C "$LAB/$ns/other" rev-parse HEAD > "$FGH/heads/$(printf '%s@%s' "${ns}_parent" "${SB//\//%}")"
cr repos-deliver replaced rpc "$DM" deliver --branch "$SB" --title "stack build: again" --body-file "$LAB/$ns/body.md" --draft
is "  …origin's branch is the local one again" "$(git -C "$DM" ls-remote origin "refs/heads/$SB" | cut -f1)" "$(git -C "$DM" rev-parse "$SB")"
is "  …the new PRs are drafts" "$(paste -sd' ' "$FGH/drafts" 2>/dev/null)" "$ns/app#22 $ns/parent#22"
# The refusals: no local branch, an issue's branch, a base, its PRs unknown.
cr repos-deliver no-branch rpc "$DM" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md"
is "deliver: an issue's branch is a usage error" "$(rp "$DM" deliver --branch "$E" --title t --body-file "$LAB/$ns/body.md")" "exit=2"
# The reviewer's reproduction (JSW-132 round 2): a stale local base, delivered, rewound origin's. Any branch but the
# stack plugin's two is refused before anything is read.
devtip=$(git -C "$DM" ls-remote origin refs/heads/development | cut -f1)
for b in development main stack/other; do
  is "deliver: --branch $b is a usage error" "$(rp "$DM" deliver --branch "$b" --title t --body-file "$LAB/$ns/body.md")" "exit=2"
done
is "  …origin's development untouched" "$(git -C "$DM" ls-remote origin refs/heads/development | cut -f1)" "$devtip"
echo "gh: HTTP 502" > "$FGH/prs/$(printf '%s@%s' "${ns}_parent" "${SB//\//%}").error"
cr repos-deliver unknown rpc "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md"
rm -f "$FGH/prs/$(printf '%s@%s' "${ns}_parent" "${SB//\//%}").error"
# A branch pushed some other way (no PR from it ever) that the local one lacks: refused, never replaced.
rm -f "$FGH/prs/$(printf '%s@%s' "${ns}_app" "${SB//\//%}")"
git -C "$DM/app" fetch -q origin "$SB"; git -C "$DM/app" worktree add -q --detach "$LAB/$ns/app-other" "origin/$SB"
echo theirs > "$LAB/$ns/app-other/theirs.txt"; git -C "$LAB/$ns/app-other" add theirs.txt; git -C "$LAB/$ns/app-other" commit -qm theirs
git -C "$LAB/$ns/app-other" push -q origin "HEAD:refs/heads/$SB"
cr repos-deliver diverged-no-pr rpc "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md"
is "  …app's origin branch is still theirs" "$(git -C "$DM/app" ls-remote origin "refs/heads/$SB" | cut -f1)" \
  "$(git -C "$LAB/$ns/app-other" rev-parse HEAD)"
# Its PR closed, but someone pushed after it ended: origin's tip isn't that PR's head, so still refused.
printf '30\tCLOSED\tdevelopment\thttps://github.com/%s/app/pull/30\n' "$ns" > "$FGH/prs/$(printf '%s@%s' "${ns}_app" "${SB//\//%}")"
git -C "$LAB/$ns/app-other" rev-parse HEAD~1 > "$FGH/heads/$(printf '%s@%s' "${ns}_app" "${SB//\//%}")"
is "deliver: a closed PR's branch moved since: refused" \
  "$(rp "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md" | grep -E '^(error|exit)=' | paste -sd' ' -)" \
  "error=app: origin's stack/build has commits the local one lacks, and isn't a merged or closed PR's head: replace or delete it by hand, nothing of it pushed exit=1"
# Nothing to deliver: a branch with no commit its base lacks (a re-run that changed nothing).
git -C "$DM" branch -q --no-track stack/survey origin/development
cr repos-deliver nothing rpc "$DM" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md"
git -C "$DM" branch -q -D stack/survey
# Measured from the merge base: the base moved app's pointer during the run, and app's local stack/survey is a stale,
# unmerged one. The branch didn't move app, so app takes no part (measured from the base's tip, it would be pushed).
old=$(git -C "$DM" rev-parse origin/development)
git -C "$DM/app" switch -q development; echo base > "$DM/app/base.txt"; git -C "$DM/app" add base.txt
git -C "$DM/app" commit -qm "base moves app"; git -C "$DM/app" push -q origin development
git -C "$DM/app" branch stack/survey HEAD~1; git -C "$DM/app" switch -q stack/survey
echo stale > "$DM/app/stale.txt"; git -C "$DM/app" add stale.txt; git -C "$DM/app" commit -qm stale; git -C "$DM/app" switch -q development
git -C "$DM" add app; git -C "$DM" commit -qm "app moved"; git -C "$DM" push -q origin development
git -C "$DM" worktree add -q -b stack/survey "$LAB/$ns/wt-survey" "$old"
mkdir -p "$LAB/$ns/wt-survey/stack.d"; echo "# survey" > "$LAB/$ns/wt-survey/stack.d/STACK.md"
git -C "$LAB/$ns/wt-survey" add stack.d; git -C "$LAB/$ns/wt-survey" commit -qm "stack survey"
echo 40 > "$FGH/next"
is "deliver: the base's pointer move isn't the branch's: the root alone" \
  "$(rp "$DM" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md" | sed -n '4,$p' | cut -f1,4 | paste -sd' ' -)" \
  "$(printf '.\tcreated exit=0')"
is "  …app's stale stack/survey stays local" "$(git -C "$DM/app" ls-remote --heads origin stack/survey | wc -l | tr -d ' ')" 0
# A submodule outside MEMBERS moved to a commit its origin lacks: refused before anything is pushed (it can't be
# delivered, and the root's push would be refused after the members' were).
setmembers "$DM" app
git -C "$DM/server" commit -q --allow-empty -m "server, unpushed"
git -C "$LAB/$ns/wt-survey" update-index --cacheinfo "160000,$(git -C "$DM/server" rev-parse HEAD),server"
git -C "$LAB/$ns/wt-survey" commit -qm "stack survey: server"
before=$(git -C "$DM" ls-remote origin refs/heads/stack/survey | cut -f1)
is "deliver: a non-member's unpushed pointer is refused, nothing delivered" \
  "$(rp "$DM" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md" | sed 's/records [0-9a-f]*/records <sha>/')" \
  "$(printf "error=server: stack/survey records <sha>, which its origin lacks, and it isn't one of MEMBERS (stack.d/stack.conf), so it can't be delivered: add it to MEMBERS, or push it, nothing delivered\nexit=1")"
is "  …the root's branch untouched" "$(git -C "$DM" ls-remote origin refs/heads/stack/survey | cut -f1)" "$before"
git -C "$DM" checkout -q -- stack.d/stack.conf
# A member git is told to ignore (submodule.app.ignore = all, JSW-132 round 2's finding): its pointer still moved, so
# it is still delivered, first (the JSW-104 rule: a pointer move is read with --ignore-submodules=none).
ns="dlig"; mk5 "$ns" none; DM="$LAB/$ns/main"; DW="$LAB/$ns/wt-build"
withtok "$DM"
git -C "$DM" submodule update -q --init
git -C "$DM" worktree add -q -b "$SB" "$DW" development
rmdir "$DW/app" 2>/dev/null; git -C "$DM/app" worktree add -q -B "$SB" "$DW/app" "$(git -C "$DW" ls-tree HEAD -- app | awk '{print $3}')"
echo hook > "$DW/app/hook.sh"; git -C "$DW/app" add hook.sh; git -C "$DW/app" commit -qm "stack build: app's hook"
git -C "$DW" add app; git -C "$DW" commit -qm "stack build: app at its stack/build"
git -C "$DM" config submodule.app.ignore all
clearfgh; rm -rf "$FGH/body" "$FGH/created" "$FGH/edited" "$FGH/drafts"; echo 50 > "$FGH/next"
printf 'The stack, built.\n' > "$LAB/$ns/body.md"
is "deliver: a member set to ignore = all is still delivered, then the root" \
  "$(rp "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md" | sed -n '4,$p' | cut -f1,4 | paste -sd' ' -)" \
  "$(printf 'app\tcreated .\tcreated exit=0')"
is "  …app's branch on its origin, the local one's commit" \
  "$(git -C "$DM/app" ls-remote origin "refs/heads/$SB" | cut -f1)" "$(git -C "$DM/app" rev-parse "$SB")"
# A single repo: the root alone.
echo 22 > "$FGH/next"
DS="$LAB/dlsolo"; git clone -q git@github.com:acme/solo.git "$DS"; mkdir -p "$DS/.jst"
printf 'PROJECT-KEY=XX\n' > "$DS/.jst/jira-sdlc-tools.env"; withtok "$DS"
printf '/.jst/\n' >> "$(git -C "$DS" rev-parse --path-format=absolute --git-path info/exclude)"
git -C "$DS" switch -qc stack/survey; mkdir -p "$DS/stack.d"; echo "# survey" > "$DS/stack.d/STACK.md"
git -C "$DS" add stack.d; git -C "$DS" commit -qm "stack survey: stack.d/STACK.md"; git -C "$DS" switch -q development
cr repos-deliver single rpc "$DS" deliver --branch stack/survey --title "stack survey: stack.d/STACK.md" --body-file "$LAB/$ns/body.md"
# JSW-148: a first survey: the root records no branches yet, so the base is the one the delivered branch records; with
# none there either, refused naming /stack:survey, nothing pushed.
DF="$LAB/dlfirst"; git clone -q git@github.com:acme/solo.git "$DF"; mkdir -p "$DF/.jst"
printf 'PROJECT-KEY=XX\n' > "$DF/.jst/jira-sdlc-tools.env"; withtok "$DF"
printf '/.jst/\n' >> "$(git -C "$DF" rev-parse --path-format=absolute --git-path info/exclude)"
git -C "$DF" rm -q stack.d/stack.conf; git -C "$DF" commit -qm "no record yet"
git -C "$DF" switch -qc stack/survey; mkdir -p "$DF/stack.d"; printf '# survey\n' > "$DF/stack.d/STACK.md"
git -C "$DF" add stack.d; git -C "$DF" commit -qm "stack survey: no line"; git -C "$DF" switch -q development
is "deliver: neither the root nor the branch records a base: refused, naming /stack:survey" \
  "$(rp "$DF" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md" | grep -c '^error=no base: no stack.d/stack.conf: .*run /stack:survey, nor does stack/survey record one')" 1
git -C "$DF" switch -q stack/survey; sconf "$DF" none main; git -C "$DF" add stack.d
git -C "$DF" commit -qm "stack survey: the record"; git -C "$DF" switch -q development
clearfgh; rm -rf "$FGH/body" "$FGH/created"; echo 23 > "$FGH/next"
is "deliver: a first survey goes into the base its own record names" \
  "$(rp "$DF" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md" | grep '^base=')" "base=development"
# JSW-137: a stack/build whose ./stack is under contract 4 (JSW-151) ends jira-sdlc's .jst hooks: a commit on it removes the ones
# it tracks, before the push (the build's worktree follows it); an older contract, a stack/survey or none tracked: none.
ns="dlhk"; mk5 "$ns" none; DM="$LAB/$ns/main"; DW="$LAB/$ns/wt-build"
withtok "$DM"
printf '#!/usr/bin/env bash\n' > "$DM/.jst/bootstrap.sh"; printf '#!/usr/bin/env bash\n' > "$DM/.jst/teardown.sh"
printf 'x\n' > "$DM/.jst/bootstrap.ps1.txt"   # a look-alike, kept
git -C "$DM" add .jst/bootstrap.sh .jst/teardown.sh .jst/bootstrap.ps1.txt; git -C "$DM" commit -qm hooks; git -C "$DM" push -q origin development
git -C "$DM" worktree add -q -b "$SB" "$DW" development
printf '#!/usr/bin/env bash\n# stack-contract: 2\n' > "$DW/stack"; git -C "$DW" add stack; git -C "$DW" commit -qm "stack build: old"
git -C "$DM" branch -q stack/survey "$SB"
clearfgh; rm -rf "$FGH/body" "$FGH/created" "$FGH/edited" "$FGH/drafts"; echo 60 > "$FGH/next"
printf 'The stack, built.\n' > "$LAB/$ns/body.md"
is "deliver: a ./stack under an older contract keeps the hooks (no removed=, no commit)" \
  "$(rp "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md" | grep -c '^removed='):$(git -C "$DM" ls-tree --name-only "$SB" -- .jst/ | paste -sd' ' -)" \
  "0:.jst/bootstrap.ps1.txt .jst/bootstrap.sh .jst/jira-sdlc-tools.env .jst/teardown.sh"
printf '#!/usr/bin/env bash\n# stack-contract: 4\n' > "$DW/stack"; git -C "$DW" commit -qam "stack build: contract 4"
git -C "$DM" branch -q -f stack/survey "$SB"; echo 61 > "$FGH/next"
is "deliver: a stack/survey under contract 4 keeps them too" \
  "$(rp "$DM" deliver --branch stack/survey --title t --body-file "$LAB/$ns/body.md" | grep -c '^removed='):$(git -C "$DM" rev-parse stack/survey)" \
  "0:$(git -C "$DM" rev-parse "$SB")"
echo changed >> "$DW/.jst/bootstrap.sh"; tip=$(git -C "$DM" rev-parse "$SB")
is "deliver: the build's worktree holding changes to a hook: refused, nothing committed or pushed" \
  "$(rp "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md"):$(git -C "$DM" rev-parse "$SB")" \
  "$(printf 'error=%s (on %s) has changes to .jst/bootstrap.sh .jst/teardown.sh: commit or undo them, nothing delivered\nexit=1' "${DW/#$LAB/<LAB>}" "$SB"):$tip"
git -C "$DW" checkout -q -- .jst/bootstrap.sh
cr repos-deliver hooks rpc "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md"
is "  …the branch's new commit removes exactly those, on top of the build's" \
  "$(git -C "$DM" rev-parse "$SB~1"):$(git -C "$DM" diff --name-status "$SB~1" "$SB" | paste -sd' ' -):$(git -C "$DM" log -1 --format=%s "$SB")" \
  "$tip:$(printf 'D\t.jst/bootstrap.sh D\t.jst/teardown.sh'):stack build: remove jira-sdlc's .jst hooks (./stack is under stack contract 4)"
is "  …pushed: origin's branch is the local one" "$(git -C "$DM" ls-remote origin "refs/heads/$SB" | cut -f1)" "$(git -C "$DM" rev-parse "$SB")"
is "  …the build's worktree follows it: the files gone, nothing uncommitted" \
  "$(ls "$DW/.jst" | paste -sd' ' -):$(git -C "$DW" status --porcelain):$(git -C "$DW" rev-parse HEAD)" \
  "bootstrap.ps1.txt jira-sdlc-tools.env::$(git -C "$DM" rev-parse "$SB")"
is "deliver again: none tracked, no commit" \
  "$(rp "$DM" deliver --branch "$SB" --title t --body-file "$LAB/$ns/body.md" | grep -c '^removed='):$(git -C "$DM" rev-parse "$SB~1")" "0:$tip"
fi   # section 9

unset GIT_CONFIG_GLOBAL

# A sweep asked for that didn't run proved nothing, and must not pass (JSW-109, JSW-112): every declared case of each
# verb swept (each named one, or every one) is reached exactly once per port, and nothing undeclared is. A case missed
# sits in no block `runs` takes for its verb (or is gone). Reaching its line counts, whatever SWEEP_SHARD left it (a
# shard may fail none of a sweep's calls).
if [ -n "$VSWEEP" ]; then
  while IFS= read -r c; do
    sw_on "${c%%: *}" || continue
    k=$(printf '%s' "$REACHED" | grep -cxF "$c")
    case "$k" in
      1) ;;
      0) no "sweep: $c: declared, never reached (its line sits in no block runs takes for ${c%%: *}, or is gone)" ;;
      *) no "sweep: $c: reached $k times (a label names one case: give each line its own)" ;;
    esac
  done <<< "$SWEEP_CASES"
  while IFS= read -r r; do
    [ -z "$r" ] || printf '%s\n' "$SWEEP_CASES" | grep -qxF "$r" \
      || no "sweep: $r: reached, never declared (add it to SWEEP_CASES)"
  done <<< "$REACHED"
else   # what CI sweeps (JSW-108: one repos-sweep job per verb) is every declared verb, and nothing else
  is "validator.yml: the repos-sweep matrix sweeps the declared verbs ($SWEEP_VERBS)" \
    "$(sed -n 's/^ *- {verb: \([a-z-]*\).*/\1/p' "$ROOT/.github/workflows/validator.yml" | sort -u | paste -sd' ' -)" \
    "$(printf '%s\n' $SWEEP_VERBS | sort | paste -sd' ' -)"
fi

echo
[ -n "$VSWEEP" ] || echo "check-repos: the verdict sweeps ($SWEEP_VERBS) not run: --sweep [<verb>…] runs them"
printf 'check-repos%s: %d passed, %d failed\n' "${VSWEEP:+ --sweep ${VONLY:-(every verb)}${SWEEP_SHARD:+, shard $SWEEP_SHARD}}" "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
