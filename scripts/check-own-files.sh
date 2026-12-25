#!/usr/bin/env bash
# check-own-files.sh — a run posts only what it wrote itself (backlog item 435: a run whose Write was refused, because an
# older run's /tmp/<KEY>-report.md was there, posted that older report under its own name).
#
#   1. The skills and the shared files they follow name no posted file every run shares: each is in the conversation's
#      own folder (<RUN_DIR>, /tmp/jira-sdlc-<conversation id>), and every skill that says <RUN_DIR> defines it.
#   2. The guard (_jst_body.sh): jira.sh comment add and gh.sh pr … refuse an older run's file under one of the old
#      shared names, before anything is sent. A resumed run's own file, a file the user hands over whatever its age, and
#      a call from outside a conversation are posted. (repos.sh open-prs, through gh.sh: check-repos.sh.)
#   3. jira.sh issue comment delete: the role's own comment only; another's is refused with no DELETE sent; a missing
#      Jira permission is said plainly.
#
# --ports runs 2 and 3 through the win/ scripts too, and compares their output with the bash ones' (needs pwsh; skipped
# with a notice when absent), the two side by side. Scratch files only, a fake curl and gh, no network, no credentials:
# about half a minute (without --ports, a few seconds). Run it after touching _jst_body, a comment verb, or a file name in a skill.
# Usage: bash scripts/check-own-files.sh [--ports]
set -u
ROOT=$(cd "$(dirname "$0")/.." && pwd)
SK="$ROOT/plugins/jira-sdlc/skills"; P="$SK/_shared/scripts/posix"; W="$SK/_shared/scripts/win"
PORTS=""
case "${1:-}" in "") ;; --ports) PORTS=1 ;; *) echo "check-own-files: unknown argument '$1'" >&2; exit 2 ;; esac
LAB=$(mktemp -d "${TMPDIR:-/tmp}/own-files.XXXXXX"); trap 'rm -rf "$LAB"' EXIT
export HOME="$LAB/home" XDG_CONFIG_HOME="$LAB/home/.config" XDG_CACHE_HOME="$LAB/home/.cache" GIT_CONFIG_NOSYSTEM=1
unset CLAUDE_CONFIG_DIR CLAUDE_CODE_SESSION_ID JSW_LANDING LOCALAPPDATA 2>/dev/null
mkdir -p "$HOME/.claude/projects/-w"
ok() { printf '  ok    %s\n' "$1"; }   # counted from the log at the end: the ports run in subshells
no() { printf '  FAIL  %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/          /'; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1" "got:  $2
want: $3"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "got:  $2
want: …$3…" ;; esac; }

names() {
echo "1. the names in the skills"
# A /tmp name a file is written to: the conversation's folder, or the QA run's (its own stamp). /tmp/err is a curl
# response, never posted.
is "no skill or shared file names a /tmp file every run shares" \
  "$(grep -rnoE '/tmp/[^ `",)]+' --include='*.md' "$SK" | grep -vE ':/tmp/(jira-sdlc-(\$\{CLAUDE_SESSION_ID\}|<)|jira-task-qa/<KEY>-<|<KEY>-…|err)' | sed "s#^$SK/##")" ""
for f in $(grep -rl '<RUN_DIR>' --include=SKILL.md "$SK"); do
  has "$(basename "$(dirname "$f")") says what <RUN_DIR> is" "$(cat "$f")" '**`<RUN_DIR>`** is `/tmp/jira-sdlc-${CLAUDE_SESSION_ID}`'
done
is "every skill that posts a report, an issue or a PR body uses it" \
  "$(grep -l '<RUN_DIR>' "$SK"/jira-task-{assigner,executor,reviewer}/SKILL.md | wc -l | tr -d ' ')" 3
}

# --- fixtures: a project with dummy credentials, a conversation, a fake curl and gh that log what they were sent -----
J="$LAB/proj"; mkdir -p "$J/.jst" "$LAB/bin"; git -C "$J" init -q
printf 'PROJECT_KEY=XX\nJIRA_ACCOUNT_URL=example.invalid\n' > "$J/.jst/jira-sdlc-tools.env"
printf 'jira-sdlc-tools.local.env\n' > "$J/.jst/.gitignore"
( umask 077; for k in ASSIGNER EXECUTOR REVIEWER; do printf 'JIRA_%s_EMAIL = %s@example.invalid\nJIRA_%s_TOKEN = dummy\n' "$k" "$k" "$k"; done
  printf 'GITHUB_PAT_TOKEN = dummy\n' ) > "$J/.jst/jira-sdlc-tools.local.env"
