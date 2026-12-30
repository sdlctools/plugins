#!/usr/bin/env bash
# check-credentials.sh — regression checks for credential profiles (JSW-37):
# where the scripts' credentials come from, and that they never come from two
# places at once.
#
# The eight cases the issue names, each end to end through the real scripts:
#   1. a project with its own credentials ignores profiles (and the default);
#   2. a project naming a profile (JST_CREDENTIALS) uses it;
#   3. the machine default applies only when the project names none;
#   4. a partial set in the project fails, and nothing falls back to a profile;
#   5. an owner mismatch fails, naming both sides (a member's owner counts);
#   6. a profile open to group or others (0644) is refused;
#   7. a worktree gets no token when the project uses a profile;
#   8. the migration's dry run changes nothing, and --apply changes only the
#      project whose credentials equal a profile's.
#   9. gh.sh refuses `pr merge` unless the web app's landing queue runs it
#      (JSW_LANDING set, JSW-44), and lets every other command through.
#  10. one quote rule, in the reader (JSW-71): one matching pair taken off, for
#      every key, and no caller strips its own (a quoted Jira token reaching
#      curl unquoted is check-contracts.sh's fake curl);
#  11. a credential key in the committed team file is refused, with a remedy;
#  12. a project made from the local env template runs on its profile.
# Plus, on every output: no value of any dummy credential is ever printed.
#
# Scratch everything: projects in $TMPDIR, XDG_CONFIG_HOME pointing at a
# scratch config, dummy values, a fake gh that answers by token. It never reads
# the machine's real ~/.config/jira-sdlc or any real local env, and needs no
# network (jira.sh's site is example.invalid, so its whoami fails fast).
#
# Usage:  bash scripts/check-credentials.sh [--ports]
#           --ports   also run the cases through the win/ ports (needs pwsh;
#                     skipped with a notice when absent)
# Exit 0 — every check passed. Exit 1 — at least one failed, named on stdout.

set -u
cd "$(dirname "$0")/.." || exit 1
ROOT=$PWD
P="$ROOT/plugins/jira-sdlc/skills/_shared/scripts/posix"
W="$ROOT/plugins/jira-sdlc/skills/_shared/scripts/win"
PORTS=""; [ "${1:-}" = "--ports" ] && PORTS=1

LAB=$(mktemp -d)
trap 'rm -rf "$LAB"' EXIT
export HOME="$LAB/home"; mkdir -p "$HOME"
export XDG_CONFIG_HOME="$HOME/.config"
export XDG_CACHE_HOME="$LAB/cache"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$LAB/gitconfig"
git config --file "$GIT_CONFIG_GLOBAL" user.email t@t
git config --file "$GIT_CONFIG_GLOBAL" user.name t
git config --file "$GIT_CONFIG_GLOBAL" init.defaultBranch development
PROFILES="$XDG_CONFIG_HOME/jira-sdlc/profiles"
mkdir -p "$PROFILES"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$1"; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else no "$1 (want '$3', got '$2')"; fi; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) no "$1 (no '$3' in: $2)" ;; esac; }
. "$ROOT/scripts/lib/contracts.sh"   # contract_run: the contract files' cases (check-contracts.sh)

# --- fixtures -----------------------------------------------------------------
KEYS="JIRA_ASSIGNER_EMAIL JIRA_ASSIGNER_TOKEN JIRA_EXECUTOR_EMAIL JIRA_EXECUTOR_TOKEN JIRA_REVIEWER_EMAIL JIRA_REVIEWER_TOKEN GITHUB_PAT_TOKEN"

# group <tag> — the seven keys with dummy values marked <tag> (dummy-<tag>-<key>).
group() { local k; for k in $KEYS; do printf '%s = dummy-%s-%s\n' "$k" "$1" "$k"; done; }

# profile <name> <owners> <tag> [mode] — a profile file.
profile() {
  { group "$3"; printf 'PROFILE_GITHUB_OWNERS = %s\n' "$2"; } > "$PROFILES/$1.env"
  chmod "${4:-600}" "$PROFILES/$1.env"
}

# mkproj <dir> <owner> — a repo whose origin is github.com:<owner>/app, with a
# committed .jst/ (team env + ignore rule) and no local env yet.
mkproj() {
  mkdir -p "$1/.jst"; git -C "$1" init -q
  git -C "$1" remote add origin "git@github.com:$2/app.git"
  printf 'PROJECT_KEY=XX\nJIRA_ACCOUNT_URL=example.invalid\n' > "$1/.jst/jira-sdlc-tools.env"
  printf 'jira-sdlc-tools.local.env\n' > "$1/.jst/.gitignore"
  mkdir -p "$1/stack.d"   # its stack.d/stack.conf (stack contract 4, JSW-151): its branches and members
  printf 'MEMBERS=none\nBASE_BRANCH=development\nPRODUCTION_BRANCH=main\nRELEASE_BUMP=minor\nRELEASE_MEMBERS=none\n' > "$1/stack.d/stack.conf"
  git -C "$1" add .jst stack.d && git -C "$1" commit -qm init
}
local_env() { ( umask 077; cat > "$1/.jst/jira-sdlc-tools.local.env" ); }

