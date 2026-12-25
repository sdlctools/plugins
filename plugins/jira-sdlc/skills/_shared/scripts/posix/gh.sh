#!/usr/bin/env bash
# gh.sh — run gh as this project's GitHub identity, for one command only.
#
# Usage:  bash gh.sh <any gh arguments>      e.g.  bash gh.sh pr create -R o/r …
#
# Reads GITHUB_PAT_TOKEN through _jst_config.sh — from the project's own .jst/
# local env, or from the credential profile the project uses (JSW-37); the
# project root is found through jst_root, so it works from a worktree and from
# inside a member submodule — and runs gh with GH_TOKEN set for that one process. gh documents
# GH_TOKEN as taking precedence over stored credentials (`gh help environment`),
# so no `gh auth login` is needed and nothing global is written: ~/.config/gh,
# the keyring and the developer's own gh session stay exactly as they were, and
# two projects with different PATs can run side by side without racing
# (JST-331 — the JST-146 per-request pattern, applied to gh).
#
# Pass-through contract: gh's arguments, stdout, stderr and exit code are gh's
# own. The wrapper adds three errors of its own, all on stderr as "jst-gh: …":
#   127 — gh (GitHub CLI) is not installed
#   4   — no GITHUB_PAT_TOKEN: unset, or the credentials can't be resolved (a
#         partial set, a missing or open profile, an owner mismatch) — gh's own
#         "authentication required" code.
#         Never a fall back to gh's stored session: that is whichever account
#         logged in last, possibly for another project.
#   5   — `pr merge` without JSW_LANDING (JSW-44): merges go through the web
#         app's landing queue, which sets JSW_LANDING=<landing id> for its own
#         merge only. A skill run, a session or a script that merges a PR by
#         itself is refused before gh runs, so it can't skip the reviewer's
#         approval, the CI and the merge-by-policy setting the app checks.
#         The threat model is mistakes, not a hostile caller: anyone can set
#         the variable, and `gh api` can still reach the merge endpoint. A PR
#         merged on GitHub by hand is detected by the app instead ("merged
#         outside the app").
#         Also 5: a `pr` command whose --body-file is an older run's report or
#         PR body (_jst_body.sh, which says how it tells).
#
# PowerShell twin: ../win/gh.ps1 (contract pair — same args/output/exit codes;
# edit one, edit the other). Docs:
# https://sdlctools.github.io/plugins/docs/gh-pat-session-login
#
# contract: gh (contracts/gh.txt): read by jira-sdlc-web core/landing.py (_ci_rows, _checks, _view, base_tips), core/merge_policy.py (ci_refusal).
# contract: gh-merge (contracts/gh-merge.txt): pr merge: run by repos.sh merge (machine/merge.sh), never parsed by the app (JSW-92).
# A change to a contract's output is a change to both members (this plugin and jira-sdlc-web), made in one issue, with its file.

set -u
. "$(dirname "${BASH_SOURCE[0]}")/_jst_root.sh"
. "$(dirname "${BASH_SOURCE[0]}")/_jst_config.sh"
. "$(dirname "${BASH_SOURCE[0]}")/_jst_body.sh"

# is_pr_merge <gh arguments> — `pr merge`: the subcommand after `pr`, past the
# repo flag `pr` takes before it (`gh pr -R o/r merge 5`).
is_pr_merge() {
  [ "${1:-}" = pr ] || return 1
  shift
  while [ $# -gt 0 ]; do
    case $1 in
      -R|--repo) [ $# -ge 2 ] || return 1; shift 2 ;;
      -R*|--repo=*) shift ;;
      merge) return 0 ;;
      *) return 1 ;;
    esac
  done
  return 1
}
if is_pr_merge "$@" && [ -z "${JSW_LANDING:-}" ]; then
  printf '%s\n' "jst-gh: gh pr merge refused: merges go through the app (jsw merge), whose landing queue runs it with JSW_LANDING set" >&2
  exit 5
fi

# A `pr` command's body file (pr review, comment, create, edit; repos.sh's PRs come through here too): never an older
# run's text (_jst_body.sh).
if [ "${1:-}" = pr ]; then
  prev=""
  for a in "$@"; do
    f=""
    case "$a" in --body-file=*) f=${a#--body-file=} ;; esac
    case "$prev" in --body-file|-F) f=$a ;; esac
    if [ -n "$f" ] && jst_old_body "$f"; then printf '%s\n' "jst-gh: $JST_OLD_BODY" >&2; exit 5; fi
    prev=$a
  done
fi

command -v gh >/dev/null 2>&1 || {
  printf '%s\n' "jst-gh: gh (GitHub CLI) is not installed — https://cli.github.com" >&2; exit 127; }

# One key, from the group's one source (never sourced: the files hold every
# role's secrets); _jst_config.sh has already taken off a pair of quotes.
jst_config_init
if ! jst_cred_resolve; then
  printf '%s\n' "jst-gh: $JST_CRED_ERR — $JST_CRED_FIX (gh runs only with this project's PAT, never gh's stored login)" >&2
  exit 4
fi
tok=$(jst_cred GITHUB_PAT_TOKEN || true)
if [ -z "$tok" ]; then
  printf '%s\n' "jst-gh: GITHUB_PAT_TOKEN is unset in $JST_CRED_WHERE — gh runs only with this project's PAT, never gh's stored login" >&2
  exit 4
fi

GH_TOKEN=$tok exec gh "$@"
