# machine/fetch.sh — fetch_again, its one definition: sourced by repos.sh, and by each machine/ file that fetches, so that
# one of them sourced alone (scripts/check-machine.sh does it with lock.sh) has it too. Requires git and awk. bash 3.2-safe.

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
