# machine/facts.jq — the story machine's named facts (JSW-103, stories-spec.md §5): what machine/collect.sh read,
# turned into the facts the rules (machine/rules/*.json) decide on. A jq module (`include "facts"`), read by
# machine/answer.jq. Nothing here decides: the order of the rules, the states, the actions and who are the rules',
# evaluated by machine/eval.jq.
# contract: machine-rules (contracts/machine-rules.txt): the facts' names, computed here.
#
# A scope, for eval.jq: {facts, text, params, layers?, items?}
#   facts   three-valued: true, false, or null (unknown): null only when the read the fact depends on was incomplete,
#           never false for that reason.
#   text    the reasons, built from the facts (presentation, not decision): a rule names one.
#   params  the values the answer copies (rows, moves, branch, behind, a stop's code…).
#
#   unit_named($F; $C; $k; $kind; $done; $summary)   layer 1: one key's PR set across the repos (a single issue, a
#                                                    feature, a story's own branch), its repos as items (the stops).
#   story_named($F; $C; $S; $si; $features; $own)     layer 2: the story, its features as items, over their layer-1
#                                                    answers ($features, $own: unit records, machine/answer.jq).
# $F is collect's document with each lander chain checked (machine_input), $C its context (machine_context).

# --- small helpers ---------------------------------------------------------------------------------------
def andjoin: if length == 0 then "" elif length == 1 then .[0] else (.[:-1] | join(", ")) + " and " + .[-1] end;
def short: if . == null then "-" else .[0:12] end;
def num: (split("-") | .[1] | tonumber? // 0);
def rlabel($r): (if $r.role == "root" then ($r.slug | split("/") | last) else $r.repo end);
def prlabel($r; $p): "\(rlabel($r))#\($p.number)";
def kindof: if (.summary | startswith("Refresh: ")) then "refresh"
            elif (.summary | test("^Fixes: round [0-9]+")) then "fixes" else "feature" end;
# a fact whose read was incomplete is unknown (null), never false
def known($ok; $v): if $ok then $v else null end;

# A record counts only when its context and version are known, its state agrees with its text and the bot
# posted it (§10); anything else is invalid (stopped code=record-invalid).
# A lander commit's moves are the merge commits of its key's PRs in each member (or, merging the base in, the base's
# own pointer): collect read its shape (machine/land.sh land_shape), this checks the pointers against the PRs.
def lander_moves_ok($F; $c):
  ($c.key // "") != ""
  and ([($c.moves // {}) | to_entries[] | .key as $m | .value as $s
        | ((($c.base // []) | index($m)) != null)
          or ([$F.repos[] | select(.repo == $m and .ok) | . as $r | .prs[]
               # invariant 3: merged into that member's base for the set (the story's branch for a feature's landing,
               # a hotfix's landing into the root's production the member's own production (JSW-149), else the
               # member's own base), and still on it: the same rule as land --check's
               | select(.state == "MERGED" and .merge_oid == $s and .key == $c.key and (.cross | not)
                        and (if (($c.want // "-") | test("^(feature|hotfix)/")) then .base == $c.want
                             elif ($c.want // "-") == ($F.config.production // "") then .base == $r.own_prod
                             else .base == $r.own_base end)
                        and .reach == "yes")] | length > 0)] | all);
# A PR whose head is a chain of lander commits is covered by the review of the commit under them (invariant 4), or
# needs none when that commit is on its base already (no work of the root's own).
def record_of($r; $rev):   # a jsw/review status, by the validity rules (§10): success, failure or invalid
  if ($rev.creator == $r.viewer and $r.viewer != "")
     and ($rev.description | test("^v1 (approved|changes requested) · reviewer · run (app:[0-9]+|session:[0-9a-f-]{36})( · kept over a clean refresh of [0-9a-f]{12})?$"))
     and (($rev.state == "success" and ($rev.description | startswith("v1 approved")))
          or ($rev.state == "failure" and ($rev.description | startswith("v1 changes requested"))))
  then (if $rev.state == "success" then "success" else "failure" end)
  else "invalid" end;
def review_of($r; $p):   # contract: record-review (contracts/record-review.txt): its shape, read here
  # A record on the head itself is the newest verdict on that code: it wins over the review under the lander chain
  # (JSW-88 review, finding 2: changes requested on a landing PR's head was ignored).
  if $p.lander != null and $p.head_review != null then record_of($r; $p.head_review)
  elif $p.lander != null and ($p.lander_ok | not) then "invalid"
  elif $p.lander != null and $p.lander.base then "success"
  # a verdict carried over a verified clean refresh, not re-posted on it yet: the verdict it carries (collect, JSW-89)
  elif $p.review == null and $p.carry != null then record_of($r; $p.carry)
  elif $p.review == null then "none"
  else record_of($r; $p.review) end;
# contract: record-qa (contracts/record-qa.txt): its shape and validity, read here (JSW-90)
def qa_valid($r; $s):
  ($s.creator == $r.viewer and $r.viewer != "")
  and ($s.description | test("^v1 (passed|failed|incomplete) · round [0-9]+ · (run (app:[0-9]+|session:[0-9a-f-]{36})( · kept over a clean refresh of [0-9a-f]{12})?|override by the user: .+)$"))
  and (($s.state == "success" and ($s.description | startswith("v1 passed")))
       or ($s.state == "failure" and ($s.description | startswith("v1 failed")))
       or ($s.state == "error" and ($s.description | startswith("v1 incomplete"))));
# A story head's QA: success, failure or error (its record's), none, invalid (a look-alike), or unknown (a kept record
# whose refresh can't be checked). A record kept over a clean refresh counts only while that refresh verifies (collect's
# story_qa_kept), else QA is due again (none); under keep-if-clean, a head with none that is a verified clean refresh
# carries its first parent's (story_qa_carry: a re-post not made yet).
def qa_of($F; $r):
  if $r.story_qa == null then
    (if $r.story_qa_carry != null and ($F.config.qa_on_refresh // "keep-if-clean") == "keep-if-clean" and qa_valid($r; $r.story_qa_carry)
     then $r.story_qa_carry.state else "none" end)
  elif qa_valid($r; $r.story_qa) | not then "invalid"
  elif $r.story_qa_kept != null then
    (if $r.story_qa_kept.ok == true then $r.story_qa.state elif $r.story_qa_kept.ok == false then "none" else "unknown" end)
  else $r.story_qa.state end;
def qa_round($r): (($r.story_qa // $r.story_qa_carry // {}).description // "" | capture("· round (?<n>[0-9]+) ·") | .n | tonumber) // 0;
# Reads after writes: a jsw/qa this machine posted on the head (the ledger) that the read doesn't show yet is stale.
def qa_stale($F; $r):
  (($r.story_qa.created // "") | .[0:19]) as $seen
  | [($F.posted // [])[] | select(.context == "jsw/qa" and .sha == ($r.story_qa_at // "") and (.created | .[0:19]) > $seen)] | first;
# The story's findings (stories-spec §9): comments on the story whose first line starts `Finding: `, open until one
# starting `Finding dismissed: <its id>` dismisses it (the user's), or one starting `Findings taken: <ids> · into <KEY>`
# takes it into a fixes feature (the user's confirm-fixes). contract: story-findings (contracts/story-findings.txt)
def findings_of($F):
  ([$F.comments.items[] | .first | select(test("^Finding dismissed: [0-9]+")) | capture("^Finding dismissed: (?<id>[0-9]+)") | .id]) as $dismissed
  | ([$F.comments.items[] | .first | select(test("^Findings taken: [0-9]+(,[0-9]+)* · into ")) | capture("^Findings taken: (?<ids>[0-9,]+)") | .ids | split(",")[]]) as $taken
  | [$F.comments.items[] | select((.first | startswith("Finding: ")) and (.id as $i | ($dismissed + $taken) | index($i)) == null) | {id, first}];

# collect's document, each lander chain checked against the PRs (lander_ok)
def machine_input:
  . as $F0 | .repos |= map(.prs |= map(if .lander != null
    then . + {lander_ok: ([.lander.chain[] | lander_moves_ok($F0; .)] | all)} else . end));

# what every scope shares: the issues by key, the story's branch, whether the read is complete
def machine_context:
  . as $F
  | ([$F.repos[] | select(.role == "root")] | first) as $ROOT
  | {I: ($F.jira.issues | map({(.key): .}) | add // {}),
     SB: ($ROOT.story_branch // null),
     MEMBERS: ([$F.repos[] | select(.role == "member")] | length > 0),
     UNKNOWN: (if $F.jira.ok | not then $F.jira.reason
               elif $F.local.ok == false then $F.local.reason   # only a missing key reads as ok: `false // true` is true in jq
               elif ($F.story != null and ($F.comments.ok | not)) then $F.comments.reason
               else ([$F.repos[] | select(.ok | not) | .reason] | first) end)};

def topo($keys; $edges):
  {left: $keys, out: []}
  | until((.left | length) == 0;
      . as $s
      | ([$s.left[] | . as $k | select([$edges[] | select(.[1] == $k and (.[0] as $b | $s.left | index($b)) != null)] | length == 0)]
         | sort_by(num)) as $free
      | if ($free | length) == 0 then .out += [.left | sort_by(num) | .[] | {key: ., cycle: true}] | .left = []
        else .out += [{key: $free[0], cycle: false}] | .left -= [$free[0]] end)
  | .out;

# --- layer 1: one key's PR set across the repos --------------------------------------------------------------
def unit_named($F; $C; $k; $kind; $done; $summary):
  ($C.UNKNOWN == null) as $READ
  # The base a key's PRs target in repo $r: the story's own branch → that repo's base; a feature → the
  # story's branch; a single issue → the repo's base for it (collect chose it).
  | def expected($r):
      if $F.story != null and $k == $F.story then $r.own_base
      elif $F.story != null then ($C.SB // $r.base) else $r.base end;
    def view($r):
      expected($r) as $exp
      | [$r.prs[] | select(.key == $k and (.cross | not))] as $p
      | {r: $r, exp: $exp,
         open: [$p[] | select(.state == "OPEN")],
         merged: ([$p[] | select(.state == "MERGED")] | sort_by(.number) | reverse),
         closed: ([$p[] | select(.state == "CLOSED")] | sort_by(.number) | reverse),
         branch: ([$r.branches[] | select(.key == $k)] | first)}
      | .eff = (.open[0] // .merged[0] // .closed[0])
      | .has_branch = (.branch != null and .branch.tip != null)
      | .part = (((.open + .merged + .closed) | length) > 0 or (.has_branch and ((.branch.ahead // 0) > 0)));
    # Reads after writes (§10): a status this machine posted on a head (the ledger, $F.posted) that the read doesn't
    # show yet — none, or an older one — is a stale read: unknown, read again, never acted on. Compared to the second
    # (GitHub's REST and GraphQL answers write the same instant; a finer one must never make an equal status stale).
    def stale($p):
      ((($p.head_review // $p.review).created // "") | .[0:19]) as $seen
      | [($F.posted // [])[] | select(.sha == $p.last_oid and .context == "jsw/review" and (.created | .[0:19]) > $seen)] | first;
    def vunknown:
      .r as $r
      | ([.open[] | select(.head_oid != .last_oid) | "\(prlabel($r; .))'s head isn't its last commit yet (GitHub is still updating it): read again"]
         + [.open[] | . as $p | stale($p) | select(. != null)
            | "\(prlabel($r; $p)): the jsw/review status posted at \(.created) isn't visible yet (GitHub answered an older one): read again"]
         + [.merged[] | select(.reach == "unknown") | "\(prlabel($r; .))'s merge commit can't be checked against origin/\(.base): read again"]
         + [.merged[] | select(.landed == "unknown") | "\(prlabel($r; .))'s merge commit can't be checked against the workspace's pointer: read again"]
         + [.merged[] | select(.staged == "unknown") | "\(prlabel($r; .))'s merge commit can't be checked against the landing branch's pointer: read again"]
         + [.open[] | select((.ci // "") | startswith("unknown")) | "CI: \(.ci | sub("^unknown "; ""))"]
         + [.open[] | select((.kept // {}).ok == null and .kept != null) | "\(prlabel($r; .)): the refresh its approval was kept over can't be checked: read again"]
         + (if .branch.merge.result == "error" then ["\(rlabel($r)): \(.branch.merge.files)"] else [] end)
         # a refresh feature's conflict is read against development (vs_dev): that read failing is unknown too, never
         # "no conflict" (JSW-89 revision 4)
         + (if $kind == "refresh" and .branch.vs_dev.result == "error" then ["\(rlabel($r)): \(.branch.vs_dev.files)"] else [] end)) | first;
    def review_read: [.open[] | select(.head_oid != .last_oid or (stale(.) != null))] | length == 0;
    # one repo's PRs, for the per-repo stops (rules/layer1.json, list stops)
    def repo_named:
      .r as $r | .exp as $exp
      | ([.merged[] | select(.reach == "no" or .reach == "gone")] | first) as $gone
      | {facts: {
           "repo.several_open":   ((.open | length) > 1),
           "repo.open_off_base":  ((.open | length) == 1 and .open[0].base != $exp),
           "repo.reopened":       ((.open | length) > 0 and ([.merged[] | select(.base == $exp)] | length) > 0),
           "repo.merged_unreachable": (if $gone != null then true elif ([.merged[] | select(.reach == "unknown")] | length) > 0 then null else false end),
           "repo.merged_off_base": ((.open | length) == 0 and (.merged | length) > 0 and ([.merged[] | select(.base == $exp)] | length) == 0),
           "repo.closed_only":    ((.open | length) == 0 and (.merged | length) == 0 and (.closed | length) > 0),
           "repo.record_invalid": known(review_read; ([.open[] | select(review_of($r; .) == "invalid")] | length) > 0)},
         params: {},
         text: {
           several_open: "\(.open | map(prlabel($r; .)) | andjoin) are all open: close all but one",
           open_off_base: (if (.open | length) > 0 then "\(prlabel($r; .open[0])) targets \(.open[0].base), but its base is \($exp)" else "" end),
           reopened: (if (.open | length) > 0 and (.merged | length) > 0 then "\(prlabel($r; .merged[0])) merged, and \(prlabel($r; .open[0])) is open from the same branch: a merged issue is final, a fix is a new issue" else "" end),
           merged_unreachable: (if $gone != null then "\(prlabel($r; $gone)) merged, but its merge commit isn't on origin/\($gone.base)\(if $gone.reach == "gone" then " (the branch is gone)" else "" end)" else "" end),
           merged_off_base: (if (.merged | length) > 0 then "\(prlabel($r; .merged[0])) merged into \(.merged[0].base), but its base is \($exp)" else "" end),
           closed_only: (if (.closed | length) > 0 then "\(prlabel($r; .closed[0])) was closed without merging" else "" end),
           record_invalid: (if (.open | length) > 0 then "the jsw/review status on \(prlabel($r; .open[0])) isn't one this machine posted" else "" end)}};

  [$F.repos[] | select(.ok) | view(.)] as $V0
  # Refresh, members first (stories-spec §7, §13): each member's branch is merged with what its parent's workspace
  # records for it (collect's dry run), then the root's pointer is set to the member's refreshed head. So a root
  # conflict in member pointers alone, each member's own merge clean, is the pointer recipe's, not a conflict.
  | ([$V0[] | select(.r.role == "member") | .r.repo]) as $mnames
  # ($f: .merge, against the branch's parent; .vs_dev, a refresh feature's against development)
  | def rejudge($f):
      if .r.role == "root" and ((.branch[$f].result // "") == "conflict") then
        (.branch[$f].files | split(" ") | map(select(length > 0))) as $fs
        | if ($fs | length) > 0
             and ($fs | all(. as $p | ($mnames | index($p)) != null
                  and ([$V0[] | select(.r.repo == $p and .has_branch and ((.branch[$f].result // "") == "clean" or (.branch[$f].result // "") == "behind"))] | length > 0)))
          then .branch[$f] + {result: "gitlink", recipe: ($fs | map("member-refresh:" + .) | join(" "))} else .branch[$f] end
      else (.branch[$f] // null) end;
    ($V0 | map(.res = rejudge("merge") | .vsd = rejudge("vs_dev"))) as $V
  # With members, the set is every member that takes part plus the root when it does (its own commits get their own
  # PR, which merges last: item 168). The member PRs merge first, then the lander moves the workspace's pointers
  # straight onto the root's base (landing), then the root's PR merges (merging) — one merge decision for the set.
  | ($V | map(select(.r.role == "member" and .part))) as $mparts
  | ([$V[] | select(.r.role == "root")] | first) as $RV
  | (if ($mparts | length) > 0 then $mparts + (if ($RV != null and $RV.part) then [$RV] else [] end)
     else [$V[] | select(.r.role == "root")] end) as $P
  | ([$V[] | select(.has_branch) | .branch.name] | first) as $branch
  | ([$V[] | vunknown | select(. != null)] | first) as $unk
  | ([$P[] | select(.eff.state == "OPEN")]) as $open
  | ([$P[] | select(.eff.state == "MERGED")]) as $merged
  | ([$P[] | select(.eff == null and .part)]) as $bare
  | ([$P[] | .eff | select(. != null)] | length) as $withpr
  | ([$mparts[] | select(.eff.state == "MERGED")]) as $mmerged
  # landed: every merged member PR's merge commit is in the pointer the root's base records (collect's .landed)
  | ([$mmerged[] | .eff.landed] | all(. == "yes")) as $landed
  | ([$mmerged[] | .eff.landed] | any(. == "unknown")) as $landed_unknown
  # staged: the lander has put them on the root's branch, the head of the landing PR that merges last
  | ([$mmerged[] | .eff.staged // "no"] | all(. == "yes")) as $staged
  # The workspace's checks that only the merge can turn green (JST_CI_AFTER_LAND, collect's ci_after; JSW-178): while a
  # member PR of the set is open, or a merged one's commit is still the lander's to put on the workspace's branch, the
  # workspace's PR whose every check that isn't green is declared there reads after-land: neither red nor pending. From
  # the lander's commit on (and with nothing left for it to land) they count as any other. A check not declared, one
  # whose name isn't told, and every check of a member count as they read.
  | ([$mparts[] | .eff | select(. != null)
      | select(.state == "OPEN" or (.state == "MERGED" and (.staged // "no") != "yes" and .landed != "yes"))] | length > 0) as $before_land
  | def ci_of($r; $p):
      ([($p.ci_not // {})[][]] | unique) as $open
      | if $before_land and $r.role == "root" and ($p.ci == "red" or $p.ci == "pending") and ($open | length) > 0
           and ($open - ($r.ci_after // []) | length) == 0 then "after-land" else $p.ci end;
    # one PR and its checks that aren't green, by name: "app#11 (ci.yml, lint.yml not started)"
    def cilabel($r; $p):
      ($p.ci_not // {}) as $n
      | [(if $p.ci == "red" then ($n.red // []) else ($n.running // []) end | select(length > 0) | andjoin),
         (if $p.ci == "red" then empty else ($n.unstarted // [] | select(length > 0) | "\(andjoin) not started") end),
         (if $p.ci == "red" then empty else ($n.untold // [] | select(length > 0) | "\(andjoin): GitHub can't tell yet") end)] as $said
      | prlabel($r; $p) + (if ($said | length) > 0 then " (\($said | join(", ")))" else "" end);
    ([$mmerged[] | select(.eff.landed != "yes")
      | {repo: .r.repo, slug: .r.slug, sha: .eff.merge_oid, pr: prlabel(.r; .eff), base: .eff.base}]) as $moves
  | ([$open[] | select(.r.role == "root") | prlabel(.r; .eff)]) as $rootopen
  | (if ($rootopen | length) > 0 then ", then merge \($rootopen[0]) last" else "" end) as $rootlast
  # Two landing PRs moved one pointer (P16): the other merged first, so this one's branch now conflicts with its
  # base by that pointer alone. GitHub can't merge it; the lander re-lands it (the base merged in).
  | (($rootopen | length) > 0 and (($RV.branch.merge.result // "") == "gitlink")) as $reland
  # a refresh feature is refreshed from development, so its own conflicts are against it; any other branch's are
  # against its base
  | ([$V[] | select(.has_branch and (.eff.state // "") != "MERGED")
      | {l: rlabel(.r), m: ((if $kind == "refresh" then .vsd else .res end) // {})}
      | select(.m.result == "conflict") | "\(.l): \(.m.files)"]) as $conflicts
  # what a refresh from its parent finds, in each repo whose PR hasn't merged (rules/refresh.json)
  | [$V[] | select(.has_branch and (.eff.state // "") != "MERGED")] as $live
  | ([$live[] | select(.res.result == "conflict") | "\(rlabel(.r)): \(.res.files)"]) as $rconf
  | ([$live[] | select(.res.result == "gitlink") | rlabel(.r)]) as $rptr
  | ([$live[] | select(.res.result == "conflict") | .res.sensitive // "-" | select(. != "-")] | join(" ")) as $rsens
  # A run's lease on the branch's worktree (machine/lock.sh): held, unless this command runs inside that worktree (the
  # run's own executor, R3).
  | (($F.worktrees // {})[$branch // ""] // null) as $wtpath
  | (if $wtpath != null and (($F.leases // {})[$wtpath] // null) != null and $wtpath != ($F.here // "")
     then $F.leases[$wtpath] else null end) as $held
  # the story's refresh feature still open: a refresh-kind sub-task with no PR merged in any repo
  | (if $F.story != null and $k == $F.story then
       ([$F.jira.issues[] | select(.subtask and .parent == $F.story and (kindof == "refresh")) | .key as $rk
         | select([$F.repos[] | select(.ok) | .prs[] | select(.key == $rk and .state == "MERGED")] | length == 0) | $rk] | first)
     else null end) as $ropen
  | ([$V[] | .exp] | first // "its parent") as $parent
  | ([$open[] | review_of(.r; .eff)]) as $rv
  | ([$open[] | .eff | select(.head_oid != .last_oid or (stale(.) != null))] | length == 0) as $review_read
  | ([$open[] | select((.eff.ci // "") | startswith("unknown"))] | length == 0) as $ci_read
  | ([$open[] | select(ci_of(.r; .eff) == "red") | cilabel(.r; .eff)]) as $red
  | ([$open[] | select(ci_of(.r; .eff) == "pending") | cilabel(.r; .eff)]) as $pend
  | ([$open[] | select(ci_of(.r; .eff) == "after-land")] | first
     | if . == null then "" else ([.eff.ci_not[][]] | unique) as $names
         | "; \($names | andjoin) on \(prlabel(.r; .eff)) \(if ($names | length) > 1 then "are" else "is" end) judged once the members' commits are on it" end) as $latersaid
  # behind: the base has commits the branch lacks (in any repo whose PR hasn't merged); - with no branch
  | ([$live[] | .res.result // ""] | map(select(. == "behind" or . == "conflict" or . == "gitlink")) | length > 0) as $is_behind
  # An approval the script kept over a clean refresh (collect's kept: that refresh verified on this read) holds only
  # while the refresh verifies and CI isn't red on it (stories-spec §7): else refresh-broke-gates.
  | ([$open[] | . as $v | .eff | (if .kept == null and .carry != null then . + {kept: {of: (.carry.of | .[0:12]), ok: true, why: ""}} else . end)
      | select(.kept != null and review_of($v.r; .) == "success")
      | select((.kept.ok == false) or ci_of($v.r; .) == "red")
      | {l: prlabel($v.r; .), of: .kept.of, why: (if .kept.ok == false then .kept.why else "CI is red on it" end)}]) as $broken
  | {
      key: $k,
      facts: {
        # the gate: a read is complete or unknown (stories-spec §10); two-valued itself, never null
        "read.complete":      ($READ and $unk == null),
        "issue.done":         known($F.jira.ok; $done),
        "set.no_pr":          known($READ; $withpr == 0),
        "set.has_branch":     known($READ; $branch != null),
        "set.bare":           known($READ; ($bare | length) > 0),
        "set.any_open":       known($READ; ($open | length) > 0),
        "set.any_merged":     known($READ; ($merged | length) > 0),
        "set.all_merged":     known($READ; ($merged | length) == ($P | length)),
        "set.landed":         known($READ and ($landed_unknown | not); $landed),
        "set.staged":         known($READ; $staged),
        "set.reland":         known($READ; $reland),
        "mem.any":            known($READ; ($mparts | length) > 0),
        "mem.all_merged":     known($READ; ($mmerged | length) == ($mparts | length)),
        "root.open":          known($READ; ($rootopen | length) > 0),
        "root.merged":        known($READ; (($RV.eff.state // "") == "MERGED")),
        "review.any_failure": known($READ and $review_read; ($rv | index("failure")) != null),
        # an open head with no record of its own: new commits since the verdict (a record is posted on every head at
        # once, so beside a failure this is a fix pushed), or a PR opened since
        "review.any_unrecorded": known($READ and $review_read; ($rv | index("none")) != null),
        "review.all_success": known($READ and $review_read; ($rv | all(. == "success"))),
        "ci.red":             known($READ and $ci_read; ($red | length) > 0),
        # a failed dry-run merge isn't a conflict: it is an incomplete read (vunknown, the gate), against the base, and
        # for a refresh feature against development too (vs_dev, whose conflict this is: JSW-89 revision 4)
        "conflict.any":       known($READ; ($conflicts | length) > 0),
        "review.kept_broken": known($READ and $review_read and $ci_read; ($broken | length) > 0),
        # refresh (rules/refresh.json)
        "refresh.due":        known($READ; $is_behind),
        "refresh.conflict":   known($READ; ($rconf | length) > 0),
        "refresh.pointer":    known($READ; ($rptr | length) > 0),
        "refresh.held":       known($READ; $held != null),
        "refresh.at_r3":      (($F.at // "-") == "R3"),
        "refresh.feature_open": known($F.jira.ok; $ropen != null),
        "key.feature":        ($kind == "feature" or $kind == "refresh" or $kind == "fixes"),
        "key.story":          ($kind == "story")
      },
      params: {
        branch: $branch,
        held: $held, worktree: $wtpath, refresh_files: $rconf, refresh_sensitive: $rsens,
        behind: (if $branch == null then "-" elif $is_behind then "yes" else "no" end),
        # the root's base for the set (the story's branch, the root's base, a hotfix's production): what the landing PR
        # targets, whatever each member's own branch is called (JSW-149)
        moves: $moves, land_base: (if ($mmerged | length) > 0 then ($RV.exp // $mmerged[0].eff.base) else null end),
        merged_labels: [$merged[] | prlabel(.r; .eff)],
        rows: [$F.repos[] as $r
               | if ($r.ok | not) then {repo: $r.repo, slug: $r.slug, pr: "-", state: "error", base: "-", head: "-", review: "-", ci: "-"}
                 else view($r) as $v | $v.eff as $e
                 | if $e == null then {repo: $r.repo, slug: $r.slug, pr: "-", state: "none", base: "-", head: "-", review: "-", ci: "-"}
                   else {repo: $r.repo, slug: $r.slug, pr: ($e.number | tostring), state: $e.state, base: $e.base,
                         head: ($e.head_oid | short), review: review_of($r; $e),
                         ci: (if $e.state == "OPEN" and $r.ci_declared then (ci_of($r; $e) // "-" | if startswith("unknown") then "-" else . end) else "-" end),
                         # for repos.sh merge and the checks= lines, not printed as columns: whether a gate rules on
                         # it, and the workflows that aren't green, by why
                         gate: ($e.state == "OPEN" and $r.ci_declared),
                         ci_not: (if $e.state == "OPEN" and $r.ci_declared then $e.ci_not else null end)}
                   end end]
      },
      text: {
        unknown: ($C.UNKNOWN // $unk // ""),
        ready: (if $kind == "single" then "no branch yet: cut it (the assigner, or by hand: jira-api-reference.md §12)"
                else "nothing in its way: cut its branch" end),
        no_pr: "\($branch), no PR yet",
        half_merged_root: "\(prlabel($RV.r; $RV.eff)) merged before its members' pointers landed: no landing PR is left to carry them; the user decides: land them through a new landing PR (a branch off the base with each pointer at its PR's merge commit), so its checks run before they reach the base",
        landing: ("every member PR merged (\($mparts | map(rlabel(.r)) | andjoin)): "
                  + (if $reland and $staged then "another landing moved a pointer of \($rootopen[0]) on its base: the lander re-lands it (repos.sh land \($k))"
                     elif $staged then "the pointers are on the root's branch, its landing PR to open (repos.sh land \($k))"
                     else "the workspace's pointers to land (repos.sh land \($k))\($rootlast)" end)),
        commits_no_pr: "\($bare | map(rlabel(.r)) | andjoin) has commits and no PR, while \(([$P[] | select(.eff != null) | prlabel(.r; .eff)]) | andjoin) has one: open the missing PR (repos.sh open-prs)",
        merged: "merged, and reachable from origin/\($P[0].exp)",
        merged_changes: "\($merged | map(prlabel(.r; .eff)) | andjoin) merged; changes requested on \([$open[] | select(review_of(.r; .eff) == "failure") | prlabel(.r; .eff)] | andjoin): the executor's turn",
        # The CI a gate waits for (D13): on the landing PR, the workspace's own checks of the pair it records.
        merging: ((if ($mparts | length) > 0 and ($mmerged | length) == ($mparts | length)
                   then "\($mmerged | map(prlabel(.r; .eff)) | andjoin) merged, their pointers on \($rootopen[0]): merge it last"
                   else "\($merged | map(prlabel(.r; .eff)) | andjoin) merged: merge \([$open[] | select(.r.role == "member") | prlabel(.r; .eff)] | andjoin)"
                        + (if $C.MEMBERS and ($mparts | length) > 0 then ", then land" else "" end) + $rootlast end)
                  + $latersaid
                  + (if ($red | length) > 0 then "; CI is red on \($red | andjoin): fix it first"
                     elif ($pend | length) > 0 then "; CI pending on \($pend | andjoin): merge once it's green" else "" end)),
        half_merged_moved: "\($merged | map(prlabel(.r; .eff)) | andjoin) merged, \([$open[] | select(review_of(.r; .eff) != "success") | prlabel(.r; .eff)] | andjoin) open and its head moved since the approval",
        changes: "changes requested on \([$open[] | select(review_of(.r; .eff) == "failure") | prlabel(.r; .eff)] | andjoin): the executor's turn",
        changes_moved: "changes were requested on the set, and \([$open[] | select(review_of(.r; .eff) == "none") | prlabel(.r; .eff)] | andjoin) moved since (\([$open[] | select(review_of(.r; .eff) == "failure") | prlabel(.r; .eff)] | andjoin) still carries the verdict): review the set again",
        approved_red: "approved, but CI is red on \($red | andjoin): fix it",
        approved: ("a jsw/review success covers every head: merge "
                   + (if $C.MEMBERS and ($mparts | length) > 0
                      then "\([$open[] | select(.r.role == "member") | prlabel(.r; .eff)] | andjoin), then land\($rootlast)"
                      else "\($open | map(prlabel(.r; .eff)) | andjoin)" end)
                   + $latersaid
                   + (if ($pend | length) > 0 then "; CI pending on \($pend | andjoin): merge once it's green" else "" end)),
        in_review: "\($open | map(prlabel(.r; .eff)) | andjoin) open, no jsw/review success on \(if ($open | length) == 1 then "its head" else "their heads" end)",
        done_not_merged: "Done in Jira, nothing merged: take it out of the story, or reopen it",
        conflict: (if $kind == "refresh" then "\($summary) conflicts in \($conflicts | join("; "))"
                   else "refreshing from \($P[0].exp) conflicts in \($conflicts | join("; "))" end),
        done_early: " (Jira moved it to Done before the landing)",
        refresh_broke_gates: (if ($broken | length) > 0 then "\($broken[0].l)'s approval was kept over a clean refresh of \($broken[0].of), but \($broken[0].why): review it again" else "" end),
        r_merged: "merged: nothing to refresh",
        r_no_branch: "no branch yet: nothing to refresh",
        r_skipped: "R3 is a feature's: a single issue or a story is refreshed at gates (by hand: repos.sh refresh \($k))",
        r_held: "its worktree (\($wtpath // "-")) is leased by \($held // "-"): never refreshed under a run (it is once the lease ends)",
        r_current: "it has every commit of \($parent) already: nothing to refresh",
        r_waits: "its refresh feature \($ropen // "-") is open: development comes in through it",
        r_story_conflict: "refreshing from \($parent) conflicts in \($rconf | join("; ")): a refresh feature resolves it (Refresh: development into the story)",
        r_conflict: "refreshing from \($parent) conflicts in \($rconf | join("; ")): nothing pushed; resolve it",
        r_pointer: "only member pointers differ (\($rptr | andjoin)): merged, each pointer the commit that contains both sides, members first",
        r_clean: "merges clean with \($parent): merged and pushed, members first"
      },
      items: {repos: [$V[] | repo_named]}
    };

# --- layer 2: the story --------------------------------------------------------------------------------------
# $features: each feature's layer-1 unit record (machine/answer.jq unit), in the story's order, with its kind, cycle
# and summary, and _d its layer-1 outcome; $own: the story's own branch's.
def story_named($F; $C; $S; $si; $features; $own):
  ($C.UNKNOWN == null) as $READ
  | $C.SB as $SB
  | ($features | map(.key)) as $fkeys
  | ($features | map({(.key): .state}) | add // {}) as $st
  | ([$features[] | select(.state == "merged")] | length) as $m
  | ($features | length) as $n
  | [$F.repos[] | select(.ok and .story_branch != null)
     | . as $r | ([.branches[] | select(.key == $S)] | first) as $b
     | select($r.role == "root" or (($b.ahead // 0) > 0))] as $qrepos
  | ([$qrepos[] | qa_of($F; .)]) as $qa
  | ([$features[] | select(.kind == "fixes") | .summary | capture("^Fixes: round (?<n>[0-9]+)") | .n | tonumber] | max // 0) as $fixn
  | ([$qrepos[] | qa_round(.)] | max // 0) as $qround
  | (if $qround > $fixn then $qround else $fixn end) as $round
  # The round's QA (JSW-90): the heads it runs on (each repo's story branch tip, keyed together), its plans (each
  # feature's docs/qa/<KEY>.md on the story's branch, plus `findings` when findings were open as the round began: its
  # start, refs/jsw/qa/<STORY>, keeps them), the results its runs recorded, and the round a record names.
  | ([$qrepos[] | {repo, slug, role, sha: .story_tip, label: rlabel(.)}]) as $qheads
  | ($qheads | map("\(.repo)=\(.sha[0:12])") | join(",")) as $hkey
  | (findings_of($F)) as $open
  | ($F.qa_record // {results: [], rounds: []}) as $QR
  | ([$QR.rounds[] | select(.heads == $hkey)] | last) as $rr
  | (if $rr != null then $rr.findings else [$open[].id] end) as $snap
  | ([$F.repos[] | select(.ok) | (.qa_plans // [])[]] | unique | map(select(. as $p | $fkeys | index($p))) | sort_by(num)) as $fplans
  | ($fplans + (if ($snap | length) > 0 then ["findings"] else [] end)) as $plans
  | ([$QR.results[] | select(.heads == $hkey)] | group_by(.plan) | map(last)) as $results
  | ([$plans[] | . as $p | select([$results[] | .plan] | index($p) | not)]) as $left
  | (if ($qa | any(. == "success" or . == "failure" or . == "error")) then $qround elif $rr != null then $rr.round else $round + 1 end) as $next
  | ([$qrepos[] | qa_stale($F; .) | select(. != null)] | first) as $qstale
  | ([$qrepos[] | select(qa_of($F; .) == "unknown") | "the jsw/qa on \(rlabel(.))'s \($SB) was kept over a refresh that can't be checked (\(.story_qa_kept.why)): read again"] | first) as $qunk
  # The story's QA worktree against origin's story branch (JSW-117): a feature merged since it was cut (a fixes feature,
  # the next round's code) leaves it behind, and a QA round run there would test the old code.
  | (($F.worktree_heads // {})[$SB // ""] // null) as $wthead
  | ([$F.repos[] | select(.role == "root") | .story_tip] | first // null) as $sbtip
  | ($READ and $qstale == null and $qunk == null) as $QREAD
  # A lander commit is no foreign commit (invariant 2): collect read its shape (only member pointers moved forward,
  # a key in its subject), and each pointer is the merge commit of that key's PR (lander_moves_ok).
  | ([$F.repos[] | select(.ok) | .foreign[]? | (if type == "string" then {sha: .} else . end)
      | select(lander_moves_ok($F; .) | not) | .sha]) as $foreign
  # The story's branch against development, in each repo whose story PR hasn't merged: one that has is "behind"
  # development by that very merge (JSW-88 review, finding 3: a story with members read refresh, and never landed).
  | ([$F.repos[] | select(.ok and .story_branch != null)
      | select([.prs[] | select(.key == $S and .state == "MERGED" and (.cross | not))] | length == 0)
      | [.branches[] | select(.key == $S) | .merge.result // ""][]]
     | map(select(. == "behind" or . == "conflict" or . == "gitlink")) | length > 0) as $vsdev
  | {
      facts: {
        "read.complete":        $QREAD,
        "features.any_unknown": ([$features[] | select(.state == "unknown")] | length > 0),
        "features.none":        ($n == 0),
        "features.all_merged":  ($m == $n),
        "story.branch":         ($SB != null),
        "story.foreign":        known($QREAD; ($foreign | length) > 0),
        "story.behind":         known($QREAD; $vsdev),
        "story.worktree":       ($SB != null and $F.worktrees[$SB] != null),
        "story.worktree_behind": known($QREAD; $SB != null and $F.worktrees[$SB] != null and $wthead != null and $sbtip != null and $wthead != $sbtip),
        "issue.done":           known($F.jira.ok; $si.done),
        "own.none_merged":      (($own.merged_labels | length) == 0),
        "own.none_open":        ([$own.rows[] | select(.state == "OPEN")] | length == 0),
        "own.has_prs":          ([$own.rows[] | select(.state == "OPEN" or .state == "MERGED")] | length > 0),
        "qa.off":               ($F.config.qa == "off"),
        "qa.reported":          ($F.config.qa == "reported"),
        "qa.required":          ($F.config.qa == "required"),
        "qa.any_invalid":       known($QREAD; ($qa | index("invalid")) != null),
        "qa.all_passed":        known($QREAD; ($qa | length) > 0 and ($qa | all(. == "success"))),
        "qa.any_incomplete":    known($QREAD; ($qa | index("error")) != null),
        "qa.any_failed":        known($QREAD; ($qa | index("failure")) != null),
        "qa.rounds_spent":      ($round >= $F.config.rounds)
      },
      params: {round: $round, vsdev: $vsdev,
               qa: {heads: $qheads, key: $hkey, plans: $plans, feature_plans: $fplans, left: $left, results: $results,
                    snapshot: (if $rr != null then $rr.findings else null end), open: [$open[].id], next_round: $next,
                    states: $qa, recorded: ($qa | any(. == "success" or . == "failure" or . == "error")),
                    due: ($SB != null and $m == $n and $n > 0 and ($vsdev | not) and ($foreign | length) == 0 and $F.config.qa != "off")},
               findings: $open},
      text: {
        unknown: ($C.UNKNOWN // (if $qstale != null then "the jsw/qa status posted at \($qstale.created) isn't visible yet (GitHub answered an older one): read again" else $qunk end) // ""),
        features_unknown: ([$features[] | select(.state == "unknown") | "\(.key): \(.reason)"] | first // ""),
        planned: "no story branch yet: repos.sh advance \($S) cuts it from \($F.config.base)",
        foreign: "\($foreign[0] | short) on \($SB) is no feature's merge, lander commit or verified refresh",
        done_not_merged: "closed without landing: Done in Jira, no PR open, none merged",
        no_features: "no features yet",
        collecting: "\($m) of \($n) features merged: repos.sh story \($S) lists them",
        refresh: "every feature merged; \($F.config.base) moved since: refresh the story from it before QA (R4)",
        # what acts at R5: the Land, in every layout (JSW-91): the user's user.sh land (headless), or the app's; with
        # members the lander (repos.sh land) refreshes it too
        refresh_r5: "the story's PR\(if $C.MEMBERS then "s are" else " is" end) open and \($F.config.base) moved: its Land refreshes it first (R5: user.sh land \($S))",
        qa_invalid: "the jsw/qa status on \($SB) isn't one this machine posted",
        qa_incomplete: "QA round \($round) couldn't run every plan: decide",
        qa_rounds: "QA failed \($round) rounds (JST_STORY_QA_ROUNDS=\($F.config.rounds)): decide",
        failed: "QA round \($round) failed: confirm a fixes feature, or dismiss findings",
        qa: ("QA round \($next) in \($F.worktrees[$SB // ""] // ""): "
             + (if ($plans | length) == 0 then "no QA plan on \($SB // "its branch") and no open finding: record it incomplete (repos.sh record qa incomplete)"
                elif ($left | length) == 0 then "every plan's result is in: repos.sh record qa posts the round"
                else "plans \($left | andjoin) to run (repos.sh record qa <result> --plan <KEY>)" end)),
        qa_cut: "every feature merged and the story is current: cut its worktree for QA",
        qa_behind: "its QA worktree (\($F.worktrees[$SB // ""] // "-")) is at \(($wthead // "-")[0:12]), behind origin's \($SB // "-") (\(($sbtip // "-")[0:12])): advance brings it there before QA round \($next) (never a reset: one with local changes is refused)",
        review_whole: "past its QA gate: open the story's PRs into \($F.config.base) and review the whole",
        approved_story: "QA passed and a jsw/review success covers the story's heads: land it into \($F.config.base) (user.sh land)"
      },
      items: {features: [$features[] as $u | $C.I[$u.key] as $f
        | ([$f.blocked_by[] | select(. as $b | $fkeys | index($b)) | select($st[.] != "merged")]) as $inner
        | ([$f.blocked_by[] | select(. as $b | ($fkeys | index($b)) == null)]) as $outer
        | (if $SB == null then [$S] else [] end) as $nob
        | {facts: {
             "deps.outside":  (($outer | length) > 0),
             "deps.waiting":  (($inner | length) > 0),
             "story.branch":  ($SB != null),
             "branch.behind": ($u.behind == "yes"),
             # R1: the story behind development, unless its refresh feature (any open one) brings development in
             "story.behind":  known($READ; $vsdev),
             "story.refreshing": ([$features[] | select(.kind == "refresh" and .state != "merged")] | length > 0),
             # R2: a run holds its worktree (refreshed once the lease ends)
             "branch.leased": ($u.held != null)},
           params: {by: ($inner + $outer + $nob), outer: $outer},
           layers: {l1: $u._d},
           text: {
             merged_into: "merged into \($SB // "the story's branch") (\($u.merged_labels | join(", ")))",
             deps_merged: "every feature it depends on has merged",
             blocked_outside: "depends on \($outer | andjoin), which \(if ($outer | length) == 1 then "is" else "are" end) not in the story: remove the link in Jira",
             blocked_no_branch: "the story \($S) has no branch yet: repos.sh advance \($S) cuts it",
             waits: ("waits for \($inner | andjoin)" + (if $u.cycle then " (a cycle: remove one of its links)" else "" end)),
             behind_story: "; behind \($SB): refresh it first",
             behind_leased: "; behind \($SB): refreshed once the run working in it ends (R2)",
             r1: ": refresh the story from \($F.config.base) first (R1), then cut it from the story branch",
             into_story: " to merge into the story branch",
             cut_from_story: ": cut it from the story branch"}}]}
    };
