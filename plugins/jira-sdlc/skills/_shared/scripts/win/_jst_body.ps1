# _jst_body.ps1 — is a body file an older run's? Dot-sourced by jira.ps1 and gh.ps1, never run.
# posix/_jst_body.sh is its twin and carries the full rationale; keep the two in step.
#
# Get-JstOldBody <file> — the reason, when a Claude Code conversation is asking (CLAUDE_CODE_SESSION_ID), the file has
# one of the skills' old fixed names (<KEY>-report.md, -pr-body.md, -fix-summary.md) straight in the temp folder, and
# it was last written before the conversation's transcript began. '' otherwise: the file may be posted.
function Get-JstOldBody {
    param([string]$File)
    $id = [string]$env:CLAUDE_CODE_SESSION_ID
    if ($id -cnotmatch '^[A-Za-z0-9-]+$') { return '' }
    if (-not $File -or -not (Test-Path -LiteralPath $File -PathType Leaf)) { return '' }
    $item = Get-Item -LiteralPath $File -Force
    if ($item.Name -cnotmatch '^[A-Za-z][A-Za-z0-9_]*-[0-9]+-(report|pr-body|fix-summary)\.md$') { return '' }
    $temps = @('/tmp', [IO.Path]::GetTempPath()) | Where-Object { Test-Path -LiteralPath $_ } |
        ForEach-Object { (Get-Item -LiteralPath $_ -Force).FullName.TrimEnd('/', '\') }
    if (@($temps) -notcontains $item.DirectoryName.TrimEnd('/', '\')) { return '' }
    $base = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
    $began = ''
    foreach ($d in @(Get-ChildItem -LiteralPath (Join-Path $base 'projects') -Directory -ErrorAction SilentlyContinue)) {
        $t = Join-Path $d.FullName "$id.jsonl"
        if (-not (Test-Path -LiteralPath $t -PathType Leaf)) { continue }
        $hit = Select-String -LiteralPath $t -Pattern '"timestamp":"(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)' -List
        if ($hit) { $began = $hit.Matches[0].Groups[1].Value }
        break
    }
    if (-not $began) { return '' }
    $wrote = $item.LastWriteTimeUtc.ToString('yyyy-MM-ddTHH:mm:ss', [Globalization.CultureInfo]::InvariantCulture)
    if ([string]::CompareOrdinal($wrote, $began) -ge 0) { return '' }
    $min = [int][Math]::Floor(([DateTime]::UtcNow - $item.LastWriteTimeUtc).TotalMinutes)
    $age = if ($min -ge 120) { "$([int][Math]::Floor($min / 60)) hours" } else { "$min minutes" }
    "$File is an older run's: written ${wrote}Z ($age ago), before this conversation began (${began}Z). Nothing was posted. Write this run's text to /tmp/jira-sdlc-$id/ and post that; if the user asked for this very file, copy it there first"
}
