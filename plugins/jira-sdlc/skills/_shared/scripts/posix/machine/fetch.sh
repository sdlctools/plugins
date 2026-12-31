# machine/fetch.sh — how a call to GitHub is made and what is said when it fails: the time limit, `github` and fetch_again,
# each defined here only: sourced by repos.sh, and by each machine/ file that calls GitHub, so that one of them sourced
# alone (scripts/check-machine.sh does it with lock.sh) has them too. Requires git and awk. bash 3.2-safe.

# The one time limit of a call to GitHub, in seconds: a fetch, a push, a gh call. No `timeout` on this machine: no limit.
GH_LIMIT_S=30
TMOUT_CMD=""; command -v timeout >/dev/null 2>&1 && TMOUT_CMD="timeout $GH_LIMIT_S"

# github <owner/repo, or the checkout whose origin it is> [fetch_again] <command…> — one call to GitHub under the limit
# (JSW-179). Its stdout goes through. A failure's first line on stderr names the repository: "no answer from GitHub in 30 s
# (<owner>/<repo>)" when the limit ended it, else git's or GitHub's own words with "(<owner>/<repo>)" after them. Exit:
# 124 when no answer came (the limit; a gateway's 5xx or a connection lost on the way: github_lost; the command killed), so
# what the call was to write may have been written all the same, or may be yet; else the command's own.
github() {
  local repo="$1" again="" said rc; shift
  if [ "$1" = fetch_again ]; then again=fetch_again; shift; fi
  { said=$($again $TMOUT_CMD "$@" 2>&1 >&3 3>&-); rc=$?; } 3>&1
  if [ "$rc" -eq 0 ]; then [ -z "$said" ] || printf '%s\n' "$said" >&2; return 0; fi
  case "$repo" in /*) repo=$(github_name "$repo") ;; esac
  if [ "$rc" -eq 124 ]; then printf 'no answer from GitHub in %s s (%s)\n' "$GH_LIMIT_S" "$repo" >&2; return 124; fi
  [ -n "$said" ] || said="it failed without a word (exit $rc)"
  # a refused push says "To <url>" before its reason: the reason first
  printf '%s\n' "$said" | awk -v r="$repo" '!n && /^To / { to = $0; next } NF && !n++ { sub(/[ \t\r]+$/, ""); sub(/^[ \t]+/, ""); print $0 " (" r ")"; next }
    { print } END { if (!n) print to " (" r ")" }' >&2
  if [ "$rc" -ge 130 ] || github_lost "$said"; then return 124; fi   # 128 and a signal: killed on the way (git's own are 128, 129)
  return "$rc"
}
# github_name <checkout> — the repository its origin names, else the folder's name.
github_name() {
  local url
  url=$(git -C "$1" config --get remote.origin.url 2>/dev/null)
  if command -v gh_slug >/dev/null 2>&1 && gh_slug "$url"; then return 0; fi
  printf '%s' "${1##*/}"
}
# github_lost <stderr> — it says the answer was lost on the way: a gateway's or server's error, a connection dropped or never
# made. Anything GitHub or git answered (a refusal, a rejected push, no permission) isn't: those are its own "no", whatever
# else the text says ("RPC failed; HTTP 403"). A list of words is never whole: a caller whose write can't be undone (the merge)
# goes by github_no instead, and takes what neither knows for no answer.
GITHUB_LOST='(HTTP|returned error:|status code:) (408|5[0-9][0-9])|something went wrong while executing your query'   # a gateway's
GITHUB_LOST="$GITHUB_LOST|error connecting to|could not resolve host|no such host|name resolution|name or service not known|server misbehaving"
GITHUB_LOST="$GITHUB_LOST|failed to connect|network is unreachable|no route to host|connection (was )?(timed out|reset|refused|closed|lost|force closed)"
GITHUB_LOST="$GITHUB_LOST|closed (network|idle) connection|connection to .* closed|broken pipe|goaway|stream error|not closed cleanly|(send|recv) failure"
GITHUB_LOST="$GITHUB_LOST|SSL_ERROR_SYSCALL|SSL_read|(GnuTLS|TLS|SSL) (recv|send|connection)|tls handshake|gnutls_handshake|kex_exchange_identification"
GITHUB_LOST="$GITHUB_LOST|operation (timed out|too slow)|i/o timeout|timeout awaiting|Client.Timeout|deadline exceeded|request canceled|context canceled"
GITHUB_LOST="$GITHUB_LOST|unexpected (EOF|disconnect|end of JSON input)|early EOF|: EOF|empty reply from server|hung up unexpectedly|RPC failed"
github_lost() { ! github_no "$1" && printf '%s\n' "$1" | grep -qiE "$GITHUB_LOST"; }
# github_no <stderr> — GitHub's own no, in words that only an answer of its has: a GraphQL error, an HTTP 4xx, bare too
# ("non-200 OK status code: 403 Forbidden"; 408 is a gateway's: it waited in vain), gh's word on a PR that GitHub says isn't
# mergeable, or a push its account has no right to, or that a rule of the repository's forbids. The call was answered, and
# not done. "Merge already in progress" is no no: an earlier call's merge may go through yet (github_merging).
GITHUB_NO='GraphQL: |(HTTP|returned error:|status code:) 4[0-9][0-9]|is not mergeable'
GITHUB_NO="$GITHUB_NO|Permission to [^ ]+ denied|Permission denied \\(publickey|Write access to repository not granted|Authentication failed for"
GITHUB_NO="$GITHUB_NO|\\[remote rejected\\].*(permission|declined|protected|rule violations|refusing to allow)"
github_no() {
  ! printf '%s\n' "$1" | grep -qiE '(HTTP|returned error:|status code:) 408|something went wrong while executing your query' || return 1
  ! github_merging "$1" || return 1
  printf '%s\n' "$1" | grep -qiE "$GITHUB_NO"
}
# github_merging <stderr> — GitHub is merging that pull request already (what it answers to a merge asked for again while the
# first one, whose answer was a gateway's error, is still under way).
github_merging() { printf '%s\n' "$1" | grep -qi 'merge already in progress'; }

# fetch_again <a git fetch…> — every fetch of repos.sh, _playground.sh and the machine/ files goes through here. Two
# fetches of one checkout whose remote moved read the same old ref, and the second to write it loses its lock ("cannot
# lock ref …: is at X but expected Y", though X is what it wanted): another try reads the ref as it is now. Only that is
# tried again, up to FETCH_TRIES in all; any other failure, and a lock still lost at the last try, is the caller's, with
# git's own words.
FETCH_TRIES=4
fetch_again() {
  local said rc n=1
  while :; do
    said=$("$@" 2>&1 >/dev/null); rc=$?
    if [ "$rc" -eq 0 ] || [ "$n" -ge "$FETCH_TRIES" ] || ! fetch_lost_lock "$said"; then break; fi
    n=$((n + 1)); sleep 1
  done
  [ -z "$said" ] || printf '%s\n' "$said" >&2
  return "$rc"
}
# fetch_lost_lock <stderr> — it says a ref's lock was lost, and names no other error. A name in the way ("'x' exists;
# cannot create"), a lock that can't be made (Permission denied) or a broken ref is no lost lock.
fetch_lost_lock() {
  printf '%s\n' "$1" | awk '
    /cannot lock ref .*: (is at [0-9a-f]+ but expected [0-9a-f]+|reference already exists)$/ { lost = 1; next }
    /cannot lock ref .*: Unable to create .*\.lock.: File exists/ { lost = 1; next }
    /^(error|fatal):/ { other = 1 }
    END { exit !(lost && !other) }'
}
