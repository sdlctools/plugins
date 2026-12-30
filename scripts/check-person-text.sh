#!/usr/bin/env bash
# check-person-text.sh — a person's text arrives undamaged (backlog item 1088: jq's raw input, -R, turns a letter of more
# than one byte that falls across 4,095 bytes of a line into U+FFFD, exit 0; _jst_text.sh says more).
#
#   1. No script reads with jq's raw input (-R, -Rs, -sR, -nRr, --raw-input), wherever and however quoted it stands on the
#      command, unless a comment there says why what it reads is safe: "raw input: <reason>" (scripts/lib/raw_input.py,
#      which says what it can't see: an option from a variable, jq under another name). First the finder itself: each
#      spelling put into a copy of a script is found.
#   2. The helper, jst_json_text: a two-byte and a three-byte letter across each edge, from a file and from a pipe, and a
#      text larger than one argument may be.
#   3. jira.sh, with a fake curl: a description (create and edit) and a comment arrive byte for byte.
# jsw.sh's own (a job's prompt and report, the lead's brief, an answer) are in jsw.test.sh, whose stub it needs.
#
# --old reads with raw input in place of the helper: parts 2 and 3 must then fail (they do, on jq 1.6 and 1.7), which is
# how the check itself is tried. Scratch files, no network, no credentials, a few seconds. Run it after touching
# _jst_text.sh, a text jira.sh or jsw.sh sends, or any jq call in a script. CI's contracts job runs it.
# Usage: bash scripts/check-person-text.sh [--old]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
P="$ROOT/plugins/jira-sdlc/skills/_shared/scripts/posix"
FIND="$ROOT/scripts/lib/raw_input.py"
OLD=""
case "${1:-}" in "") ;; --old) OLD=1 ;; *) echo "check-person-text: unknown argument '$1'" >&2; exit 2 ;; esac
LAB=$(mktemp -d "${TMPDIR:-/tmp}/person-text.XXXXXX"); trap 'rm -rf "$LAB"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS + 1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL + 1)); printf '  FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | head -20 | sed 's/^/          /'; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "got:  $(printf '%s' "$2" | cut -c1-300)
want: $(printf '%s' "$3" | cut -c1-300)"; fi; }

echo "1. no script reads with jq's raw input"
# Each spelling (@ for jq, or this file would hold them), and what is no use of it.
n=0
while IFS= read -r line; do
  n=$((n + 1)); { cat "$P/jira.sh"; printf '%s\n' "$line" | sed 's/@/jq/; s/\\n/\n/g'; } > "$LAB/with.sh"
  python3 "$FIND" "$LAB/with.sh" >/dev/null && no "a new one is found: $line"
done <<'EOF'
@ -R .
@ -Rs '{text: .}'
@ -sR .
@ -Rr length
@ -nRr 'input'
@ --raw-input .
@ -c '{text: .}' -Rs <"$f"
@ "-R" .
@ -c \\n  -Rs .
body=$(printf '%s' "$t" | @ -Rsc '{prompt: .}') || exit 1
_call POST /x "$(@ -Rs '{text: .}')"
x="$(printf '%s' "$(cat "$f")" | /usr/bin/@ 'a |\n  b' -Rs)"
@ . 2>&1 -R
@ . >&2 -R
@ . &>"$f" -R
@ . >|"$f" -R
@ . <"$f" -R
@<"$f" -R .
@ -n --rawfile t <(cat "$f") '$t' -R
"@" -R .
'@' -R .
\@ -R .
"/usr/bin/@" -R .
@ $'-R' .
@ $'\x2dR' .
@ --arg x `date` -R .
x=`cat "$f" | @ -R .`
bash -c '@ -R . f'
EOF
[ "$FAIL" = 0 ] && ok "each of $n spellings, put into jira.sh, is found"
cat > "$LAB/fine.sh" <<'EOF'
jq -r .key <<<"$x" | grep -R x .
jq -n --arg R "$x" '$R' ; ls -R
jq '. - R' "$f"
jq . "$f" & grep -R x .
jq . "$f" 2>&1 | grep -R x .
jq . "$f" || ls -R
x=`jq . "$f"`; ls -R
x=`jq . "$f" `; grep -R "$x" .
(jq . <(cat "$f")) ; ls -R
echo "it needs jq" ; ls -R
# jq -R damages a letter
# The heads are commit ids. raw input: ids only
printf '%s\n' "$ids" | sed 's/a/b/' \
  | jq -Rsc 'split("\n")'
