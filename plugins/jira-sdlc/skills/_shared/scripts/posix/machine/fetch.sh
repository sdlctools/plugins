# machine/fetch.sh — how a call to GitHub is made and what is said when it fails: the time limit, `github` and fetch_again,
# each defined here only: sourced by repos.sh, and by each machine/ file that calls GitHub, so that one of them sourced
# alone (scripts/check-machine.sh does it with lock.sh) has them too. Requires git and awk. bash 3.2-safe.

# The one time limit of a call to GitHub, in seconds: a fetch, a push, a gh call. No `timeout` on this machine: no limit.
GH_LIMIT_S=30
TMOUT_CMD=""; command -v timeout >/dev/null 2>&1 && TMOUT_CMD="timeout $GH_LIMIT_S"

# github <owner/repo, or the checkout whose origin it is> [fetch_again] <command…> — one call to GitHub under the limit
# (JSW-179). Its stdout goes through. A failure's first line on stderr names the repository: "no answer from GitHub in 30 s
# (<owner>/<repo>)" when the limit ended it, else git's or GitHub's own words with "(<owner>/<repo>)" after them. Exit:
# 124 when no answer came (the limit; a gateway's 5xx or a connection lost on the way: github_lost), so what the call was
# to write may have been written all the same, or may be yet; else the command's own.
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
  ! github_lost "$said" || return 124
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
# made. Anything GitHub or git answered (a refusal, a rejected push, no permission) isn't: those are its own "no".
github_lost() {
  printf '%s\n' "$1" | grep -qiE 'HTTP 5[0-9][0-9]|returned error: 5[0-9][0-9]|something went wrong while executing your query|error connecting to|could not resolve host|no such host|failed to connect|connection (timed out|reset|refused|closed)|operation timed out|i/o timeout|tls handshake|deadline exceeded|unexpected (EOF|disconnect)|early EOF|: EOF|hung up unexpectedly|RPC failed'
}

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
