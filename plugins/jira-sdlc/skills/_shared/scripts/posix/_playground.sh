# _playground.sh — repos.sh's playground verbs (JSW-120, the story JSW-119): playground, diff and to-issue.
# Sourced by repos.sh, which provides ROOT, SC_DIR, ERRF, the OPT_* values, cfg, fail, repo_set, members_of, s_list
# and set_bases. POSIX only, as repos.sh.
#
# A playground is a worktree with no issue: live work first, an issue after (Convert to issue). `playground <name>`
# makes it from the main checkout (playground/<name> in the root and every member, nothing pushed, no PR, no Jira):
# through the project's ./stack clone when it follows the stack contract 4 (the stack makes the worktree and records
# its instance; this adds jira-sdlc's part, the parentbranch config and the local env, then starts the instance with
# ./stack start --instance N, JSW-133), else in git here, then the project's .jst/bootstrap.sh (a project with no
# stack); `diff` says what a worktree changed against each repo's base;
# `to-issue <KEY> <slug>` renames its branches in place to the issue's. The formats are contracts/repos-playground.txt,
# repos-diff.txt and repos-to-issue.txt.

PG_NAME_RE='[a-z0-9]+(-[a-z0-9]+)*'   # a playground's name, a slug's: lowercase letters, digits, single hyphens
STACK_MARKER='# stack-contract: 4'   # ./stack's second line, as statuscheck's stack row reads it

# first_err — the first non-blank line git wrote to ERRF.
first_err() { awk 'NF{print; exit}' "$ERRF"; }

# remote_has <dir> <branch> [<url>] — does origin (or <url>) have <branch>? 0 yes, 1 no, 2 can't tell (ERRF): a failed
# read is never "no" (JSW-104).
remote_has() {
  local rc
  $TMOUT_CMD git -C "$1" ls-remote --exit-code --heads "${3:-origin}" "refs/heads/$2" >/dev/null 2>"$ERRF"; rc=$?
  case "$rc" in 0) return 0 ;; 2) return 1 ;; *) return 2 ;; esac
}

# local_has <dir> <branch> — 0 when the repo at <dir> has the local branch, 1 when not, 2 when git can't tell.
local_has() {
  local rc
  git -C "$1" rev-parse -q --verify "refs/heads/$2" >/dev/null 2>"$ERRF"; rc=$?
  case "$rc" in 0) return 0 ;; 1) return 1 ;; *) return 2 ;; esac
}

# checked_out <dir> — the repo at <dir> is a checkout of its own (a member folder that isn't empty).
checked_out() { [ -e "$1/.git" ] && [ "$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)" = "$1" ]; }

# root_dirt <dir> — `git status --porcelain` of a workspace root: member pointers ignored (moving them is landing's
# job), and so are untracked .jst/ files (ensure_local_env's provisioning copies, in a project that keeps .jst/
# untracked). 1 when git fails (ERRF).
root_dirt() {
  local out
  out=$(git -C "$1" status --porcelain --ignore-submodules=all 2>"$ERRF") || return 1
  printf '%s\n' "$out" | awk 'NF && !/^\?\? \.jst(\/|$)/'
}

# --- playground <name> ------------------------------------------------------------------------------------------

PG_WT="" PG_BRANCH="" PG_MADE=""
# pg_undo — take back what this run made before it failed: the worktree (its members' git dirs are inside it) and the
# root's branch. Nothing was pushed, so nothing else exists.
pg_undo() {
  [ -n "$PG_MADE" ] || return 0
  git -C "$ROOT" worktree remove --force "$PG_WT" >/dev/null 2>&1 || { rm -rf "$PG_WT"; git -C "$ROOT" worktree prune >/dev/null 2>&1; }
  git -C "$ROOT" branch -q -D "$PG_BRANCH" >/dev/null 2>&1
  PG_MADE=""
}
pg_fail() { pg_undo; fail "$1"; }

