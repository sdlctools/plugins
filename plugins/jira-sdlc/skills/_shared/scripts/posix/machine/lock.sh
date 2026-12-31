# machine/lock.sh — the story machine's safety (stories-spec.md §12, invariant 7): sourced by repos.sh.
#
# The lock: a ref on the root's origin, refs/jsw/lock/<name> (a story's key, or `landing` for the project-wide
# landing lock), created atomically: `git push --force-with-lease=<ref>:` succeeds only when the ref doesn't
# exist yet, so two callers on two stations can't both hold it. The ref points at a commit (the empty tree)
# whose message names the holder and the time it was taken. A lock older than JST_LOCK_TTL seconds (default
# 600) is stale: it is taken over, again atomically (the lease names the stale commit), and reported on
# stderr. Release deletes the ref only while it is still ours; before that, it keeps the commit statuses this
# process posted in the ledger (refs/jsw/posted/<name>, below).
# A lock is refused (1) only when somebody else holds it (JSW-179). One GitHub didn't answer about is unknown (4), never
# refused and never taken; one that GitHub itself refuses (no right to push there: github_no) is refused, with its words, since
# asking again changes nothing; and one's own is one's own: a push whose answer was lost, and whose commit is the one on origin,
# took it; and a lock left by an earlier call of the same landing (its release unanswered, or its take, come late) is taken
# over at once. That is only for a landing of the app's: JSW_HOLDER "landing <id> …", which never has two calls at a time.
#
# The worktree lease: a run writes one when it starts working in a worktree and clears it when it ends
# (`repos.sh lease take|clear|show`, run in the worktree); advance never acts in a leased worktree. It is a
# file in the worktree's own git dir (`jsw-lease`), so every checkout of the project on this machine sees
# it; a lost run's lease is cleared by the app's liveness sweep, or by age (JST_LEASE_TTL, default 21600 s).
#
# Requires git and nothing else. bash 3.2-safe.

. "$(dirname "${BASH_SOURCE[0]}")/fetch.sh"   # github, fetch_again

MLOCK_HELD="" MLOCK_SHA="" MLOCK_MORE=""   # the first lock taken, its commit; MLOCK_MORE: "<name> <sha>" lines after it

mlock_now() { date +%s; }
mlock_holder() { printf '%s' "${JSW_HOLDER:-$(id -un 2>/dev/null || echo someone)@$(hostname 2>/dev/null || echo host) pid $$}"; }
mlock_ttl() { local t; t=$(cfg JST_LOCK_TTL || true); case "$t" in ''|*[!0-9]*) t=600 ;; esac; printf '%s' "$t"; }
lease_ttl() { local t; t=$(cfg JST_LEASE_TTL || true); case "$t" in ''|*[!0-9]*) t=21600 ;; esac; printf '%s' "$t"; }

# mlock_ours <holder> — it is this very landing's name (above): the only name a lock is taken over by before its time.
mlock_ours() { case "${JSW_HOLDER:-}" in "landing "*) [ "$1" = "$JSW_HOLDER" ] ;; *) return 1 ;; esac; }

# mlock_push <ref> <the commit it holds now, empty: none> <the commit to hold, empty: delete it> — one atomic write of a
# lock's ref, its answer checked on origin when the push fails: 0 the ref is as asked; 1 it holds another commit
# (MLP_NOW); 2 GitHub refuses the write itself (github_no), and nobody else is known to hold it; 4 can't tell: no answer, and it
# isn't there (it may come late), or origin can't be read (MLOCK_ERR: the words, of 2 and 4).
MLP_NOW=""
mlock_push() {
  local out no=4
  MLP_NOW=$3
  github "$ROOT" git -C "$ROOT" push -q --force-with-lease="$1:$2" origin "$3:$1" 2>"$ERRF" && { MLOCK_ERR=""; return 0; }
  MLOCK_ERR=$(awk 'NF { print; exit }' "$ERRF")
  ! github_no "$(cat "$ERRF")" || no=2
  out=$(github "$ROOT" git -C "$ROOT" ls-remote origin "$1" 2>"$ERRF") || { MLP_NOW=""; return "$no"; }
  MLP_NOW=$(printf '%s\n' "$out" | awk '{ print $1; exit }')
  [ "$MLP_NOW" != "$3" ] || { MLOCK_ERR=""; return 0; }
  [ -z "$MLP_NOW" ] || [ "$MLP_NOW" = "$2" ] || return 1
  return "$no"
}