mkdir -p "$XDG_CACHE_HOME/jira-sdlc"; printf 'cloud-1' > "$XDG_CACHE_HOME/jira-sdlc/example.invalid.cloudid"
# answer <method> <path> — Jira's answer, "<code> <body>": /myself is the executor's account. Comment 11 is its own, 12
# the reviewer's; 13, 14 and 15 are its own on a project that lets it delete none (each way Jira says so); 16 meets a 500.
answer() {
  case "$1 $2" in
    "GET /myself") echo '200 {"accountId":"acc-executor","displayName":"Task Executor"}' ;;
    "GET /issue/XX-1/comment/12") echo '200 {"id":"12","author":{"accountId":"acc-reviewer","displayName":"Task Reviewer"}}' ;;
    "GET /issue/XX-1/comment/1"[13456]) echo '200 {"id":"1","author":{"accountId":"acc-executor","displayName":"Task Executor"}}' ;;
    "DELETE /issue/XX-1/comment/11") echo '204 ' ;;
    "DELETE /issue/XX-1/comment/13") echo '400 {"errorMessages":["You do not have the permission to delete this comment."]}' ;;
    "DELETE /issue/XX-1/comment/14") echo '403 {"errorMessages":["You do not have the permission to delete this comment."]}' ;;
    "DELETE /issue/XX-1/comment/16") echo '500 {"errorMessages":["Internal error."]}' ;;
    "POST /issue/XX-1/comment") echo '201 {"id":"20"}' ;;
    *) echo '404 {"errorMessages":["Can not find a comment for the id."]}' ;;
  esac
}
{ printf '#!/usr/bin/env bash\n'; declare -f answer; cat <<'CURL'
out=/dev/null method=GET url="" body=""
while [ $# -gt 0 ]; do
  case "$1" in -o) out=$2; shift 2 ;; -X) method=$2; shift 2 ;; -K) cat >/dev/null; shift 2 ;; --data) body=$2; shift 2 ;;
    -H|-w|--max-time) shift 2 ;; -*) shift ;; *) url=$1; shift ;; esac
done
path=${url#*/rest/api/3}; a=$(answer "$method" "$path")
printf '%s %s %s\n' "$method" "$path" "$body" >> "$SENT"
printf '%s' "${a#* }" > "$out"; printf '%s' "${a%% *}"
CURL
} > "$LAB/bin/curl"
printf '#!/usr/bin/env bash\nprev=""; for a in "$@"; do case "$prev" in --body-file|-F) cat "$a" >> "$SENT" ;; esac; case "$a" in --body-file=*) cat "${a#*=}" >> "$SENT" ;; esac; prev=$a; done\n' > "$LAB/bin/gh"
chmod +x "$LAB/bin/curl" "$LAB/bin/gh"
# The same answers for jira.ps1, whose HTTP call is a cmdlet: a function of that name, asked first, that throws as pwsh does.
cat > "$LAB/web.ps1" <<'PS'
$script:rest = @($args)
function global:Invoke-WebRequest {
    param([string]$Uri, [string]$Method, $Headers, [switch]$UseBasicParsing, [int]$TimeoutSec, [string]$ContentType, [string]$Body)
    $path = $Uri -replace '^.*/rest/api/3', ''
    $a = [string](& bash "$env:LAB_ANSWER" $Method $path)
    Add-Content -LiteralPath $env:SENT -Value "$Method $path $Body"
    $code = [int]$a.Substring(0, 3); $text = $a.Substring(4)
    if ($code -lt 300) { return [pscustomobject]@{ Content = $text } }
    $ex = [Microsoft.PowerShell.Commands.HttpResponseException]::new("$code", [System.Net.Http.HttpResponseMessage]::new([System.Net.HttpStatusCode]$code))
    $er = [System.Management.Automation.ErrorRecord]::new($ex, 'fake', 'InvalidOperation', $null)
    $er.ErrorDetails = [System.Management.Automation.ErrorDetails]::new($text)
    throw $er
}
& "$env:LAB_WIN/jira.ps1" @script:rest
exit $LASTEXITCODE
PS
{ declare -f answer; printf 'answer "$@"\n'; } > "$LAB/answer.sh"
export LAB_ANSWER="$LAB/answer.sh" LAB_WIN="$W"