# A fake gh: answers `api user` with a login chosen by the token it was given,
# so a test sees WHICH credential gh.sh passed without printing it.
mkdir -p "$LAB/bin"
cat > "$LAB/bin/gh" <<'EOF'
#!/usr/bin/env bash
case "${GH_TOKEN:-}" in
  dummy-own-GITHUB_PAT_TOKEN) who=own ;;
  dummy-acme-GITHUB_PAT_TOKEN) who=acme-profile ;;
  dummy-dflt-GITHUB_PAT_TOKEN) who=default-profile ;;
  "") echo "fake gh: no GH_TOKEN" >&2; exit 4 ;;
  *) who=other ;;
esac
[ "$*" = "api user --jq .login" ] && { echo "$who"; exit 0; }
case "$*" in "pr merge "*|"pr -R "*" merge "*) echo "fake gh: merged as $who"; exit 0 ;; esac
echo "fake gh: not faked: $*" >&2; exit 1
EOF
chmod +x "$LAB/bin/gh"
export PATH="$LAB/bin:$PATH"

# src <dir> <command…> — run a reader call from inside <dir>.
src() { local d=$1; shift; ( cd "$d" && . "$P/_jst_root.sh" && . "$P/_jst_config.sh" && jst_config_init && "$@" ); }
ghwho() { ( cd "$1" && bash "$P/gh.sh" api user --jq .login 2>&1 ); }
credrow() { ( cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null ) | grep -E '^\| credentials \|'; }
# sccred <dir> — statuscheck's table as the contract has it: its title, its header, the credentials row and its
# remedy (the other rows depend on the machine: Jira and GitHub are unreachable here), then its exit code.
scc() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| credentials \||^- `credentials`'; return "$rc"; }
ALL_OUT="$LAB/all-output"; : > "$ALL_OUT"
keep() { printf '%s\n' "$1" >> "$ALL_OUT"; printf '%s' "$1"; }

profile acme "acme" acme
profile dflt "acme" dflt
printf 'dflt\n' > "$XDG_CONFIG_HOME/jira-sdlc/default"

# --- 1. own credentials ignore profiles ------------------------------------------
echo "1. a project with its own credentials ignores profiles"
mkproj "$LAB/own" acme
{ group own; printf 'JST_CREDENTIALS = acme\n'; } | local_env "$LAB/own"
source_of() { ( cd "$1" && . "$P/_jst_root.sh" && . "$P/_jst_config.sh" && jst_config_init && jst_cred_resolve && echo "$JST_CRED_SOURCE" ); }
is "  source is the project, even naming a profile and with a default" "$(source_of "$LAB/own")" project
is "  jst_cred reads the project's own value" "$(src "$LAB/own" jst_cred JIRA_EXECUTOR_EMAIL)" dummy-own-JIRA_EXECUTOR_EMAIL
is "  gh.sh passes the project's PAT" "$(keep "$(ghwho "$LAB/own")")" own
has "  credentials row: project .jst/" "$(keep "$(credrow "$LAB/own")")" "| credentials | OK | project .jst/"
contract_run statuscheck credentials-project scc "$LAB/own"
# The CI a gate waits for (JSW-89, stories-spec.md §10): each workflow listed in .jst/ is one of its repo's, checked in
# the checkout (by file or by its name:); empty is no gate (INFO); one not found, or a repo not checked out, WARNs.
scci() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| ci_required'; return "$rc"; }
mkdir -p "$LAB/own/.github/workflows"; printf 'name: Validator\non: [pull_request]\n' > "$LAB/own/.github/workflows/validator.yml"
printf 'JST_CI_REQUIRED=validator.yml\n' >> "$LAB/own/.jst/jira-sdlc-tools.env"
contract_run statuscheck ci-required scci "$LAB/own"
sed -i.bak '/^JST_CI_REQUIRED/d' "$LAB/own/.jst/jira-sdlc-tools.env"
printf 'JST_CI_REQUIRED=Validator nosuch.yml\nJST_CI_REQUIRED_FEATURES=validator.yml app:ci.yml\n' >> "$LAB/own/.jst/jira-sdlc-tools.env"
contract_run statuscheck ci-required-missing scci "$LAB/own"
# JST_CI_AFTER_LAND (JSW-178): the workspace's own checks judged after the land. A name that says nothing WARNs, saying why:
# no such workflow, one no gate names, a member's.
scal() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| ci_after_land'; return "$rc"; }
contract_run statuscheck ci-after-land-none scal "$LAB/own"
sed -i.bak '/^JST_CI_REQUIRED/d' "$LAB/own/.jst/jira-sdlc-tools.env"
printf 'JST_CI_REQUIRED=.:validator.yml\nJST_CI_AFTER_LAND=validator.yml\n' >> "$LAB/own/.jst/jira-sdlc-tools.env"
contract_run statuscheck ci-after-land scal "$LAB/own"
printf 'name: Other\non: [pull_request]\n' > "$LAB/own/.github/workflows/other.yml"
sed -i.bak '/^JST_CI_AFTER_LAND/d' "$LAB/own/.jst/jira-sdlc-tools.env"
printf 'JST_CI_AFTER_LAND=validator.yml nosuch.yml other.yml app:ci.yml\n' >> "$LAB/own/.jst/jira-sdlc-tools.env"
contract_run statuscheck ci-after-land-ignored scal "$LAB/own"
if [ -n "$PORTS" ] && command -v pwsh >/dev/null 2>&1; then
  is "  ci_after_land: statuscheck.ps1 prints the same row" \
    "$(cd "$LAB/own" && STATUSCHECK_FORCE_OS=linux pwsh -NoProfile -File "$P/../win/statuscheck.ps1" --role executor 2>/dev/null | tr -d '\r' | grep '^| ci_after_land')" "$(scal "$LAB/own" | grep '^| ci_after_land')"