# mlock_take <name> — take refs/jsw/lock/<name> on the root's origin. 0 when taken (MLOCK_HELD, MLOCK_SHA for the
# first one; a second, the lander's `landing` while advance holds the story's, goes on MLOCK_MORE); 1 when someone else
# holds it (MLOCK_ERR says who and since when), or GitHub refuses it (its words); 4 when that isn't known (MLOCK_ERR: why).
MLOCK_ERR=""
mlock_take() {
  local name="$1" ref="refs/jsw/lock/$1" tree c old since holder age msg
  if [ "$MLOCK_HELD" = "$name" ] || printf '%s' "$MLOCK_MORE" | grep -q "^$name "; then return 0; fi   # ours already
  if [ -n "$MLOCK_HELD" ]; then
    mlock_one "$name" || return $?
    MLOCK_MORE="${MLOCK_MORE}$name $MLOCK_C
"; return 0
  fi
  mlock_one "$name" || return $?
  MLOCK_HELD=$name; MLOCK_SHA=$MLOCK_C
}

# mlock_need <name> — the lock, or the verb ends here: error=, exit 1 when somebody else holds it, 4 when that isn't known.
mlock_need() {
  local rc
  mlock_take "$1"; rc=$?
  case "$rc" in 0) return 0 ;; 4) printf 'error=%s: nothing done, run it again\n' "$MLOCK_ERR"; exit 4 ;; esac
  printf 'error=%s\n' "$MLOCK_ERR"; exit 1
}