# pg_after_clone <member rows> — jira-sdlc's part of a playground ./stack clone made: each repo's parentbranch (what the
# diff and the conversion read), the project's local env. 1 at the first failure, PG_REASON saying it.
PG_REASON=""
pg_after_clone() {
  local repo slug base role out
  git -C "$PG_WT" config "branch.$PG_BRANCH.parentbranch" "$ROOT_BASE" 2>"$ERRF" \
    || { PG_REASON="can't set the root's parentbranch: $(first_err)"; return 1; }
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    [ "$(git -C "$PG_WT/$repo" branch --show-current 2>/dev/null)" = "$PG_BRANCH" ] \
      || { PG_REASON="$repo isn't on $PG_BRANCH in $PG_WT after ./stack clone"; return 1; }
    git -C "$PG_WT/$repo" config "branch.$PG_BRANCH.parentbranch" "$base" 2>"$ERRF" \
      || { PG_REASON="$repo: can't set its parentbranch: $(first_err)"; return 1; }
  done <<EOF
$1
EOF
  [ -z "$1" ] || git -C "$ROOT" config push.recurseSubmodules check
  out=$(cd "$PG_WT" && bash "$SC_DIR/ensure_local_env.sh" 2>&1) \
    || { PG_REASON="ensure_local_env in $PG_WT: $(printf '%s\n' "$out" | awk 'NF{print; exit}')"; return 1; }
}