fi
sed -i.bak '/^JST_CI_AFTER_LAND/d' "$LAB/own/.jst/jira-sdlc-tools.env"
sed -i.bak '/^JST_CI_REQUIRED/d' "$LAB/own/.jst/jira-sdlc-tools.env"; rm -rf "$LAB/own/.github" "$LAB/own/.jst/jira-sdlc-tools.env.bak"
# Story QA's settings (JSW-90, stories-spec.md §10): the story_qa row says what the machine reads, defaults named; a value
# that is none of the allowed ones WARNs, saying what it is read as (the strictest), never FAILs.
scqa() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| story_qa'; return "$rc"; }
contract_run statuscheck qa-defaults scqa "$LAB/own"
printf 'JST_QA=required\nJST_STORY_QA_ON_REFRESH=hold\nJST_STORY_QA_ROUNDS=2\n' >> "$LAB/own/.jst/jira-sdlc-tools.env"
contract_run statuscheck qa-set scqa "$LAB/own"
sed -i.bak '/^JST_QA=\|^JST_STORY_QA_/d' "$LAB/own/.jst/jira-sdlc-tools.env"
printf 'JST_QA=requird\nJST_STORY_QA_ON_REFRESH=keep\nJST_STORY_QA_ROUNDS=none\n' >> "$LAB/own/.jst/jira-sdlc-tools.env"
contract_run statuscheck qa-invalid scqa "$LAB/own"
sed -i.bak '/^JST_QA=\|^JST_STORY_QA_/d' "$LAB/own/.jst/jira-sdlc-tools.env"; rm -f "$LAB/own/.jst/jira-sdlc-tools.env.bak"
# The user's commands' ask rule (JSW-91, stories-spec.md §11, D16): the user_ask row OK with Bash(*user.sh*) in the
# project's .claude/settings.json (ask_rule.sh write, jst-install's: once, the file's other keys kept), WARN without it or
# when the file isn't JSON, never FAIL.
scask() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| user_ask'; return "$rc"; }
contract_run statuscheck ask-missing scask "$LAB/own"
mkdir -p "$LAB/own/.claude"; printf '{"permissions": {"deny": ["Read(x)"]}, "env": {"A": "1"}}\n' > "$LAB/own/.claude/settings.json"
is "ask_rule.sh write: the rule added, the file's other keys kept" "$(bash "$P/ask_rule.sh" write "$LAB/own" | sed "s#$LAB#<LAB>#"); $(jq -c . "$LAB/own/.claude/settings.json")" \
  'ask_rule=written <LAB>/own/.claude/settings.json; {"permissions":{"deny":["Read(x)"],"ask":["Bash(*user.sh*)"]},"env":{"A":"1"}}'
is "  …again: present, the file as it was" "$(bash "$P/ask_rule.sh" write "$LAB/own" | cut -d' ' -f1); $(jq -c . "$LAB/own/.claude/settings.json")" \
  'ask_rule=present; {"permissions":{"deny":["Read(x)"],"ask":["Bash(*user.sh*)"]},"env":{"A":"1"}}'