# mlock_one <name> — the atomic create (or the stale takeover) of one lock; its commit in MLOCK_C.
MLOCK_C=""
mlock_one() {
  local name="$1" ref="refs/jsw/lock/$1" tree c old since holder age msg hold held rc busy
  tree=$(git -C "$ROOT" mktree </dev/null) || { MLOCK_ERR="git mktree failed"; return 1; }
  msg="jsw lock $name
holder=$(mlock_holder)
since=$(mlock_now)"
  c=$(printf '%s\n' "$msg" | git -C "$ROOT" commit-tree "$tree") || { MLOCK_ERR="git commit-tree failed"; return 1; }
  mlock_push "$ref" "" "$c"; rc=$?
  case "$rc" in
    0) MLOCK_C=$c; return 0 ;;
    2) MLOCK_ERR="GitHub refused the lock on $name ($MLOCK_ERR)"; return 1 ;;
    4) MLOCK_ERR="whether $ref was taken isn't known: $MLOCK_ERR"; return 4 ;;
  esac
  # Held already: whose, and since when?
  old=$MLP_NOW
  github "$ROOT" fetch_again git -C "$ROOT" fetch -q origin "+$ref:refs/jsw/seen/$name" 2>"$ERRF"
  # Its message read once, its exit checked (JSW-90): a lock that can't be read is never stale, and never no hold.
  msg=$(git -C "$ROOT" log -1 --format=%B "$old" 2>/dev/null) \
    || { MLOCK_ERR=$(awk 'NF { print; exit }' "$ERRF"); MLOCK_ERR="$name is locked (refs/jsw/lock/$name), and who holds it can't be read${MLOCK_ERR:+ ($MLOCK_ERR)}"; return 4; }
  since=$(printf '%s\n' "$msg" | sed -n 's/^since=//p')
  holder=$(printf '%s\n' "$msg" | sed -n 's/^holder=//p')
  hold=$(printf '%s\n' "$msg" | sed -n 's/^hold=//p')
  held=$(printf '%s\n' "$msg" | sed -n 's/^held=//p')
  case "$since" in ''|*[!0-9]*) since=0 ;; esac
  case "$held" in *[!0-9]*) held=0 ;; esac
  age=$(( $(mlock_now) - since ))
  # within its time it is its holder's: somebody else's, unless an earlier call of this same landing left it
  busy=1; if [ "$age" -gt "$(mlock_ttl)" ] || mlock_ours "$holder"; then busy=""; fi
  # A hold (below) never refuses the held story's own work (MLOCK_HOLD_FOR: its features', fixes and refresh features'
  # included, and its own landing): it is taken over keeping the hold (`held=` its start: busy), and put back when that
  # landing ends (mlock_drop). Any other landing waits for the hold, or for JST_QA_HOLD_TTL from its start.
  if [ -n "$hold" ] && [ "$name" = landing ] && [ "$hold" = "$MLOCK_HOLD_FOR" ]; then
    if [ -n "$held" ] && [ -n "$busy" ]; then
      MLOCK_ERR="landing is locked by ${holder:-someone} since ${age}s ago (refs/jsw/lock/landing: a landing of $hold's own, under its hold): try again once it's done"
      return 1
    fi
    [ -n "$held" ] || held=$since
    c=$(printf 'jsw lock landing\nholder=%s\nsince=%s\nhold=%s\nheld=%s\n' "$(mlock_holder)" "$(mlock_now)" "$hold" "$held" \
          | git -C "$ROOT" commit-tree "$tree") || { MLOCK_ERR="git commit-tree failed"; return 1; }
    MLOCK_HOLD_KEPT="$hold $held $c"
  elif [ -n "$hold" ] && [ "$(( $(mlock_now) - ${held:-$since} ))" -le "$(qa_hold_ttl)" ]; then
    # the held story may have landed or closed with nothing run after it (item 254): read it, and end its hold if so
    # (not while a landing of its own is busy under it: held= within JST_LOCK_TTL; past it, that landing is gone too)
    if { [ -z "$held" ] || [ "$age" -gt "$(mlock_ttl)" ]; } && mlock_hold_gone "$hold"; then mlock_one "$name"; return $?; fi
    MLOCK_ERR="landing is held for $hold's QA (JST_STORY_QA_ON_REFRESH=hold) since $(( $(mlock_now) - ${held:-$since} ))s ago (refs/jsw/lock/landing): it lands first"
    return 1
  elif [ -n "$hold" ] && [ -n "$held" ] && [ "$age" -le "$(mlock_ttl)" ]; then
    # an expired hold falls back to the ordinary lock, never to none (JSW-113): a landing of its story's own is busy under it
    MLOCK_ERR="landing is locked by ${holder:-someone} since ${age}s ago (refs/jsw/lock/landing: a landing of $hold's own, under its expired hold): try again once it's done"
    return 1
  elif [ -z "$hold" ] && [ -n "$busy" ]; then
    MLOCK_ERR="$name is locked by ${holder:-someone} since ${age}s ago (refs/jsw/lock/$name): another writer is on it; try again once it's done"
    return 1
  fi
  mlock_push "$ref" "$old" "$c"; rc=$?
  if [ "$rc" -eq 0 ]; then
    if mlock_ours "$holder"; then printf 'repos: took over the lock on %s an earlier call of this landing left (%s, %ss old)\n' "$name" "$holder" "$age" >&2
    elif [ -n "$hold" ] && [ "$hold" = "$MLOCK_HOLD_FOR" ] && [ "$name" = landing ]; then :   # the story's own work, under its hold
    else printf 'repos: took over a stale lock on %s (%s, %ss old, JST_LOCK_TTL=%s)\n' "$name" "${holder:-someone}" "$age" "$(mlock_ttl)" >&2; fi
    MLOCK_C=$c; return 0
  fi
  [ -z "$MLOCK_HOLD_KEPT" ] || [ "${MLOCK_HOLD_KEPT##* }" != "$c" ] || MLOCK_HOLD_KEPT=""
  case "$rc" in
    4) MLOCK_ERR="$name: whether its old lock was taken over isn't known: $MLOCK_ERR"; return 4 ;;
    2) MLOCK_ERR="GitHub refused the lock on $name ($MLOCK_ERR)" ;;
    *) MLOCK_ERR="$name: the stale lock moved while it was being taken over: try again" ;;
  esac
  return 1
}