# pg_why <log> <what failed> — a reason=: what failed at which step, then the step's own words for it, its NOT DONE: lines
# (what is missing and how to put it right) on one line; a step that printed none: that the output says why.
pg_why() {
  local step why
  step=$(sed -n 's/^::step-failed::\(.*\) (exit [0-9]*)$/\1/p' "$1" | tail -1)
  why=$(awk '/^::step::/ { n = 0; next } /^[ \t]*NOT DONE:/ { sub(/^[ \t]+/, ""); sub(/[ \t]+$/, ""); said[++n] = $0 }
             END { for (i = 1; i <= n; i++) printf "%s%s", (i > 1 ? "; " : ""), said[i] }' "$1")
  printf '%s%s: %s' "$2" "${step:+ at \"$step\"}" "${why:-its output says why}"
}

v_playground() {
  local name="$OPT_KEY" set mem repo slug base role dir url wtdir rc out key inst="-" boot=absent urls="-" reason=""
  local members="" root_url sm m_url ilog line
  [ -n "$name" ] || die_usage "playground needs a name: repos.sh playground <name>"
  printf '%s' "$name" | grep -Eqx "$PG_NAME_RE" && [ "${#name}" -le 50 ] \
    || fail "invalid name '$name': lowercase letters, digits and single hyphens, starting and ending with a letter or digit, 50 characters at most"
  [ -d "$ROOT/.git" ] || fail "run playground from the main checkout, not from a worktree ($ROOT)"
  [ -z "$OPT_BASE" ] || set_bases
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  PG_BRANCH="playground/$name"
  wtdir=$(cfg WORKTREES_DIR || true)
  case "$wtdir" in /*) ;; *) fail "WORKTREES_DIR is unset or not an absolute path (.jst/jira-sdlc-tools.env): nowhere to add the worktree" ;; esac
  [ -d "$wtdir" ] || fail "WORKTREES_DIR ($wtdir) doesn't exist: create it, then run playground again"
  PG_WT="$wtdir/worktree-playground-$name"
  [ ! -e "$PG_WT" ] || fail "$PG_WT already exists: pick another name, or remove that worktree"
  [ -n "$ROOT_BASE" ] || fail "no base: $BASE_ERR — or pass --base <b>"

  # A ./stack that isn't under the stack contract 4 is refused, never the git path (no compatibility: the project
  # regenerates its stack with the stack plugin's /stack:build). The git path is only for a project with no ./stack.
  if [ -e "$ROOT/stack" ] && { [ "$(sed -n 2p "$ROOT/stack" 2>/dev/null)" != "$STACK_MARKER" ] || [ ! -x "$ROOT/stack" ]; }; then
    fail "this project's ./stack isn't under the stack contract 4: move it with the stack plugin's /stack:survey (contract 3), or regenerate it with /stack:build"
  fi
  if [ -e "$ROOT/stack" ]; then
    # The project's stack makes it (stack contract 4): ./stack clone, in the project's worktrees folder; its
    # progress on stderr, its last stdout line the playground. Refused (exit 2): nothing made, its reason relayed.
    ilog="$ERRF.clone"
    out=$(cd "$ROOT" && STACK_WORKTREES_DIR="$wtdir" ./stack clone "$name" --base "$ROOT_BASE" 2>"$ilog" </dev/null); rc=$?
    cat "$ilog" >&2
    line=$(printf '%s\n' "$out" | grep -E '^\{"playground":' | tail -1)
    if [ -z "$line" ]; then
      key=$(sed -n 's/^refused: //p' "$ilog" | tail -1); rm -f "$ilog"
      fail "./stack clone $([ "$rc" = 2 ] && echo refused || echo "exited $rc"), nothing made: ${key:-no reason given}"
    fi
    [ "$rc" = 0 ] || reason=$(pg_why "$ilog" "./stack clone failed")
    rm -f "$ilog"
    PG_WT=$(printf '%s' "$line" | jq -r '.playground.path') && inst=$(printf '%s' "$line" | jq -r '.playground.instance') \
      || fail "./stack clone's line isn't its contract's: $line"
    [ "$rc" = 0 ] || boot=skipped
    members=$(printf '%s\n' "$mem" | awk -F'\t' 'NF && $1 != "" {print $1}' | paste -sd' ' -)
    # jira-sdlc's part. The worktree stands from here on: a failure is "made, not ready" (exit 3, Discard removes it),
    # never error= ("nothing made").
    if ! pg_after_clone "$mem" && [ -z "$reason" ]; then boot=skipped; reason="made, but $PG_REASON"; fi
    # The instance the clone recorded, started by the stack itself (no hook for a stack project, JSW-133): its output
    # on stderr, its last line, {"instance": N, "urls": …}, relayed.
    if [ "$boot" != skipped ]; then
      ilog="$ERRF.start"
      ( cd "$PG_WT" && ./stack start --instance "$inst" ) > "$ilog" 2>&1 < /dev/null; rc=$?
      cat "$ilog" >&2
      out=$(grep -E '^\{"instance":' "$ilog" | tail -1); [ -z "$out" ] || urls=$out
      if [ "$rc" -eq 0 ]; then boot=ok; else boot=failed; reason=$(pg_why "$ilog" "./stack start --instance $inst exited $rc"); fi
      rm -f "$ilog"
    fi
  else
    pg_make "$wtdir" "$mem"; members=$PG_MEMBERS
  fi

  # A project with no stack: its bootstrap (it may start an instance), its output on stderr, its {"urls": …} line
  # relayed.
  if [ ! -e "$ROOT/stack" ] && [ "$boot" != skipped ] && [ -f "$PG_WT/.jst/bootstrap.sh" ]; then
    ilog="$ERRF.boot"
    ( cd "$PG_WT" && JST_ISSUE_KEY="" JST_WORKTREE_DIR="$PG_WT" JST_BRANCH="$PG_BRANCH" JST_PARENT_BRANCH="$ROOT_BASE" \
        JST_PROJECT_KEY="$(cfg 'PROJECT[-_]KEY' || true)" JST_MEMBERS="$members" \
        bash .jst/bootstrap.sh ) > "$ilog" 2>&1 < /dev/null; rc=$?
    cat "$ilog" >&2
    out=$(grep -E '^\{"urls":' "$ilog" | tail -1); [ -z "$out" ] || urls=$out
    if [ "$rc" -eq 0 ]; then boot=ok; else boot=failed; reason=$(pg_why "$ilog" "the bootstrap exited $rc"); fi
    rm -f "$ilog"
  fi
  printf 'playground=%s\nbranch=%s\nbase=%s\nworktree=%s\nmembers=%s\ninstance=%s\nbootstrap=%s\nurls=%s\n' \
    "$name" "$PG_BRANCH" "$ROOT_BASE" "$PG_WT" "$members" "$inst" "$boot" "$urls"
  if [ -n "$reason" ]; then printf 'reason=%s\n' "$reason"; exit 3; fi
  exit 0
}

# pg_make <worktrees dir> <members> — a project with no ./stack at all: the worktree and branches made here, in git
# (no instance). The branch exists nowhere yet: not in the root, nor in any member, locally or on its origin. PG_MEMBERS
# the members made.
PG_MEMBERS=""
pg_make() {
  local wtdir=$1 mem=$2 repo slug base role dir url rc out key root_url sm m_url
  local_has "$ROOT" "$PG_BRANCH"; rc=$?
  case "$rc" in 0) fail "the branch $PG_BRANCH already exists in the root" ;; 2) fail "git can't read the root's branches: $(first_err)" ;; esac
  remote_has "$ROOT" "$PG_BRANCH"; rc=$?
  case "$rc" in 0) fail "the branch $PG_BRANCH already exists on the root's origin" ;; 2) fail "can't read the root's origin: $(first_err)" ;; esac
  root_url=$(git -C "$ROOT" remote get-url origin 2>/dev/null || true)
  sm=$(submodules) || fail "git can't read .gitmodules"
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    dir="$ROOT/$repo"; m_url=""
    if checked_out "$dir"; then
      local_has "$dir" "$PG_BRANCH"; rc=$?
      case "$rc" in 0) fail "the branch $PG_BRANCH already exists in $repo" ;; 2) fail "git can't read $repo's branches: $(first_err)" ;; esac
    else   # not checked out in the main checkout: its origin from .gitmodules
      key=$(printf '%s\n' "$sm" | awk -F'\t' -v p="$repo" '$2 == p { print $1; exit }')
      url=$(git config -f "$ROOT/.gitmodules" --get "submodule.$key.url" 2>/dev/null || true)
      [ -n "$url" ] || fail "$repo: no URL in .gitmodules"
      m_url=$(resolve_url "$root_url" "$url"); dir="$ROOT"
    fi
    remote_has "$dir" "$PG_BRANCH" "$m_url"; rc=$?
    case "$rc" in 0) fail "the branch $PG_BRANCH already exists on $repo's origin" ;; 2) fail "can't read $repo's origin: $(first_err)" ;; esac
  done <<EOF
$mem
EOF

  # The root: its branch from origin/<base>, never tracking it (nothing is pushed), its parentbranch the base.
  fetch_again $TMOUT_CMD git -C "$ROOT" fetch -q origin "+refs/heads/$ROOT_BASE:refs/remotes/origin/$ROOT_BASE" 2>"$ERRF" \
    || fail "can't fetch origin/$ROOT_BASE: $(first_err)"
  PG_MADE=1   # neither the worktree nor the branch existed (checked above): whatever add leaves behind is this run's
  git -C "$ROOT" worktree add -q --no-track -b "$PG_BRANCH" "$PG_WT" "refs/remotes/origin/$ROOT_BASE" 2>"$ERRF" \
    || pg_fail "git worktree add failed: $(first_err)"
  git -C "$ROOT" config "branch.$PG_BRANCH.parentbranch" "$ROOT_BASE" 2>"$ERRF" || pg_fail "can't set the root's parentbranch: $(first_err)"
  out=$(cd "$PG_WT" && bash "$SC_DIR/ensure_local_env.sh" 2>&1) || pg_fail "ensure_local_env in $PG_WT: $(printf '%s\n' "$out" | awk 'NF{print; exit}')"

  # The members: checked out, then each on playground/<name> from its own origin/<base>.
  if [ -n "$mem" ]; then
    git -C "$PG_WT" submodule update -q --init --recursive 2>"$ERRF" || pg_fail "submodule update failed: $(first_err)"
    while IFS=$'\t' read -r repo slug base role; do
      [ -n "$repo" ] || continue
      dir="$PG_WT/$repo"
      checked_out "$dir" || pg_fail "$repo isn't checked out in $PG_WT"
      fetch_again $TMOUT_CMD git -C "$dir" fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" 2>"$ERRF" \
        || pg_fail "$repo: can't fetch origin/$base: $(first_err)"
      git -C "$dir" switch -q --no-track -c "$PG_BRANCH" "refs/remotes/origin/$base" 2>"$ERRF" \
        || pg_fail "$repo: can't create $PG_BRANCH: $(first_err)"
      git -C "$dir" config "branch.$PG_BRANCH.parentbranch" "$base" 2>"$ERRF" || pg_fail "$repo: can't set its parentbranch: $(first_err)"
      git -C "$dir" submodule update -q --init --recursive 2>"$ERRF" || pg_fail "$repo: submodule update failed: $(first_err)"
      PG_MEMBERS="${PG_MEMBERS:+$PG_MEMBERS }$repo"
    done <<EOF
$mem
EOF
    git -C "$ROOT" config push.recurseSubmodules check
  fi
  PG_MADE=""   # made: from here on the worktree stands, whatever the bootstrap says
}

# --- diff --------------------------------------------------------------------------------------------------------

# diff_base <dir> <set's base> — a repo's base: --base when given, else its branch's parentbranch, else the set's.
diff_base() {
  local b pb
  [ -z "$OPT_BASE" ] || { printf '%s' "$2"; return; }
  b=$(git -C "$1" branch --show-current 2>/dev/null)
  [ -n "$b" ] && pb=$(git -C "$1" config "branch.$b.parentbranch" 2>/dev/null) && [ -n "$pb" ] && { printf '%s' "$pb"; return; }
  printf '%s' "$2"
}

# diff_block <repo> <dir> <base> — one repo's block; 1 (an error= line printed) when a read fails.
diff_block() {
  local repo="$1" dir="$2" base="$3" branch ahead behind commits files dirt changed=no
  printf 'repo=%s\n' "$repo"
  err() { printf 'error=%s\n' "$1"; return 1; }
  branch=$(git -C "$dir" branch --show-current 2>"$ERRF") || { err "git branch failed: $(first_err)"; return 1; }
  printf 'branch=%s\nbase=%s\n' "${branch:-(detached)}" "$base"
  if [ -n "$OPT_FETCH" ]; then
    fetch_again $TMOUT_CMD git -C "$dir" fetch -q origin "+refs/heads/$base:refs/remotes/origin/$base" 2>"$ERRF" \
      || { err "can't fetch origin/$base: $(first_err)"; return 1; }
  fi
  git -C "$dir" rev-parse -q --verify "refs/remotes/origin/$base^{commit}" >/dev/null 2>"$ERRF" \
    || { err "no origin/$base here (run with --fetch)"; return 1; }
  ahead=$(git -C "$dir" rev-list --count "refs/remotes/origin/$base..HEAD" 2>"$ERRF") || { err "git rev-list failed: $(first_err)"; return 1; }
  behind=$(git -C "$dir" rev-list --count "HEAD..refs/remotes/origin/$base" 2>"$ERRF") || { err "git rev-list failed: $(first_err)"; return 1; }
  commits=$(git -C "$dir" log --format='%H %s' "refs/remotes/origin/$base..HEAD" 2>"$ERRF") || { err "git log failed: $(first_err)"; return 1; }
  files=$(git -C "$dir" diff --name-status --no-renames "refs/remotes/origin/$base...HEAD" 2>"$ERRF") || { err "git diff failed: $(first_err)"; return 1; }
  if [ "$repo" = . ]; then dirt=$(root_dirt "$dir") || { err "git status failed: $(first_err)"; return 1; }
  else dirt=$(git -C "$dir" status --porcelain 2>"$ERRF") || { err "git status failed: $(first_err)"; return 1; }; fi
  { [ "$ahead" -gt 0 ] || [ -n "$files" ] || [ -n "$dirt" ]; } && changed=yes
  printf 'changed=%s\nahead=%s\nbehind=%s\n' "$changed" "$ahead" "$behind"
  [ -z "$commits" ] || printf '%s\n' "$commits" | sed 's/^/commit=/'
  [ -z "$files" ] || printf '%s\n' "$files" | sed 's/^/file=/'
  [ -z "$dirt" ] || printf '%s\n' "$dirt" | sed 's/^/uncommitted=/'
  return 0
}

v_diff() {
  local set repo slug base role dir rc=0
  OPT_BRANCH=$(git -C "$ROOT" branch --show-current 2>/dev/null || true)
  [ -z "$OPT_BRANCH" ] || set_bases
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  while IFS=$'\t' read -r repo slug base role; do
    [ -n "$repo" ] || continue
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    [ "$repo" = . ] || checked_out "$dir" || continue   # a member not checked out here has no work here
    diff_block "$repo" "$dir" "$(diff_base "$dir" "$base")" || rc=4
  done <<EOF
$set
EOF
  exit "$rc"
}

# --- to-issue <KEY> <slug> [--push] -------------------------------------------------------------------------------

v_to_issue() {
  local key="$OPT_KEY" slug="$OPT_SLUG" set mem repo sl base role dir from new rc pk out why r d order="" renamed="" pushed="" pbase
  printf '%s' "$key" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die_usage "to-issue needs an issue key (got '$key')"
  printf '%s' "$slug" | grep -Eqx "$PG_NAME_RE" || die_usage "to-issue needs a slug: lowercase letters, digits and single hyphens (got '$slug')"
  pk=$(cfg 'PROJECT[-_]KEY' || true)
  [ -z "$pk" ] || [ "${key%-*}" = "$pk" ] || fail "$key isn't an issue of this project ($pk): nothing renamed"
  from=$(git -C "$ROOT" branch --show-current 2>/dev/null || true)
  case "$from" in playground/?*) ;; *) fail "the root is on '${from:-a detached HEAD}', not a playground/* branch: nothing renamed" ;; esac
  new="feature/$key-$slug"
  set=$(repo_set) || { printf '%s\n' "$set"; exit 2; }
  mem=$(members_of "$set")
  # Members first, the root last: the order of the renames and of the pushes.
  while IFS=$'\t' read -r repo sl base role; do
    [ -n "$repo" ] || continue
    dir="$ROOT/$repo"
    checked_out "$dir" || fail "$repo isn't checked out here: nothing renamed"
    [ "$(git -C "$dir" branch --show-current 2>/dev/null)" = "$from" ] || fail "$repo isn't on $from: nothing renamed"
    order="$order$repo "
  done <<EOF
$mem
EOF
  order="$order."
  for repo in $order; do
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    if [ "$repo" = . ]; then out=$(root_dirt "$dir") || fail "git status failed in the root: $(first_err)"
    else out=$(git -C "$dir" status --porcelain 2>"$ERRF") || fail "git status failed in $repo: $(first_err)"; fi
    [ -z "$out" ] || fail "$repo has uncommitted or untracked changes ($(printf '%s\n' "$out" | wc -l | tr -d ' ') path(s)): commit them first; nothing renamed"
    local_has "$dir" "$new"; rc=$?
    case "$rc" in 0) fail "$new already exists in $repo: nothing renamed" ;; 2) fail "git can't read $repo's branches: $(first_err)" ;; esac
    remote_has "$dir" "$new"; rc=$?
    case "$rc" in
      0) fail "$new already exists on $repo's origin: nothing renamed" ;;
      2) printf 'error=can'"'"'t read %s'"'"'s origin: %s: nothing renamed\n' "$repo" "$(first_err)"; exit 4 ;;
    esac
  done
  # branch -m keeps the branch's config (its parentbranch); one that fails undoes the ones before it.
  for repo in $order; do
    dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
    if ! git -C "$dir" branch -m "$from" "$new" 2>"$ERRF"; then
      why=$(first_err)
      for r in $renamed; do d="$ROOT"; [ "$r" = . ] || d="$ROOT/$r"; git -C "$d" branch -m "$new" "$from" 2>/dev/null; done
      fail "$repo: git branch -m failed: $why; nothing renamed"
    fi
    renamed="${renamed:+$renamed }$repo"
  done
  pbase=$(git -C "$ROOT" config "branch.$new.parentbranch" 2>/dev/null || true)
  if [ -n "$OPT_PUSH" ]; then
    for repo in $order; do
      dir="$ROOT"; [ "$repo" = . ] || dir="$ROOT/$repo"
      if ! git -C "$dir" -c push.recurseSubmodules=check push -q -u origin "$new" 2>"$ERRF"; then
        printf 'from=%s\nbranch=%s\nbase=%s\nrenamed=%s\npushed=%s\nerror=%s: push failed: %s\n' \
          "$from" "$new" "$pbase" "$renamed" "$pushed" "$repo" "$(first_err)"
        exit 1
      fi
      pushed="${pushed:+$pushed }$repo"
    done
  fi
  printf 'from=%s\nbranch=%s\nbase=%s\nrenamed=%s\npushed=%s\n' "$from" "$new" "$pbase" "$renamed" "$pushed"
  exit 0
}