ID=11111111-2222-4333-8444-555555555555   # this run's conversation: it began on the 25th at 08:00, and was resumed at 11:00
printf '%s\n' '{"type":"mode","sessionId":"x"}' '{"type":"user","timestamp":"2026-12-25T08:00:00.120Z"}' \
  '{"type":"user","timestamp":"2026-12-25T11:00:00.120Z"}' > "$HOME/.claude/projects/-w/$ID.jsonl"
OLD=202612241903.11 NEW=202612250930.00
file() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; TZ=UTC touch -t "$3" "$1"; }   # file <path> <text> <mtime, UTC>

run_port() {   # run_port <name>, with JX and GHX the port's jira and gh commands: parts 2 and 3
  local port="$1" n f
  # its own temp folder (where the old shared names sit), its own log of what was sent
  export TMPDIR="$LAB/$port/tmp" SENT="$LAB/$port/sent"; mkdir -p "$TMPDIR"
  jr() { : > "$SENT"; OUT=$(cd "$J" && PATH="$LAB/bin:$PATH" "${JX[@]}" --role executor issue comment "$@" 2>&1); RC=$?; }
  gx() { : > "$SENT"; OUT=$(cd "$J" && PATH="$LAB/bin:$PATH" "${GHX[@]}" "$@" 2>&1); RC=$?; }
  export CLAUDE_CODE_SESSION_ID=$ID

  echo "2. an older run's file ($port)"
  file "$TMPDIR/XX-1-report.md" "THE OLD REVIEW" "$OLD"
  jr add XX-1 --body-file "$TMPDIR/XX-1-report.md"
  is "comment add refuses an old file of the shared name: nothing sent" "rc=$RC sent=$(cat "$SENT")" "rc=2 sent="
  has "  …naming the file and when it was written" "$OUT" "jira: $TMPDIR/XX-1-report.md is an older run's: written 2026-12-24T19:03:11Z ("
  has "  …when the conversation began, and where to write" "$OUT" " ago), before this conversation began (2026-12-25T08:00:00Z). Nothing was posted. Write this run's text to /tmp/jira-sdlc-$ID/"
  printf '%s\n' "$OUT" | sed -E "s#$LAB/$port/##; s/\([0-9]+ (hours|minutes) ago\)/(AGE)/" > "$LAB/old.$port"
  for n in report pr-body fix-summary; do
    file "$TMPDIR/XX-1-$n.md" "THE OLD TEXT" "$OLD"
    for f in "pr review 5 -R a/b --comment --body-file" "pr comment 5 -R a/b -F" "pr create -R a/b --title t --body-file"; do
      # shellcheck disable=SC2086
      gx $f "$TMPDIR/XX-1-$n.md"; is "gh ${f%% -*} refuses an old $n: gh never runs" "rc=$RC sent=$(cat "$SENT")" "rc=5 sent="
    done
  done
  gx pr edit 5 "--body-file=$TMPDIR/XX-1-pr-body.md"; is "gh pr edit --body-file=… too" "rc=$RC sent=$(cat "$SENT")" "rc=5 sent="

  # what must pass
  file "$TMPDIR/jira-sdlc-$ID/XX-1-executor-report.md" "MY REPORT" "$NEW"
  jr add XX-1 --body-file "$TMPDIR/jira-sdlc-$ID/XX-1-executor-report.md"
  is "the run's own file is posted, with the old one still there" "rc=$RC $(grep -c 'MY REPORT' "$SENT") $(grep -c OLD "$SENT")" "rc=0 1 0"
  file "$TMPDIR/XX-1-report.md" "MINE, FROM BEFORE THE RESUME" "$NEW"
  jr add XX-1 --body-file "$TMPDIR/XX-1-report.md"
  is "a resumed run's own file passes, though older than its resume, even under the shared name" "rc=$RC $(grep -c 'BEFORE THE RESUME' "$SENT")" "rc=0 1"
  file "$TMPDIR/XX-1-notes.md" "FROM THE USER" "$OLD"; file "$LAB/$port/docs/XX-1-report.md" "FROM THE USER" "$OLD"
  for f in "$TMPDIR/XX-1-notes.md" "$LAB/$port/docs/XX-1-report.md"; do
    jr add XX-1 --body-file "$f"; is "an old file the user hands over is posted: ${f#"$LAB/$port"/}" "rc=$RC $(grep -c 'FROM THE USER' "$SENT")" "rc=0 1"
    gx pr comment 5 --body-file "$f"; is "  …and through gh" "rc=$RC $(grep -c 'FROM THE USER' "$SENT")" "rc=0 1"
  done
  file "$TMPDIR/XX-1-report.md" "THE OLD REVIEW" "$OLD"
  unset CLAUDE_CODE_SESSION_ID
  jr add XX-1 --body-file "$TMPDIR/XX-1-report.md"; is "outside a conversation nothing is refused" "rc=$RC" "rc=0"
  export CLAUDE_CODE_SESSION_ID=no-transcript
  jr add XX-1 --body-file "$TMPDIR/XX-1-report.md"; is "a conversation with no transcript to read: not refused" "rc=$RC" "rc=0"
  export CLAUDE_CODE_SESSION_ID=$ID
  jr add XX-1 --body-file "$TMPDIR/jira-sdlc-$ID/never-written.md"
  is "a file that was never written: refused, nothing sent" "rc=$RC $OUT sent=$(cat "$SENT")" "rc=1 jira: file not found: $TMPDIR/jira-sdlc-$ID/never-written.md sent="

  echo "3. comment delete ($port)"; : > "$LAB/del.$port"
  # jira.ps1 prints a one-item errorMessages without its [ ], jira.sh with them (an older difference): compared without
  del() { jr delete XX-1 "$1"; OUT=$(printf '%s' "$OUT" | sed 's/\["/"/; s/"\]/"/'); printf '%s rc=%s %s\n' "$1" "$RC" "$OUT" >> "$LAB/del.$port"; }
  del 11; is "the role's own comment is deleted, nothing printed" "rc=$RC out=$OUT $(grep -c '^DELETE /issue/XX-1/comment/11 ' "$SENT")" "rc=0 out= 1"
  del 12; is "another author's is refused: no DELETE sent" "rc=$RC $(grep -c DELETE "$SENT")" "rc=6 0"
  has "  …naming the author" "$OUT" "jira: comment 12 on XX-1 is Task Reviewer's, not the executor account's: not deleted"
  for n in 13 14 15; do del $n; is "no permission (comment $n): exit 6" "$RC" 6
    has "  …said plainly" "$OUT" "jira: Jira didn't let the executor account delete its own comment $n on XX-1: the project must give it the \"Delete own comments\" permission."; done
  del 16; is "another failure keeps its own code and words" "rc=$RC $OUT" 'rc=7 jira: HTTP 500 — unexpected status: "Internal error."'
  del 99; is "no such comment: exit 4, no DELETE sent" "rc=$RC $(grep -c DELETE "$SENT")" "rc=4 0"
  for n in "" all 11/../../XX-2; do del "$n"; is "not a comment's id ('$n'): a usage error, nothing sent" "rc=$RC sent=$(cat "$SENT")" "rc=2 sent="; done
  unset CLAUDE_CODE_SESSION_ID
}
names > "$LAB/log.1"
( JX=(bash "$P/jira.sh") GHX=(bash "$P/gh.sh"); run_port posix ) > "$LAB/log.2" 2>&1 &
if [ -n "$PORTS" ] && ! command -v pwsh >/dev/null 2>&1; then echo "ports: skipped — pwsh is not installed"; PORTS=""; fi
if [ -n "$PORTS" ]; then
  ( JX=(pwsh -NoProfile -File "$LAB/web.ps1") GHX=(pwsh -NoProfile -File "$W/gh.ps1"); run_port win ) > "$LAB/log.3" 2>&1 &
fi
wait
if [ -n "$PORTS" ]; then
  { is "ports: the refusal reads the same" "$(cat "$LAB/old.win")" "$(cat "$LAB/old.posix")"
    is "ports: comment delete's answers read the same" "$(cat "$LAB/del.win")" "$(cat "$LAB/del.posix")"; } > "$LAB/log.4"
fi
cat "$LAB"/log.*
PASS=$(cat "$LAB"/log.* | grep -c '^  ok '); FAIL=$(cat "$LAB"/log.* | grep -c '^  FAIL ')
# A port that died part-way ran fewer checks, none of them failed: its last one must be there.
[ "$(cat "$LAB"/log.[23] | grep -c "not a comment's id ('11/")" = "$((1 + ${PORTS:-0}))" ] || { echo "  FAIL  a port's run ended before its last check"; FAIL=$((FAIL + 1)); }

echo
if [ "$FAIL" = 0 ]; then echo "check-own-files: $PASS passed"; else echo "check-own-files: $FAIL failed, $PASS passed"; exit 1; fi