# The hold (JST_STORY_QA_ON_REFRESH=hold, stories-spec.md §10, JSW-90): at a story's Land, when development moved since its
# QA, the Land refreshes it and holds the project's landing lock for that story until it lands, so nothing else lands into
# development while QA runs again on the refreshed heads. The lock's message adds `hold=<STORY>`; the process that took it
# leaves it on origin. It never refuses the story's own work (MLOCK_HOLD_FOR=<STORY>, set to the story of the key that
# lands: its features, its fixes and refresh features, its own landing): mlock_one takes it over keeping the hold, and
# mlock_drop puts it back when that landing ends. It ends when the story lands: its own landing landed (MLOCK_HOLD_END),
# or a read finds it merged or closed (mlock_hold_end, from land and advance); or by the user's release-hold (a stopped
# or abandoned story, with a reason); or once it is older than JST_QA_HOLD_TTL (default 86400 s), the backstop. Every
# other landing is refused meanwhile, naming the story. An expired hold falls back to the ordinary lock, never to none
# (JSW-113): while a landing of its story's own is busy under it (`held=` set, `since=` within JST_LOCK_TTL), every other
# taker (mlock_one's, mlock_hold's) is still refused.
MLOCK_HOLD_FOR="" MLOCK_HOLD_KEPT="" MLOCK_HOLD_END="" MLOCK_HOLD_NEW=""
qa_hold_ttl() { local t; t=$(cfg JST_QA_HOLD_TTL || true); case "$t" in ''|*[!0-9]*) t=86400 ;; esac; printf '%s' "$t"; }

# mlock_landing_read — the landing lock as origin has it: ML_OLD its commit (empty: none), ML_MSG its message. 1 when it
# can't be read (never "no lock").
ML_OLD="" ML_MSG=""
mlock_landing_read() {
  local ref="refs/jsw/lock/landing" out
  ML_OLD="" ML_MSG=""
  out=$(github "$ROOT" git -C "$ROOT" ls-remote origin "$ref" 2>"$ERRF") || return 1
  ML_OLD=$(printf '%s\n' "$out" | awk '{ print $1; exit }')
  [ -n "$ML_OLD" ] || return 0
  github "$ROOT" fetch_again git -C "$ROOT" fetch -q origin "+$ref:refs/jsw/seen/landing" 2>"$ERRF" || return 1
  ML_MSG=$(git -C "$ROOT" log -1 --format=%B "$ML_OLD" 2>"$ERRF") || return 1
}
ml_field() { printf '%s\n' "$ML_MSG" | sed -n "s/^$1=//p"; }