jq -R . <"$ids"   # raw input: ids only
EOF
is "what is none, and one that says why, passes" "$(python3 "$FIND" "$LAB/fine.sh")" ""
printf '# raw input:\njq -R . <"$x"\n' > "$LAB/empty.sh"
is "a reason is more than its words' start" "$(python3 "$FIND" "$LAB/empty.sh" | wc -l | tr -d ' ')" 1
FILES=()
while IFS= read -r f; do
  case "$f" in website/*) continue ;; esac
  [ -f "$ROOT/$f" ] || continue
  case "$f" in *.sh) FILES+=("$f") ;; *) head -c 64 "$ROOT/$f" | head -1 | grep -aqE '^#!.*\b(ba)?sh\b' && FILES+=("$f") ;; esac
done < <(git -C "$ROOT" ls-files -co --exclude-standard)
[ "${#FILES[@]}" -gt 50 ] && ok "${#FILES[@]} scripts read" || no "the repository's scripts are listed" "${#FILES[@]} found"
is "every raw input in them says why it is safe (else: jst_json_text, _jst_text.sh)" "$(cd "$ROOT" && python3 "$FIND" "${FILES[@]}")" ""

# --- the same scripts, reading as before the helper (--old) ------------------------------------------------------------
if [ -n "$OLD" ]; then
  cp "$P"/*.sh "$LAB/"; P="$LAB"
  # raw input: on purpose, what --old is for
  { echo 'jst_json_text() {'; echo '  jq -Rs . ${1+"$1"}'; echo '}'; } > "$LAB/_jst_text.sh"
fi
. "$P/_jst_text.sh"

echo "2. the helper"
# text <edge> <bytes of the letter before it> <letter> → one line whose letter falls across that edge, then two more lines
text() { head -c $(($1 - $2)) /dev/zero | tr '\0' x; printf '%s and on\n\nשורה שנייה — end\n' "$3"; }
damaged=""
for edge in 4095 4096 8190 8191 8192; do
  for c in "1 ש" "1 —" "2 —" "3 😀"; do
    text "$edge" "${c% *}" "${c#* }" > "$LAB/text"
    jst_json_text "$LAB/text" | jq -j . | cmp -s - "$LAB/text" || damaged="$damaged file:$edge:$c"
    jst_json_text < "$LAB/text" | jq -j . | cmp -s - "$LAB/text" || damaged="$damaged stdin:$edge:$c"
    jst_json_text < <(cat "$LAB/text") | jq -j . | cmp -s - "$LAB/text" || damaged="$damaged pipe:$edge:$c"
  done
done
is "every letter across every edge arrives, from a file, stdin and a pipe" "$damaged" ""
is "one JSON string" "$(printf 'a "b" \\ $c\n' | jst_json_text)" '"a \"b\" \\ $c\n"'
is "no text is an empty one" "$(printf '' | jst_json_text)" '""'
head -c 150000 /dev/zero | tr '\0' x > "$LAB/large"; printf '—' >> "$LAB/large"
jst_json_text "$LAB/large" | jq -j . | cmp -s - "$LAB/large" && ok "a text of 150,000 bytes, more than one argument may be" || no "a text of 150,000 bytes"
jst_json_text "$LAB/nowhere" >/dev/null 2>&1; is "a file that isn't there is an error" "$?" 2

echo "3. jira.sh"
export HOME="$LAB/home" XDG_CONFIG_HOME="$LAB/home/.config" XDG_CACHE_HOME="$LAB/home/.cache" GIT_CONFIG_NOSYSTEM=1
unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID LOCALAPPDATA 2>/dev/null
J="$LAB/proj"; mkdir -p "$J/.jst" "$LAB/bin" "$XDG_CACHE_HOME/jira-sdlc"; git -C "$J" init -q
printf 'cloud-1' > "$XDG_CACHE_HOME/jira-sdlc/example.invalid.cloudid"
printf 'PROJECT_KEY=XX\nJIRA_ACCOUNT_URL=example.invalid\n' > "$J/.jst/jira-sdlc-tools.env"
printf 'jira-sdlc-tools.local.env\n' > "$J/.jst/.gitignore"
( umask 077; for k in ASSIGNER EXECUTOR REVIEWER; do printf 'JIRA_%s_EMAIL = %s@example.invalid\nJIRA_%s_TOKEN = dummy\n' "$k" "$k" "$k"; done
  printf 'GITHUB_PAT_TOKEN = dummy\n' ) > "$J/.jst/jira-sdlc-tools.local.env"
cat > "$LAB/bin/curl" <<'CURL'
#!/usr/bin/env bash
out=/dev/null method=GET
while [ $# -gt 0 ]; do
  case "$1" in -o) out=$2; shift 2 ;; -X) method=$2; shift 2 ;; -K) cat >/dev/null; shift 2 ;;
    --data) printf '%s' "$2" > "$SENT"; shift 2 ;; -H|-w|--max-time) shift 2 ;; *) shift ;; esac
done
case "$method" in PUT) : > "$out"; printf 204 ;; *) printf '{"id":"1","key":"XX-1"}' > "$out"; printf 201 ;; esac
CURL
chmod +x "$LAB/bin/curl"
export SENT="$LAB/sent"
jira() { (cd "$J" && PATH="$LAB/bin:$PATH" bash "$P/jira.sh" --role executor "$@" >/dev/null); }
sent() { jq -j "[$1.content[].content[].text] | join(\"\\n\") + \"\\n\"" "$SENT" | cmp -s - "$LAB/lines" && echo same || echo damaged; }
got=""
for edge in 4095 8190; do
  for c in "1 ש" "1 —" "2 —"; do
    text "$edge" "${c% *}" "${c#* }" > "$LAB/text"
    grep . "$LAB/text" > "$LAB/lines"   # what Jira gets: a paragraph for each line that isn't blank
    for what in create edit comment; do
      : > "$SENT"
      case $what in
        create)  jira issue create --project XX --type Task --summary S --desc-file "$LAB/text"; r=$(sent .fields.description) ;;
        edit)    jira issue edit XX-1 --desc-file "$LAB/text"; r=$(sent .fields.description) ;;
        comment) jira issue comment add XX-1 --body-file "$LAB/text"; r=$(sent .body) ;;
      esac
      [ "$r" = same ] || got="$got $what:$edge:$c=$r"
    done
  done
done
is "a description (create, edit) and a comment arrive byte for byte" "$got" ""

echo
printf '== %s passed, %s failed (%s) ==\n' "$PASS" "$FAIL" "$(jq --version)"
[ "$FAIL" = 0 ]
