# gh.ps1 — Windows (PowerShell 5.1+) twin of gh.sh: run gh as this project's
# GitHub identity, for one command only.
#
# Usage:  pwsh -NoProfile -File gh.ps1 <any gh arguments>
#
# Contract pair with ../posix/gh.sh: same arguments, same stdout, same exit
# codes, same "jst-gh: …" stderr. Edit one port, edit the other (AGENTS.md).
# gh.sh carries the full rationale (JST-331): GITHUB_PAT_TOKEN, read through
# _jst_config.ps1 (the project's own .jst/, or its credential profile: JSW-37),
# becomes GH_TOKEN for that one gh process, so nothing global is written and
# gh's stored login is never a fallback.
#   127 — gh is not installed · 4 — no GITHUB_PAT_TOKEN (unset, or the
#   credentials can't be resolved) · 5 — `pr merge` without JSW_LANDING
#   (JSW-44: merges go through the web app's landing queue, which sets it for
#   its own merge only; the threat model is mistakes, not a hostile caller, so
#   gh.sh says why in full), or a `pr` command whose --body-file is an older
#   run's (_jst_body.ps1) · else gh's own.
#
# Two ways in:
#   run it      — the skills, and anything that wants a child process
#   dot-source  — `. (Join-Path $PSScriptRoot 'gh.ps1')` defines Invoke-JstGh,
#                 which statuscheck.ps1 calls in place of `& gh`.
#                 It runs gh in-process (no extra pwsh start-up per call, and no
#                 second decode/re-encode of gh's output), so the caller's own
#                 `2> $file` / `2>$null` redirections apply to gh as usual.
#                 Docs: https://sdlctools.github.io/plugins/docs/gh-pat-session-login

. (Join-Path $PSScriptRoot '_jst_root.ps1')

. (Join-Path $PSScriptRoot '_jst_config.ps1')
. (Join-Path $PSScriptRoot '_jst_body.ps1')

# Get-JstGhToken — GITHUB_PAT_TOKEN from the group's one source (parsed, never
# sourced; _jst_config.ps1 has already taken off a pair of quotes); '' when
# unset or unresolved.
function Get-JstGhToken {
    if (-not $script:JstCfgDir) { Initialize-JstConfig }   # dot-sourced: the caller's project
    $val = Get-JstCred 'GITHUB_PAT_TOKEN'
    if (-not $val) { return '' }
    $val
}

# Test-JstGhMergeRefused <gh arguments> — `pr merge` (past the repo flag `pr`
# takes before it: `gh pr -R o/r merge 5`) with no JSW_LANDING set.
function Test-JstGhMergeRefused {
    param([string[]]$GhArgs)
    if ($env:JSW_LANDING) { return $false }
    if ($GhArgs.Count -lt 1 -or $GhArgs[0] -cne 'pr') { return $false }
    $i = 1
    while ($i -lt $GhArgs.Count) {
        $a = $GhArgs[$i]
        if ($a -ceq '-R' -or $a -ceq '--repo') {
            if ($i + 1 -ge $GhArgs.Count) { return $false }
            $i += 2
        } elseif ($a.StartsWith('-R') -or $a.StartsWith('--repo=')) {
            $i += 1
        } else {
            return ($a -ceq 'merge')
        }
    }
    $false
}

# Invoke-JstGh <gh arguments> — gh with this project's PAT, in-process; sets
# $LASTEXITCODE like a native call. GH_TOKEN is restored afterwards, so it
# never outlives the one command.
function Invoke-JstGh {
    # A function, unlike a native command, receives an unquoted `a,b,c` as an
    # array, and splatting it would hand gh three arguments: `--json
    # number,state,url` then fails with "unknown arguments". Join each array
    # back into the one comma-separated argument `& gh` would have passed.
    $ghArgs = @(foreach ($a in $args) { if ($a -is [array]) { $a -join ',' } else { $a } })
    $tok = ''
    if ((-not (Test-JstGhMergeRefused $ghArgs)) -and (Get-Command gh -CommandType Application -ErrorAction SilentlyContinue)) {
        $tok = Get-JstGhToken
    }
    if (-not $tok) {
        # Refused, not installed, or no token: the run-mode path below prints the
        # message as a native process would, so it lands wherever the caller
        # redirected stderr, and sets the exit code — one source for the text.
        & (Get-Process -Id $PID).Path -NoProfile -NonInteractive -File (Join-Path $PSScriptRoot 'gh.ps1') @ghArgs
        return
    }
    $prev = $env:GH_TOKEN
    try {
        $env:GH_TOKEN = $tok
        & gh @ghArgs
    } finally {
        $env:GH_TOKEN = $prev
    }
}

if ($MyInvocation.InvocationName -eq '.') { return }   # dot-sourced: functions only

if (Test-JstGhMergeRefused @(foreach ($a in $args) { "$a" })) {
    [Console]::Error.WriteLine('jst-gh: gh pr merge refused: merges go through the app (jsw merge), whose landing queue runs it with JSW_LANDING set')
    exit 5
}

# A `pr` command's body file: never an older run's text (_jst_body.ps1). Run mode only: Invoke-JstGh posts nothing.
if ($args.Count -gt 0 -and "$($args[0])" -ceq 'pr') {
    for ($i = 1; $i -lt $args.Count; $i++) {
        $f = ''
        if ("$($args[$i])" -cin @('--body-file', '-F')) { if ($i + 1 -lt $args.Count) { $f = "$($args[$i + 1])" } }
        elseif ("$($args[$i])".StartsWith('--body-file=')) { $f = "$($args[$i])".Substring(12) }
        if (-not $f) { continue }
        $old = Get-JstOldBody $f
        if ($old) { [Console]::Error.WriteLine("jst-gh: $old"); exit 5 }
    }
}

if (-not (Get-Command gh -CommandType Application -ErrorAction SilentlyContinue)) {
    [Console]::Error.WriteLine('jst-gh: gh (GitHub CLI) is not installed — https://cli.github.com')
    exit 127
}
$token = Get-JstGhToken
if (-not $script:JstCred.Source) {
    [Console]::Error.WriteLine("jst-gh: $($script:JstCred.Err) — $($script:JstCred.Fix) (gh runs only with this project's PAT, never gh's stored login)")
    exit 4
}
if (-not $token) {
    [Console]::Error.WriteLine("jst-gh: GITHUB_PAT_TOKEN is unset in $($script:JstCred.Where) — gh runs only with this project's PAT, never gh's stored login")
    exit 4
}
$env:GH_TOKEN = $token   # this process only: run mode is always its own pwsh
& gh @args
exit $LASTEXITCODE