# mlock_hold <STORY> — take refs/jsw/lock/landing as a hold for <STORY>: 0 held (MLOCK_HOLD_NEW set when this call made
# the hold: created, or a stale lock taken over; empty when it was this story's already, its start renewed unless one of
# its own landings is busy under it), 1 not (MLOCK_ERR: another landing or hold holds it), 4 that isn't known (MLOCK_ERR:
# no answer from GitHub, or it can't be read).
mlock_hold() {
  local s="$1" ref="refs/jsw/lock/landing" tree c since holder hold held age busy rc
  MLOCK_HOLD_NEW=""
  tree=$(git -C "$ROOT" mktree </dev/null 2>"$ERRF") || { MLOCK_ERR="git mktree failed"; return 1; }
  c=$(printf 'jsw lock landing\nholder=%s\nsince=%s\nhold=%s\n' "$(mlock_holder)" "$(mlock_now)" "$s" | git -C "$ROOT" commit-tree "$tree" 2>"$ERRF") \
    || { MLOCK_ERR="git commit-tree failed"; return 1; }
  mlock_push "$ref" "" "$c"; rc=$?
  case "$rc" in
    0) MLOCK_HOLD_NEW=1; return 0 ;;
    2) MLOCK_ERR="GitHub refused the landing hold for $s ($MLOCK_ERR)"; return 1 ;;
    4) MLOCK_ERR="whether the landing lock is held for $s isn't known: $MLOCK_ERR"; return 4 ;;
  esac
  mlock_landing_read || { MLOCK_ERR="the landing lock can't be read ($(awk 'NF { print; exit }' "$ERRF")): try again"; return 4; }
  [ -n "$ML_OLD" ] || { MLOCK_ERR="the landing lock was released while it was being taken: try again"; return 4; }
  hold=$(ml_field hold); held=$(ml_field held); since=$(ml_field since); holder=$(ml_field holder)
  case "$since" in ''|*[!0-9]*) since=0 ;; esac
  age=$(( $(mlock_now) - since ))
  if [ "$hold" = "$s" ]; then
    # this story's already: a landing of its own busy under it keeps it as it is; else its start renewed (an expired hold
    # of its own is never read as held while another landing takes it over)
    if [ -n "$held" ] && [ "$age" -le "$(mlock_ttl)" ]; then return 0; fi
    mlock_push "$ref" "$ML_OLD" "$c"; rc=$?
    case "$rc" in
      0) return 0 ;;
      4) MLOCK_ERR="whether the hold for $s was renewed isn't known: $MLOCK_ERR"; return 4 ;;
      2) MLOCK_ERR="GitHub refused the landing hold for $s ($MLOCK_ERR)" ;;
      *) MLOCK_ERR="the landing lock moved while its hold was being renewed: try again" ;;
    esac
    return 1
  fi
  busy=""; [ -z "$held" ] || [ "$age" -gt "$(mlock_ttl)" ] || busy=1   # a landing of the held story's own, under its hold
  case "$held" in ''|*[!0-9]*) held=$since ;; esac
  if [ -n "$hold" ] && [ "$(( $(mlock_now) - held ))" -le "$(qa_hold_ttl)" ] && [ -z "$busy" ] && mlock_hold_gone "$hold"; then
    mlock_hold "$s"; return $?   # its story landed or closed with nothing run after it (item 254): its hold ended
  fi
  if [ -n "$hold" ] && [ "$(( $(mlock_now) - held ))" -le "$(qa_hold_ttl)" ]; then
    MLOCK_ERR="landing is held for $hold's QA (JST_STORY_QA_ON_REFRESH=hold) since $(( $(mlock_now) - held ))s ago: it lands first"; return 1
  fi
  # an expired hold falls back to the ordinary lock, never to none (JSW-113)
  if [ -n "$hold" ] && [ -n "$busy" ]; then
    MLOCK_ERR="landing is locked by ${holder:-someone} since ${age}s ago (a landing of $hold's own, under its expired hold): try again once it's done"; return 1
  fi
  if [ -z "$hold" ] && [ "$age" -le "$(mlock_ttl)" ] && ! mlock_ours "$holder"; then
    MLOCK_ERR="landing is locked by ${holder:-someone} since ${age}s ago: try again once it's done"; return 1
  fi
  mlock_push "$ref" "$ML_OLD" "$c"; rc=$?
  case "$rc" in
    0) MLOCK_HOLD_NEW=1; return 0 ;;
    4) MLOCK_ERR="whether the landing lock is held for $s isn't known: $MLOCK_ERR"; return 4 ;;
    2) MLOCK_ERR="GitHub refused the landing hold for $s ($MLOCK_ERR)" ;;
    *) MLOCK_ERR="the landing lock moved while it was being taken: try again" ;;
  esac
  return 1
}