contract_run statuscheck ask-present scask "$LAB/own"
printf 'not json\n' > "$LAB/own/.claude/settings.json"
is "  …a settings file that isn't JSON: never overwritten (exit 1)" "$(bash "$P/ask_rule.sh" write "$LAB/own" 2>/dev/null; echo "rc=$?"); $(cat "$LAB/own/.claude/settings.json")" "rc=1; not json"
contract_run statuscheck ask-unreadable scask "$LAB/own"
rm -rf "$LAB/own/.claude"
# Where the worktrees go (JSW-132): the worktrees_dir row, INFO "<dir> (present)" (the web app tells the stack plugin
# that folder from it, never opening the local env file), WARN when it is missing or WORKTREES_DIR unset.
scwt() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| worktrees_dir'; return "$rc"; }
contract_run statuscheck worktrees-unset scwt "$LAB/own"
cp "$LAB/own/.jst/jira-sdlc-tools.local.env" "$LAB/own-local.env"
printf 'WORKTREES_DIR=%s\n' "$LAB/own-worktrees" >> "$LAB/own/.jst/jira-sdlc-tools.local.env"
contract_run statuscheck worktrees-missing scwt "$LAB/own"
mkdir -p "$LAB/own-worktrees"
contract_run statuscheck worktrees-present scwt "$LAB/own"
cp "$LAB/own-local.env" "$LAB/own/.jst/jira-sdlc-tools.local.env"; rm -rf "$LAB/own-local.env" "$LAB/own-worktrees"
# The branches (JSW-148, JSW-151): the base_branch and production_branch rows read the project's stack.d/stack.conf, the
# one record; none, or one naming one branch twice, FAILs base_branch naming /stack:survey. Both ports alike.
scbr() { local o rc; o=$( (cd "$1" && bash "$P/statuscheck.sh" --role executor 2>/dev/null); echo "rc=$?"); rc=${o##*rc=}
  printf '%s\n' "${o%rc=*}" | grep -E '^## |^\| check \||^\|---|^\| (base|production)_branch \||^- `base_branch`'; return "$rc"; }
contract_run statuscheck branches-read scbr "$LAB/own"
mv "$LAB/own/stack.d/stack.conf" "$LAB/own-stack.conf"
contract_run statuscheck branches-missing scbr "$LAB/own"
sed 's/^BASE_BRANCH=.*/BASE_BRANCH=main/' "$LAB/own-stack.conf" > "$LAB/own/stack.d/stack.conf"
contract_run statuscheck branches-same scbr "$LAB/own"
mv "$LAB/own-stack.conf" "$LAB/own/stack.d/stack.conf"

# --- 2. a named profile ---------------------------------------------------------
echo "2. a project naming a profile uses it"
mkproj "$LAB/named" acme
printf 'JST_CREDENTIALS = acme\n' >> "$LAB/named/.jst/jira-sdlc-tools.env"
git -C "$LAB/named" commit -qam "name the profile"
is "  gh.sh passes the profile's PAT" "$(keep "$(ghwho "$LAB/named")")" acme-profile
has "  credentials row names the profile and its file" "$(keep "$(credrow "$LAB/named")")" "| credentials | OK | profile acme (~/.config/jira-sdlc/profiles/acme.env)"
contract_run statuscheck credentials-profile scc "$LAB/named"
row=$(credrow "$LAB/named")
has "  …and the match" "$row" "owners match (acme)"
env_row=$( ( cd "$LAB/named" && bash "$P/statuscheck.sh" --role executor 2>/dev/null ) | grep -E '^\| env_local \|')
has "  env_local is optional with a profile" "$env_row" "| env_local | INFO |"
out=$( ( cd "$LAB/named" && bash "$P/get_assignee_email.sh" ) 2>&1 )
is "  get_assignee_email reads the profile's executor email" "$out" "dummy-acme-JIRA_EXECUTOR_EMAIL"

# --- 3. the default only when the project names none -------------------------------
echo "3. the machine default applies only when the project names none"
mkproj "$LAB/plain" acme
is "  no name → the default" "$(keep "$(ghwho "$LAB/plain")")" default-profile
has "  credentials row says it came from the default" "$(keep "$(credrow "$LAB/plain")")" "via the machine default"
contract_run statuscheck credentials-default scc "$LAB/plain"
is "  a name → that profile, not the default" "$(ghwho "$LAB/named")" acme-profile
printf 'JST_CREDENTIALS = nosuch\n' | local_env "$LAB/plain"
out=$(keep "$(ghwho "$LAB/plain")")
has "  a named profile that doesn't exist fails, no fallback to the default" "$out" "profile 'nosuch' (JST_CREDENTIALS in .jst/jira-sdlc-tools.local.env) not found"
has "  …and the row FAILs" "$(keep "$(credrow "$LAB/plain")")" "| credentials | FAIL |"
contract_run statuscheck credentials-missing-profile scc "$LAB/plain"
rm -f "$LAB/plain/.jst/jira-sdlc-tools.local.env"
mv "$XDG_CONFIG_HOME/jira-sdlc/default" "$LAB/default.off"
out=$(keep "$(ghwho "$LAB/plain")"); rc=$( (cd "$LAB/plain" && bash "$P/gh.sh" api user --jq .login >/dev/null 2>&1); echo $?)
has "  no name and no default: no credentials" "$out" "no credentials:"
is "  …gh.sh exits 4" "$rc" 4
mv "$LAB/default.off" "$XDG_CONFIG_HOME/jira-sdlc/default"

# --- 4. a partial project set fails ------------------------------------------------
echo "4. a partial project set fails, never filled in from a profile"
mkproj "$LAB/partial" acme
{ printf 'JIRA_EXECUTOR_EMAIL = dummy-own-JIRA_EXECUTOR_EMAIL\nJIRA_EXECUTOR_TOKEN = dummy-own-JIRA_EXECUTOR_TOKEN\nJST_CREDENTIALS = acme\n'; } | local_env "$LAB/partial"
out=$(keep "$(ghwho "$LAB/partial")")
has "  gh.sh refuses, naming what's missing" "$out" "missing: JIRA_ASSIGNER_EMAIL JIRA_ASSIGNER_TOKEN JIRA_REVIEWER_EMAIL JIRA_REVIEWER_TOKEN GITHUB_PAT_TOKEN"
out=$(keep "$( (cd "$LAB/partial" && bash "$P/jira.sh" --role executor whoami) 2>&1 )")
has "  jira.sh refuses too (even for the role whose pair is set)" "$out" "sets part of the credential group"
has "  the row FAILs" "$(keep "$(credrow "$LAB/partial")")" "| credentials | FAIL | the project's .jst/ sets part of the credential group"
contract_run statuscheck credentials-partial scc "$LAB/partial"
is "  jst_cred gives nothing" "$(src "$LAB/partial" jst_cred JIRA_EXECUTOR_TOKEN)" ""

# --- 5. owner mismatch ---------------------------------------------------------------
echo "5. an owner mismatch fails, naming both sides"
mkproj "$LAB/foreign" globex
printf 'JST_CREDENTIALS = acme\n' | local_env "$LAB/foreign"
out=$(keep "$(credrow "$LAB/foreign")")
has "  the row FAILs with the profile's owners" "$out" "is for GitHub owner(s) acme"
contract_run statuscheck credentials-owner-mismatch scc "$LAB/foreign"
has "  …and the project's" "$out" "owned by globex"
out=$(keep "$(ghwho "$LAB/foreign")")
has "  gh.sh refuses" "$out" "jst-gh: profile 'acme'"
out=$(keep "$( (cd "$LAB/foreign" && bash "$P/jira.sh" --role executor whoami) 2>&1 )")
has "  jira.sh refuses" "$out" "owned by globex"
mkproj "$LAB/members" acme
printf '[submodule "lib"]\n\tpath = lib\n\turl = git@github.com:globex/lib.git\n' > "$LAB/members/.gitmodules"
sed -i 's/^MEMBERS=none$/MEMBERS=lib/' "$LAB/members/stack.d/stack.conf"   # stack.conf's MEMBERS (JSW-151)
printf 'JST_CREDENTIALS = acme\n' | local_env "$LAB/members"
is "  a member's owner counts" "$(src "$LAB/members" jst_project_owners)" "acme globex"
has "  …so the profile doesn't cover the project" "$(keep "$(ghwho "$LAB/members")")" "(not covered: globex)"
profile both "acme globex" both
printf 'JST_CREDENTIALS = both\n' | local_env "$LAB/members"
is "  a profile covering both owners works" "$(ghwho "$LAB/members")" other

# --- 6. a 0644 profile -------------------------------------------------------------
echo "6. a profile open to group or others is refused"
profile loose "acme" loose 644
mkproj "$LAB/loose" acme
printf 'JST_CREDENTIALS = loose\n' | local_env "$LAB/loose"
out=$(keep "$(ghwho "$LAB/loose")")
has "  refused, with the chmod to run" "$out" "chmod 600 ~/.config/jira-sdlc/profiles/loose.env"
has "  the row FAILs" "$(keep "$(credrow "$LAB/loose")")" "(mode 644) — refused"
contract_run statuscheck credentials-open-profile scc "$LAB/loose"
chmod 600 "$PROFILES/loose.env"
is "  …and works once fixed" "$(ghwho "$LAB/loose")" other

# --- 7. worktrees get no tokens --------------------------------------------------------
echo "7. a worktree gets no token when the project uses a profile"
printf 'WORKTREES_DIR=%s\nJST_CREDENTIALS = acme\nGITHUB_PAT_TOKEN =\n' "$LAB/wts" | local_env "$LAB/named"
git -C "$LAB/named" worktree add -q "$LAB/wts/one" -b feature/XX-1-a
out=$(keep "$( (cd "$LAB/wts/one" && bash "$P/ensure_local_env.sh") 2>&1 )")
has "  ensure_local_env copies without the group" "$out" "without the credential group"
got=$(grep -cE "^[[:space:]]*($(echo $KEYS | tr ' ' '|'))[[:space:]]*=" "$LAB/wts/one/.jst/jira-sdlc-tools.local.env")
is "  …so the copy holds no key of it" "$got" 0
has "  …and keeps the rest" "$(cat "$LAB/wts/one/.jst/jira-sdlc-tools.local.env")" "WORKTREES_DIR="
is "  the worktree runs on the profile" "$(ghwho "$LAB/wts/one")" acme-profile
rm -f "$LAB/named/.jst/jira-sdlc-tools.local.env"
git -C "$LAB/named" worktree add -q "$LAB/wts/two" -b feature/XX-2-a
out=$( (cd "$LAB/wts/two" && bash "$P/ensure_local_env.sh"; echo "rc=$?") 2>&1 )
has "  no local env in the main checkout is no error with a profile" "$out" "none needed"
has "  …exit 0" "$out" "rc=0"
is "  …and the worktree runs on the profile" "$(ghwho "$LAB/wts/two")" acme-profile
git -C "$LAB/own" worktree add -q "$LAB/wts/three" -b feature/XX-3-a
(cd "$LAB/wts/three" && bash "$P/ensure_local_env.sh" >/dev/null 2>&1)
is "  a project with its own credentials is copied whole" "$(ghwho "$LAB/wts/three")" own

# --- 8. migration ------------------------------------------------------------------
echo "8. the migration's dry run changes nothing; --apply changes only the matching project"
mkdir -p "$LAB/roots"
mkproj "$LAB/roots/match" acme
{ group acme; printf 'WORKTREES_DIR=%s\n' "$LAB/roots/match-wts"; } | local_env "$LAB/roots/match"
git -C "$LAB/roots/match" worktree add -q "$LAB/roots/match-wts/w1" -b feature/XX-4-a
cp "$LAB/roots/match/.jst/jira-sdlc-tools.local.env" "$LAB/roots/match-wts/w1/.jst/jira-sdlc-tools.local.env"
mkproj "$LAB/roots/nomatch" acme
group other | local_env "$LAB/roots/nomatch"
mkproj "$LAB/roots/wrongowner" globex
group acme | local_env "$LAB/roots/wrongowner"
sums() { find "$LAB/roots" -path '*/.git' -prune -o -type f -print | sort | xargs sha256sum; }
before=$(sums)
out=$(keep "$(bash "$P/jst-credentials.sh" migrate --roots "$LAB/roots" 2>&1)")
is "  the dry run wrote nothing" "$(sums)" "$before"
has "  …and says what it would do" "$out" "$LAB/roots/match	migrate	acme	would set JST_CREDENTIALS=acme"
has "  …with the worktree copy" "$out" "and 1 worktree copy"
has "  …leaves a project with its own credentials" "$out" "$LAB/roots/nomatch	unchanged	-	own credentials"
has "  …and one whose owner the profile doesn't cover" "$out" "$LAB/roots/wrongowner	unchanged	acme"
nm=$(sha256sum < "$LAB/roots/nomatch/.jst/jira-sdlc-tools.local.env")
wo=$(sha256sum < "$LAB/roots/wrongowner/.jst/jira-sdlc-tools.local.env")
out=$(keep "$(bash "$P/jst-credentials.sh" migrate --roots "$LAB/roots" --apply 2>&1)")
has "  --apply migrates the match" "$out" "$LAB/roots/match	migrated	acme"
is "  …the other two unchanged" "$(sha256sum < "$LAB/roots/nomatch/.jst/jira-sdlc-tools.local.env") $(sha256sum < "$LAB/roots/wrongowner/.jst/jira-sdlc-tools.local.env")" "$nm $wo"
for f in "$LAB/roots/match/.jst/jira-sdlc-tools.local.env" "$LAB/roots/match-wts/w1/.jst/jira-sdlc-tools.local.env"; do
  is "  ${f#"$LAB"/} holds no key of the group" "$(grep -cE "^[[:space:]]*($(echo $KEYS | tr ' ' '|'))[[:space:]]*=" "$f")" 0
  has "  …names the profile and keeps the rest" "$(tr '\n' ' ' < "$f")" "WORKTREES_DIR=$LAB/roots/match-wts JST_CREDENTIALS=acme"
  is "  …and is still 0600" "$(stat -c %a "$f" 2>/dev/null || stat -f %Lp "$f")" 600
done
is "  the migrated project runs on the profile" "$(ghwho "$LAB/roots/match")" acme-profile
is "  …and so does its worktree" "$(ghwho "$LAB/roots/match-wts/w1")" acme-profile
out=$(keep "$(bash "$P/jst-credentials.sh" migrate --roots "$LAB/roots" 2>&1)")
has "  a second run sees it as done" "$out" "already names profile acme"

# --- 9. pr merge only from the landing queue ------------------------------------------
echo "9. gh.sh refuses pr merge unless the landing queue runs it (JSW_LANDING)"
# ghrun <dir> <gh arguments…> — gh.sh's stderr+stdout, then its exit code, with JSW_LANDING as the caller has it.
ghrun() { local d=$1; shift; ( cd "$LAB/$d" && bash "$P/gh.sh" "$@" 2>&1; echo "rc=$?" ); }
out=$(keep "$(env -u JSW_LANDING bash -c 'cd "$1" && shift && bash "$0" "$@" 2>&1; echo "rc=$?"' "$P/gh.sh" "$LAB/own" pr merge 7 -R acme/app --merge)")
has "  a run calling gh.sh pr merge itself is refused" "$out" "jst-gh: gh pr merge refused: merges go through the app (jsw merge)"
contract_run gh-merge merge-refused env -u JSW_LANDING bash -c 'cd "$1" && shift && bash "$0" "$@"' "$P/gh.sh" "$LAB/own" pr merge 7 -R acme/app --merge
has "  …exit 5" "$out" "rc=5"
case "$out" in *"fake gh"*) no "  …gh never runs (it did: $out)" ;; *) ok "  …gh never runs" ;; esac
out=$(keep "$(env -u JSW_LANDING bash -c 'cd "$1" && shift && bash "$0" "$@" 2>&1; echo "rc=$?"' "$P/gh.sh" "$LAB/own" pr -R acme/app merge 7)")
has "  the repo flag before merge is refused too" "$out" "rc=5"
out=$(keep "$(env -u JSW_LANDING bash -c 'cd "$1" && shift && bash "$0" "$@" 2>&1; echo "rc=$?"' "$P/gh.sh" "$LAB/plain" pr merge 7)")
has "  refused before the credentials are read" "$out" "rc=5"
out=$(keep "$(JSW_LANDING=12 ghrun own pr merge 7 -R acme/app --merge)")
has "  with JSW_LANDING (the landing queue's merge) gh runs, with the project's PAT" "$out" "fake gh: merged as own"
contract_run gh-merge merge-landing env JSW_LANDING=12 bash -c 'cd "$1" && shift && bash "$0" "$@"' "$P/gh.sh" "$LAB/own" pr merge 7 -R acme/app --merge
has "  …exit 0" "$out" "rc=0"
out=$(keep "$(env -u JSW_LANDING bash -c 'cd "$1" && shift && bash "$0" "$@" 2>&1; echo "rc=$?"' "$P/gh.sh" "$LAB/own" pr view merge)")
has "  a branch named merge isn't a merge" "$out" "fake gh: not faked: pr view merge"
out=$(keep "$(JSW_LANDING= ghrun own pr merge 7)")
has "  an empty JSW_LANDING is none" "$out" "rc=5"

