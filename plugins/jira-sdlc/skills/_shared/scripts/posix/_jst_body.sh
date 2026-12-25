# _jst_body.sh — is a body file an older run's? Sourced by jira.sh and gh.sh, never run.
# win/_jst_body.ps1 is its twin; keep the two in step.
#
# The skills write what they post into their conversation's own folder (/tmp/jira-sdlc-<conversation id>/). Before
# that, they used one name per issue (/tmp/<KEY>-report.md, -pr-body.md, -fix-summary.md), and a run whose Write was
# refused, because an older run's file was there, posted that older text (backlog item 435).
#
# jst_old_body <file> — exit 0, the reason in JST_OLD_BODY, when all three hold; else exit 1:
#   - a Claude Code conversation is asking (CLAUDE_CODE_SESSION_ID): a person's shell, CI and the web app never are;
#   - the file has one of those old names, straight in the temp folder: any other file is taken as handed over on
#     purpose, whatever its age;
#   - it was last written before the conversation began. The conversation, not the app's run: a resumed run keeps its
#     conversation, so what it wrote before it stopped is still its own.
# The beginning is the first timestamp of the conversation's transcript. No transcript to read: no refusal.
jst_old_body() {
  local f=$1 id=${CLAUDE_CODE_SESSION_ID:-} dir t tmp="" began="" m wrote age
  JST_OLD_BODY=""
  case "$id" in ''|*[!A-Za-z0-9-]*) return 1 ;; esac
  [ -f "$f" ] || return 1
  printf '%s\n' "${f##*/}" | grep -Eqx '[A-Za-z][A-Za-z0-9_]*-[0-9]+-(report|pr-body|fix-summary)\.md' || return 1
  dir=$(cd "$(dirname "$f")" 2>/dev/null && pwd -P) || return 1
  for t in /tmp "${TMPDIR:-/tmp}"; do
    [ "$dir" = "$(cd "$t" 2>/dev/null && pwd -P)" ] && tmp=1
  done
  [ -n "$tmp" ] || return 1
  for t in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}"/projects/*/"$id".jsonl; do
    [ -f "$t" ] || continue
    began=$(grep -m1 -oE '"timestamp":"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}' "$t" 2>/dev/null | head -1 | cut -d'"' -f4)
    break
  done
  [ -n "$began" ] || return 1
  m=$(stat -c %Y "$f" 2>/dev/null || stat -f %m "$f" 2>/dev/null) || return 1
  wrote=$(date -u -d "@$m" +%Y-%m-%dT%H:%M:%S 2>/dev/null || date -u -r "$m" +%Y-%m-%dT%H:%M:%S 2>/dev/null) || return 1
  [[ "$wrote" < "$began" ]] || return 1
  age=$(( ($(date +%s) - m) / 60 ))
  if [ "$age" -ge 120 ]; then age="$((age / 60)) hours"; else age="$age minutes"; fi
  JST_OLD_BODY="$f is an older run's: written ${wrote}Z ($age ago), before this conversation began (${began}Z). Nothing was posted. Write this run's text to /tmp/jira-sdlc-$id/ and post that; if the user asked for this very file, copy it there first"
}