# mlock_hold_gone <STORY> — 0 when the story a hold is for has landed (repos.sh next reads it merged) or closed without
# landing (stopped done-not-merged: abandoned, D15), and its hold is released now: the hold ends with its story whoever
# merged it, the app's landing queue included, which merges a root-only story's PR and runs no script after (JSW-91, item
# 254). Read by the next landing the hold would refuse, the only one it stands in the way of. 1 otherwise: the story still
# open, its read unknown (never a release on a failed read), the release refused or failed (MLOCK_ERR), or no repos.sh to
# read it with (lock.sh sourced alone). Once per process: a hold that comes back is refused as it is.
MLOCK_GONE_TRIED=""
mlock_hold_gone() {
  local out st
  [ -n "${OPT_ROLE:-}" ] && [ -n "${SC_DIR:-}" ] && [ -f "$SC_DIR/repos.sh" ] || return 1
  case " $MLOCK_GONE_TRIED " in *" $1 "*) return 1 ;; esac
  MLOCK_GONE_TRIED="$MLOCK_GONE_TRIED $1"
  out=$(cd "$ROOT" && bash "$SC_DIR/repos.sh" next "$1" --role "$OPT_ROLE" 2>/dev/null)
  st="$(printf '%s\n' "$out" | sed -n 's/^state=//p') $(printf '%s\n' "$out" | sed -n 's/^code=//p')"
  case "$st" in "merged "*|"stopped done-not-merged") ;; *) return 1 ;; esac
  mlock_hold_end "$1" || return 1
  printf 'repos: released the landing hold for %s: it has %s\n' "$1" "$( [ "${st%% *}" = merged ] && echo landed || echo "closed without landing")" >&2
}

# mlock_hold_end <STORY> — the hold for <STORY> released: 0 released (it was this story's, and no landing of its own is
# busy under it), 1 nothing to release (MLOCK_ERR says why: no hold, another story's, or busy), 2 the lock can't be read
# or the delete failed (MLOCK_ERR).
mlock_hold_end() {
  local s="$1" since held
  mlock_landing_read || { MLOCK_ERR="the landing lock can't be read ($(awk 'NF { print; exit }' "$ERRF"))"; return 2; }
  [ -n "$ML_OLD" ] || { MLOCK_ERR="the landing lock isn't held"; return 1; }
  [ "$(ml_field hold)" = "$s" ] || { MLOCK_ERR="the landing lock isn't held for $s ($(ml_field hold | sed 's/^$/no hold/; s/^[A-Za-z]/held for &/'))"; return 1; }
  held=$(ml_field held); since=$(ml_field since); case "$since" in ''|*[!0-9]*) since=0 ;; esac
  if [ -n "$held" ] && [ "$(( $(mlock_now) - since ))" -le "$(mlock_ttl)" ]; then
    MLOCK_ERR="a landing of $s's own is busy under its hold: it puts the hold back when it ends"; return 1
  fi
  mlock_push refs/jsw/lock/landing "$ML_OLD" "" || { MLOCK_ERR="the hold for $s couldn't be released (${MLOCK_ERR:-the lock moved}): try again"; return 2; }
  return 0
}

# mlock_drop <name> <sha> — delete one lock, only while it is still the one this process took. The landing lock taken over
# from a hold (MLOCK_HOLD_KEPT) is put back as the hold it was instead, unless the held story itself has just landed
# (MLOCK_HOLD_END=<STORY>): its holder, its start, its story.
mlock_drop() {
  local s h c
  if [ "$1" = landing ] && [ -n "$MLOCK_HOLD_KEPT" ] && [ "${MLOCK_HOLD_KEPT##* }" = "$2" ]; then
    s=${MLOCK_HOLD_KEPT%% *}; h=$(printf '%s' "$MLOCK_HOLD_KEPT" | cut -d' ' -f2); MLOCK_HOLD_KEPT=""
    if [ "$MLOCK_HOLD_END" != "$s" ]; then
      c=$(printf 'jsw lock landing\nholder=%s\nsince=%s\nhold=%s\n' "$(mlock_holder)" "$h" "$s" \
            | git -C "$ROOT" commit-tree "$(git -C "$ROOT" mktree </dev/null)" 2>/dev/null) \
        && mlock_push refs/jsw/lock/landing "$2" "$c" \
        || printf 'repos: the hold for %s could not be put back on the landing lock: its own landings take it over still (it is held while the lock is)\n' "$s" >&2
      return 0
    fi
  fi
  mlock_push "refs/jsw/lock/$1" "$2" ""
  case $? in
    1) printf 'repos: the lock on %s was no longer ours to release\n' "$1" >&2 ;;
    2) printf 'repos: GitHub refused to release the lock on %s (%s): it ends by itself, %ss after it was taken\n' "$1" "$MLOCK_ERR" "$(mlock_ttl)" >&2 ;;
    4) printf 'repos: whether the lock on %s was released is not known (%s): it ends by itself, %ss after it was taken\n' "$1" "$MLOCK_ERR" "$(mlock_ttl)" >&2 ;;
  esac
  return 0
}