# --- 10. one quote rule ------------------------------------------------------------------
echo "10. one quote rule, in the reader: a matching pair of surrounding quotes is taken off, for every key"
mkproj "$LAB/quoted" acme
{ for k in $KEYS; do
    case $k in *_EMAIL) printf "%s = 'dummy-own-%s'\n" "$k" "$k" ;; *) printf '%s = "dummy-own-%s"\n' "$k" "$k" ;; esac
  done; printf 'WORKTREES_DIR = "%s"\n' "$LAB/wts"; } | local_env "$LAB/quoted"
is "  a double-quoted token" "$(src "$LAB/quoted" jst_cred JIRA_EXECUTOR_TOKEN)" dummy-own-JIRA_EXECUTOR_TOKEN
is "  a single-quoted email" "$(src "$LAB/quoted" jst_cred JIRA_EXECUTOR_EMAIL)" dummy-own-JIRA_EXECUTOR_EMAIL
is "  a plain key too" "$(src "$LAB/quoted" jst_cfg WORKTREES_DIR)" "$LAB/wts"
is "  gh.sh passes the PAT without them" "$(keep "$(ghwho "$LAB/quoted")")" own
mkproj "$LAB/oddquotes" acme
printf '%s\n' 'A = "x'"'" "B = 'y\"" 'C = "z' 'D = ""' "E = '\"w\"'" | local_env "$LAB/oddquotes"
is "  a mixed pair is kept" "$(src "$LAB/oddquotes" jst_cfg_raw A)" "\"x'"
is "  …and so is a lone quote" "$(src "$LAB/oddquotes" jst_cfg_raw C)" '"z'
is "  an empty pair is no value" "$(src "$LAB/oddquotes" jst_cfg_raw D; echo "rc=$?")" "rc=1"
is "  one pair only" "$(src "$LAB/oddquotes" jst_cfg_raw E)" '"w"'
for f in "$P/gh.sh" "$P/statuscheck.sh" "$W/gh.ps1" "$W/statuscheck.ps1"; do
  if grep -nE "#\\\\[\"']|%\\\\[\"']|Trim\('[\"']'\)|Trim\(\"'\"\)|\[-1\] -eq '\"'" "$f" | grep -q .; then
    no "  ${f#"$ROOT"/} strips quotes itself"
  else ok "  ${f#"$ROOT"/} strips no quotes of its own"; fi