# mlock_release_one <name> — release a lock taken after the first (the lander's `landing`), the first kept.
mlock_release_one() {
  local line
  line=$(printf '%s' "$MLOCK_MORE" | grep "^$1 " | head -1)
  [ -n "$line" ] || return 0
  mlock_drop "$1" "${line#* }"
  MLOCK_MORE=$(printf '%s' "$MLOCK_MORE" | grep -v "^$1 "; true)
  [ -z "$MLOCK_MORE" ] || MLOCK_MORE="$MLOCK_MORE
"
}

# mlock_release — keep what this process posted (the ledger, below, under the first lock's name), then delete every
# lock this process took, each only while it is still ours.
mlock_release() {
  local n s
  [ -n "$MLOCK_HELD" ] || return 0
  [ -z "$MLOCK_POSTED" ] || mledger_write "$MLOCK_HELD"
  while read -r n s; do [ -n "$n" ] && mlock_drop "$n" "$s"; done <<EOF
$MLOCK_MORE
EOF
  mlock_drop "$MLOCK_HELD" "$MLOCK_SHA"
  MLOCK_HELD="" MLOCK_SHA="" MLOCK_POSTED="" MLOCK_MORE=""
}

# The ledger (stories-spec.md §10, reads after writes): refs/jsw/posted/<name> on the root's origin, a commit (the
# empty tree, no parent) whose message lists the commit statuses posted under that lock, the last MLEDGER_KEEP of
# them, one `posted=<sha> <context> <id> <createdAt>` line each. GitHub can answer the old status right after a write;
# collect fetches the ledger with the root's one fetch, and decide reads a head whose posted status isn't visible yet
# (none, or an older createdAt) as unknown: read again, never acted on.
MLOCK_POSTED="" MLEDGER_KEEP=50
mlock_posted() { MLOCK_POSTED="${MLOCK_POSTED}posted=$*
"; }

# mledger_write <name> — the old ledger's lines and this process's, pushed over the old ledger (or none). A failure
# is said on stderr and changes nothing else: the statuses are posted; only a stale read can't be told from none.
# A failed read of the old ledger (ls-remote, fetch, its message) is unknown, never "no lines" (JSW-115): the write is
# refused, so the ledger is never pushed shorter than it was.
mledger_write() {
  local ref="refs/jsw/posted/$1" old lines c body
  if ! old=$(github "$ROOT" git -C "$ROOT" ls-remote origin "$ref" 2>/dev/null); then
    printf 'repos: %s could not be read (unknown): what this run posted is not in it, nothing written; a read right after it may not tell a stale answer from none\n' "$ref" >&2
    return 1
  fi
  old=$(printf '%s\n' "$old" | awk '{ print $1; exit }')
  lines=""
  if [ -n "$old" ]; then
    if ! github "$ROOT" fetch_again git -C "$ROOT" fetch -q origin "+$ref:$ref" 2>/dev/null \
       || ! body=$(git -C "$ROOT" log -1 --format=%B "$old" 2>/dev/null); then
      printf 'repos: %s could not be read (unknown): what this run posted is not in it, nothing written (never a shorter ledger); a read right after it may not tell a stale answer from none\n' "$ref" >&2
      return 1
    fi
    lines=$(printf '%s\n' "$body" | grep '^posted=')
  fi
  lines=$(printf '%s\n%s' "$lines" "$MLOCK_POSTED" | grep '^posted=' | tail -n "$MLEDGER_KEEP")
  c=$(printf 'jsw posted %s\n\n%s\n' "$1" "$lines" | git -C "$ROOT" commit-tree "$(git -C "$ROOT" mktree </dev/null)" 2>/dev/null) \
    && github "$ROOT" git -C "$ROOT" push -q --force-with-lease="$ref:$old" origin "$c:$ref" 2>/dev/null \
    || printf 'repos: what this run posted could not be kept in %s: a read right after it may not tell a stale answer from none\n' "$ref" >&2
}

# lease_file <worktree> — its jsw-lease, in the worktree's own git dir.
lease_file() { local g; g=$(git -C "$1" rev-parse --absolute-git-dir 2>/dev/null) || return 1; printf '%s/jsw-lease' "$g"; }

# lease_read <worktree> — "holder\tsince\tage\tstale" of its lease, nothing when it has none; 2 when its git dir can't
# be read (a failed read is never "no lease": JSW-89).
lease_read() {
  local f h s a
  f=$(lease_file "$1") || return 2
  [ -f "$f" ] || return 0
  h=$(sed -n 's/^holder=//p' "$f"); s=$(sed -n 's/^since=//p' "$f")
  case "$s" in ''|*[!0-9]*) s=0 ;; esac
  a=$(( $(mlock_now) - s ))
  if [ "$a" -gt "$(lease_ttl)" ]; then printf '%s\t%s\t%s\tyes\n' "$h" "$s" "$a"; else printf '%s\t%s\t%s\tno\n' "$h" "$s" "$a"; fi
}