done

# --- 11. a credential key in the team file is refused ------------------------------------------
echo "11. a credential key in the committed team file is refused, with a remedy"
mkproj "$LAB/teamfile" acme
group own | local_env "$LAB/teamfile"
printf 'GITHUB_PAT_TOKEN = dummy-team-GITHUB_PAT_TOKEN\n' >> "$LAB/teamfile/.jst/jira-sdlc-tools.env"
out=$(keep "$( (cd "$LAB/teamfile" && bash "$P/gh.sh" api user --jq .login; echo "rc=$?") 2>&1 )")
has "  gh.sh refuses, naming the key" "$out" "the committed team file .jst/jira-sdlc-tools.env sets credential key(s) (GITHUB_PAT_TOKEN) — refused"
has "  …with the remedy (move it, rotate it)" "$out" "rotate any token that was committed"
has "  …exit 4, gh never runs" "$out" "rc=4"
out=$(keep "$( (cd "$LAB/teamfile" && bash "$P/jira.sh" --role executor whoami; echo "rc=$?") 2>&1 )")
has "  jira.sh refuses too, though the local env holds all seven" "$out" "the committed team file"
has "  …exit 1" "$out" "rc=1"
has "  the credentials row FAILs" "$(keep "$(credrow "$LAB/teamfile")")" "| credentials | FAIL | the committed team file"
contract_run statuscheck credentials-team-file scc "$LAB/teamfile"
printf 'JST_CREDENTIALS = acme\nJIRA_EXECUTOR_TOKEN = x\n' > "$LAB/teamfile/.jst/jira-sdlc-tools.env"
rm -f "$LAB/teamfile/.jst/jira-sdlc-tools.local.env"
has "  with a profile named too: refused, not skipped" "$(keep "$(ghwho "$LAB/teamfile")")" "sets credential key(s) (JIRA_EXECUTOR_TOKEN)"
printf 'JST_CREDENTIALS = acme\nGITHUB_PAT_TOKEN =\n' > "$LAB/teamfile/.jst/jira-sdlc-tools.env"
is "  an empty key there is no key" "$(ghwho "$LAB/teamfile")" acme-profile

# --- 12. a project made from the template runs on its profile ----------------------------------
echo "12. the local env template: credential keys commented out, so a project made from it uses its profile"
TPL="$ROOT/plugins/jira-sdlc/skills/_shared/templates/jira-sdlc-tools.local.env.example"
is "  the two copies are identical" "$(cmp -s "$TPL" "$ROOT/.jst/jira-sdlc-tools.local.env.example"; echo $?)" 0
mkproj "$LAB/fromtpl" acme
printf 'JST_CREDENTIALS = acme\n' >> "$LAB/fromtpl/.jst/jira-sdlc-tools.env"
local_env "$LAB/fromtpl" < "$TPL"
is "  the template sets no key of the group" "$(src "$LAB/fromtpl" jst_cred_kind)" profile
is "  source is the named profile" "$(source_of "$LAB/fromtpl")" profile
is "  gh.sh runs on the profile's PAT" "$(keep "$(ghwho "$LAB/fromtpl")")" acme-profile
has "  the credentials row names it" "$(keep "$(credrow "$LAB/fromtpl")")" "| credentials | OK | profile acme"
sed -E 's/^# (GITHUB_PAT_TOKEN|JIRA_[A-Z]+_(EMAIL|TOKEN))=/\1=/' "$TPL" | local_env "$LAB/fromtpl"
is "  all seven uncommented: the project is the source" "$(source_of "$LAB/fromtpl")" project