# lease_held <worktree> — 0 when a run holds a fresh lease on it (its holder on stdout).
lease_held() {   # 0 held (its holder on stdout), 1 not, 2 can't tell
  local l
  l=$(lease_read "$1") || return 2
  [ -n "$l" ] || return 1
  [ "$(printf '%s' "$l" | cut -f4)" = no ] || return 1
  printf '%s' "$l" | cut -f1
}

# v_lease — repos.sh lease take|clear|show [--holder <h>], in the worktree a run works in.
v_lease() {
  local wt f l h
  wt=$(git rev-parse --show-toplevel 2>/dev/null) || die_usage "lease runs inside a worktree of the project"
  [ "$(cd "$wt" && jst_root)" = "$wt" ] || wt=$(cd "$wt" && jst_root)
  f=$(lease_file "$wt") || die_usage "no git dir for $wt"
  h=${OPT_HOLDER:-$(mlock_holder)}
  case "$OPT_KEY" in
    take)
      l=$(lease_read "$wt")
      if [ -n "$l" ] && [ "$(printf '%s' "$l" | cut -f4)" = no ] && [ "$(printf '%s' "$l" | cut -f1)" != "$h" ]; then
        printf 'error=%s is leased by %s since %ss ago: a run is working in it\n' "$wt" "$(printf '%s' "$l" | cut -f1)" "$(printf '%s' "$l" | cut -f3)"; exit 1
      fi
      printf 'holder=%s\nsince=%s\n' "$h" "$(mlock_now)" > "$f"
      printf 'lease=%s\nholder=%s\n' "$wt" "$h" ;;
    clear)
      rm -f "$f"; printf 'cleared=%s\n' "$wt" ;;
    show)
      l=$(lease_read "$wt")
      if [ -z "$l" ]; then printf 'lease=none\n'
      else printf 'lease=%s\nholder=%s\nage=%s\nstale=%s\n' "$wt" "$(printf '%s' "$l" | cut -f1)" "$(printf '%s' "$l" | cut -f3)" "$(printf '%s' "$l" | cut -f4)"; fi ;;
  esac
  exit 0
}