# --- no value is ever printed ------------------------------------------------------------
echo "no output above holds a credential value"
if grep -qE 'dummy-(own|acme|dflt|other|team)-(JIRA|GITHUB)_[A-Z_]*TOKEN' "$ALL_OUT"; then
  no "  a token value was printed: $(grep -oE 'dummy-[a-z]+-[A-Z_]*TOKEN' "$ALL_OUT" | sort -u | tr '\n' ' ')"
else
  ok "  no token value in any captured output"
fi

if [ -n "$PORTS" ]; then
  if command -v pwsh >/dev/null 2>&1; then
    echo "ports: win/ against posix/"
    printf 'GITHUB_PAT_TOKEN = dummy-team-GITHUB_PAT_TOKEN\n' >> "$LAB/teamfile/.jst/jira-sdlc-tools.env"
    for d in own named plain partial foreign members loose quoted teamfile fromtpl; do
      a=$( (cd "$LAB/$d" && bash "$P/gh.sh" api user --jq .login 2>&1; echo "rc=$?") )
      b=$( (cd "$LAB/$d" && pwsh -NoProfile -File "$W/gh.ps1" api user --jq .login 2>&1; echo "rc=$?") )
      is "  gh: $d" "$b" "$a"
      a=$( (cd "$LAB/$d" && bash "$P/statuscheck.sh" --role executor 2>/dev/null) | grep -E '^\| (env_local|env_local_ignored|credentials|base_branch|production_branch) \|')
      b=$( (cd "$LAB/$d" && STATUSCHECK_FORCE_OS=linux pwsh -NoProfile -File "$W/statuscheck.ps1" --role executor 2>/dev/null) | grep -E '^\| (env_local|env_local_ignored|credentials|base_branch|production_branch) \|')
      is "  statuscheck rows: $d" "$b" "$a"
    done
    for args in "pr merge 7 -R acme/app --merge" "pr -R acme/app merge 7" "pr view merge"; do
      # shellcheck disable=SC2086  # each case is several gh arguments
      a=$( (cd "$LAB/own" && env -u JSW_LANDING bash "$P/gh.sh" $args 2>&1; echo "rc=$?") )
      # shellcheck disable=SC2086
      b=$( (cd "$LAB/own" && env -u JSW_LANDING pwsh -NoProfile -File "$W/gh.ps1" $args 2>&1; echo "rc=$?") )
      is "  gh: $args, no JSW_LANDING" "$b" "$a"
    done
    a=$( (cd "$LAB/own" && JSW_LANDING=12 bash "$P/gh.sh" pr merge 7 2>&1; echo "rc=$?") )
    b=$( (cd "$LAB/own" && JSW_LANDING=12 pwsh -NoProfile -File "$W/gh.ps1" pr merge 7 2>&1; echo "rc=$?") )
    is "  gh: pr merge with JSW_LANDING" "$b" "$a"
    a=$( (cd "$LAB/own" && env -u JSW_LANDING pwsh -NoProfile -Command ". '$W/gh.ps1'; Invoke-JstGh pr merge 7 2>&1; \"rc=\$LASTEXITCODE\"" 2>&1) )
    has "  Invoke-JstGh refuses pr merge too" "$a" "rc=5"
    # ensure_local_env.ps1's profile branch: a worktree of a profile project.
    printf 'WORKTREES_DIR=%s\nJST_CREDENTIALS = acme\nGITHUB_PAT_TOKEN =\n' "$LAB/wts" | local_env "$LAB/named"
    git -C "$LAB/named" worktree add -q "$LAB/wts/ps" -b feature/XX-9-a
    out=$( (cd "$LAB/wts/ps" && pwsh -NoProfile -File "$W/ensure_local_env.ps1") 2>&1 )
    has "  ensure_local_env.ps1 copies without the group" "$out" "without the credential group"
    is "  …so the copy holds no key of it" "$(grep -cE "^[[:space:]]*($(echo $KEYS | tr ' ' '|'))[[:space:]]*=" "$LAB/wts/ps/.jst/jira-sdlc-tools.local.env")" 0
    rm -f "$LAB/named/.jst/jira-sdlc-tools.local.env"
    git -C "$LAB/named" worktree add -q "$LAB/wts/ps2" -b feature/XX-10-a
    out=$( (cd "$LAB/wts/ps2" && pwsh -NoProfile -File "$W/ensure_local_env.ps1"; echo "rc=$?") 2>&1 )
    has "  ensure_local_env.ps1: no main local env is no error with a profile" "$out" "none needed"
    has "  …exit 0" "$out" "rc=0"
    out=$( (cd "$LAB/partial" && pwsh -NoProfile -File "$W/jira.ps1" --role executor whoami) 2>&1 )
    has "  jira.ps1 refuses a partial set" "$out" "sets part of the credential group"
    out=$( (cd "$LAB/named" && pwsh -NoProfile -File "$W/get_assignee_email.ps1") 2>&1 )
    is "  get_assignee_email.ps1 reads the profile" "$out" "dummy-acme-JIRA_EXECUTOR_EMAIL"
  else
    echo "ports: skipped — pwsh is not installed"
  fi
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
