# machine/answer.jq — the story machine's decide (stories-spec.md §5, §6, §9; JSW-103): a pure function from the
# facts machine/collect.sh gathered to every state and next action, for one issue or one story and its features.
# No I/O, no clock: the same facts always give the same answer, which is what its fixtures test
# (scripts/fixtures/machine/, scripts/check-machine.sh). Written in jq (D14): no new dependency.
#
# Called as `jq -f answer.jq --arg view next|story|decision|rules facts.json` (act.sh and land.sh: MACHINE_JQ).
# `decision` is the whole answer as JSON (what advance acts on and the fixtures compare); `next` and `story` render it
# as the contract files repos-next.txt and repos-story.txt say, ending with an `exit=<code>` line the caller turns
# into its exit; `rules` lists the rules that made the answer, one `<declaration>/<list>/<rule>` per line (the
# fixtures' coverage); `nulls` every fact still null past its scope's gate (read.complete true), one
# `<declaration> <key>: <fact>` per line: none may be, since a rule reading one would answer unknown on a complete read.
#
# The decision is a declaration (idea 24, design C): machine/facts.jq names the facts, machine/rules/layer1.json and
# layer2.json order the rules over them, machine/eval.jq evaluates them, and this file only composes the layers and
# shapes the answer. Layer 1 (rules/layer1.json) is one branch's lifecycle, the same for a single issue, each feature
# and a story's own branch; layer 2 (rules/layer2.json) is the story over its features' layer-1 answers. A story shows
# layer 2 until its QA gate is passed, then exactly its own branch's layer-1 state (the composition rule).

include "facts" {search: "./"};
include "eval" {search: "./"};
import "rules/layer1" as $layer1 {search: "./"};
import "rules/layer2" as $layer2 {search: "./"};
import "rules/refresh" as $refresh {search: "./"};

($layer1::layer1[0]) as $L1
| ($layer2::layer2[0]) as $L2
| ($refresh::refresh[0]) as $RF
| machine_input as $F
| ($F | machine_context) as $C
| $C.I as $I
| $C.SB as $SB

# the facts of a scope and of its items still null when its gate (read.complete) holds
| def nulls($decl; $k; $n):
    if $n.facts["read.complete"] == true then
      [($n.facts, ($n.items // {} | .[][] | .facts)) | to_entries[] | select(.value == null) | "\($decl) \($k): \(.key)"] | unique
    else [] end;

# unit($k; $kind; $done; $summary) — the layer-1 answer for key $k (blocked is layer 2's), its outcome as _d
  def unit($k; $kind; $done; $summary):
    unit_named($F; $C; $k; $kind; $done; $summary) as $n
    | evaluate($L1; $n) as $e
    | $e.result as $d
    # what a refresh of it would do now (rules/refresh.json), over the same scope
    | evaluate($RF; $n).result as $rf
    | {key: $k, state: $d.state, action: $d.action, who: $d.who, code: $d.code, from: $d.from,
       reason: $d.reason, branch: $n.params.branch, done: $done,
       # what the lander moves (machine/land.sh), onto the root's branch the member PRs merged into
       moves: $n.params.moves, land_base: $n.params.land_base,
       # behind: - with no branch, once merged, and while unknown or landing
       behind: (if ($d.state == "unknown" or $d.state == "landing" or $d.state == "merged" or $e.lists.l1.state == "merged") then "-"
                else $n.params.behind end),
       merged_labels: $n.params.merged_labels,
       rows: $n.params.rows,
       held: $n.params.held, worktree: $n.params.worktree,
       refresh_do: $rf.state, refresh_act: $rf.action, refresh_who: $rf.who, refresh_why: $rf.reason,
       refresh_files: $n.params.refresh_files, refresh_sensitive: $n.params.refresh_sensitive,
       _d: $d, _rf: $rf, _nulls: nulls("layer1"; $k; $n)};

  def story_answer($S):
    ($I[$S] // {key: $S, summary: "", done: false, blocked_by: []}) as $si
    | [$F.jira.issues[] | select(.subtask and .parent == $S)] as $feats
    | ($feats | map(.key)) as $fkeys
    | [$feats[] as $f | $f.blocked_by[] | select(. as $b | $fkeys | index($b)) | [., $f.key]] as $edges
    | topo($fkeys; $edges) as $order
    # each feature: layer 1 into the story's branch, then layer 2 (blocked, whether or not its branch exists)
    | [ $order[] as $o | $I[$o.key] as $f
        | unit($f.key; ($f | kindof); $f.done; $f.summary) + {kind: ($f | kindof), cycle: $o.cycle, summary: $f.summary} ] as $base
    | unit($S; "story"; $si.done; $si.summary) as $own
    | story_named($F; $C; $S; $si; $base; $own) as $n2
    | evaluate($L2; $n2 + {layers: {own: $own._d}}) as $e
    | [range(0; $base | length) as $i | $base[$i] as $u | $e.items.features[$i] as $it | $it.feature as $o
       | $u + {by: (if $o.state == "blocked" then $n2.items.features[$i].params.by else [] end),
               outer: (if $o.state == "blocked" then $n2.items.features[$i].params.outer else [] end)}
            + {state: $o.state, action: $o.action, who: $o.who, code: $o.code, from: $o.from, reason: $o.reason,
               notice: ($o.notice // "-"),
               # what `next` says of it on its own (the eager refresh, R2; the story refreshed before its cut, R1): advance acts on it
               answer: ($it["feature-answer"] | {state, action, who, reason}),
               _d: $o, _answer: $it["feature-answer"]}] as $features
    | (($e.lists.l2.via // "") == "own") as $gate
    | $e.result as $r
    # until the gate: the story's own branch and rows, layer 2's state; after it: its own branch's, said as a story's
    | (if $gate then $r + {behind: $own.behind, rows: $own.rows}
       else $r + {from: "-", behind: (if $SB == null then "-" elif $n2.params.vsdev then "yes" else "no" end), rows: $own.rows} end) as $story
    | {story: $S, branch: $SB, layer: (if $gate then 1 else 2 end),
       moves: ($own.moves // []), land_base: ($own.land_base // null),
       state: $story.state, action: $story.action, who: $story.who, code: $story.code,
       from: $story.from, reason: $story.reason, behind: $story.behind, rows: $story.rows, notice: ($r.notice // "-"),
       done: $si.done, qa: $F.config.qa, round: $n2.params.round, rounds: $F.config.rounds,
       findings: $n2.params.findings,
       # the round's QA (JSW-90): the heads, plans, results and next round record qa acts on
       qa_round: $n2.params.qa,
       # a story closed without landing (D15: abandoned by the user) waits for nothing: shown once, as itself
       waiting: (if $story.state == "stopped" and $story.code == "done-not-merged" then [] else
                [$features[] | if .code == "done-not-merged" then "\(.key) Done in Jira, nothing merged"
                               elif .code == "closed-pr" then "\(.key) its PR was closed without merging"
                               elif (.outer | length) > 0 then "\(.key) depends on \(.outer | andjoin), which \(if (.outer | length) == 1 then "is" else "are" end) not in the story"
                               else empty end] end),
       features: $features, _d: $r, _own: $own,
       # what a refresh of the story's own branch would do now (rules/refresh.json): R1, R4, R5 act on it
       own_refresh: ({refresh_do: $own.refresh_do, refresh_act: $own.refresh_act, refresh_who: $own.refresh_who,
                      refresh_why: $own.refresh_why, refresh_files: $own.refresh_files,
                      refresh_sensitive: $own.refresh_sensitive, base: $F.config.base}),
       _nulls: (nulls("layer2"; $S; $n2) + $own._nulls + [$base[]._nulls[]])};

  def exit_of($s): ([($L1.states + $L2.states)[] | select(.id == $s) | .exit_code] | first) // 0;
  def ready_for_done: if .notice == "ready-for-done" then .reason += ": ready for Done" else . end;
  def plain: del(._d, ._answer, ._nulls, ._rf, ._own) | if .features then .features |= map(del(._d, ._answer, ._nulls, ._rf)) else . end;
  # the refresh plan's fields, copied onto an answer from its unit
  def refresh_of($u): {refresh_do: $u.refresh_do, refresh_act: $u.refresh_act, refresh_who: $u.refresh_who,
                       refresh_why: $u.refresh_why, refresh_files: $u.refresh_files, refresh_sensitive: $u.refresh_sensitive,
                       held: $u.held, worktree: $u.worktree};

# --- the answer ------------------------------------------------------------------------------------------
  (if $F.kind == "story" then
     story_answer($F.key) as $a
     | {key: $F.key, kind: "story", story: "-", branch: ($a.branch // "-"), base: $F.config.base,
        moves: (if $a.layer == 1 then $a.moves else [] end), land_base: (if $a.layer == 1 then $a.land_base else null end),
        state: $a.state, action: $a.action, who: $a.who, code: $a.code, from: $a.from, refresh: "at-gates",
        behind: $a.behind, blocked_by: "-", reason: $a.reason, rows: $a.rows,
        notice: $a._d.notice, story_read: ($a | plain)}
     + refresh_of($a._own)
     + {_paths: ([$a._d.path, $a._own._rf.path] + [$a.features[] | ._d.path, ._rf.path]), _nulls: $a._nulls}
     | ready_for_done
   elif $F.kind == "feature" then
     story_answer($F.story) as $a
     | ([$a.features[] | select(.key == $F.key)] | first) as $u
     | if $u == null then {key: $F.key, kind: "feature", refused: "\($F.key) isn't a sub-task of \($F.story) in Jira", _paths: [], _nulls: $a._nulls}
       else
         $u._answer as $o
         | {key: $F.key, kind: "feature", story: $F.story, branch: ($u.branch // "-"), base: ($SB // "-"),
            state: $o.state, action: $o.action, who: $o.who, code: $o.code, from: $o.from, refresh: "eager",
            behind: $u.behind, blocked_by: (if ($u.by | length) > 0 then ($u.by | join(",")) else "-" end),
            reason: $o.reason, rows: $u.rows, notice: $o.notice,
            moves: $u.moves, land_base: $u.land_base, story_read: ($a | plain)}
         + refresh_of($u)
         + {_paths: ([$o.path, $a._d.path, $a._own._rf.path] + [$a.features[] | ._d.path, ._rf.path]), _nulls: $a._nulls}
       end
   elif $F.kind == "-" then
     {key: $F.key, kind: "-", story: "-", branch: "-", base: $F.config.base, state: "unknown", action: "retry", who: "-",
      code: "-", from: "-", refresh: "-", behind: "-", blocked_by: "-", reason: $F.jira.reason, notice: "-",
      rows: [$F.repos[] | {repo, slug, pr: "-", state: (if .ok then "none" else "error" end), base: "-", head: "-", review: "-", ci: "-"}],
      _paths: [], _nulls: []}
   else
     unit($F.key; "single"; ($I[$F.key].done // false); ($I[$F.key].summary // "")) as $u
     | {key: $F.key, kind: "single", story: "-", branch: ($u.branch // "-"),
        base: (([$F.repos[] | select(.role == "root") | .base] | first) // $F.config.base),
        state: $u.state, action: $u.action, who: $u.who, code: $u.code, from: $u.from, refresh: "at-gates",
        behind: $u.behind, blocked_by: "-", reason: $u.reason, rows: $u.rows, notice: $u._d.notice,
        moves: $u.moves, land_base: $u.land_base}
     + refresh_of($u)
     + {_paths: [$u._d.path, $u._rf.path], _nulls: $u._nulls}
     | ready_for_done
   end) as $A0
  | ($A0 | del(._paths, ._nulls) | . + {exit: (if .refused then 1 else exit_of(.state) end)}) as $A
  | if $view == "rules" then [$A0._paths[][]] | unique | .[]
    elif $view == "nulls" then $A0._nulls | unique | .[]
    elif $view == "decision" then $A
    elif $A.refused then "error=\($A.refused)\nexit=1"
    elif $view == "next" then
      ([ "key=\($A.key)", "kind=\($A.kind)", "story=\($A.story)", "branch=\($A.branch)", "base=\($A.base)",
         "state=\($A.state)", "action=\($A.action)", "who=\($A.who)", "code=\($A.code)", "from=\($A.from)",
         "refresh=\($A.refresh)", "behind=\($A.behind)", "blocked_by=\($A.blocked_by)", "notice=\($A.notice)",
         "reason=\($A.reason)" ]
       # the checks the ci column can't tell apart (JSW-178), a line per open PR and why: the workflows judged after the
       # land, those that never started, those GitHub can't tell yet
       + [$A.rows[] | . as $r | (.ci_not // {}) as $n
          | (if .ci == "after-land" then {k: "after-land", v: ([$n[][]] | unique)}
             elif .ci == "pending" then ({k: "unstarted", v: ($n.unstarted // [])}, {k: "untold", v: ($n.untold // [])}) else empty end)
          | select((.v | length) > 0) | "checks=\($r.slug)#\($r.pr) \(.k) \(.v | join(" "))"]
       + [ "repo\tslug\tpr\tstate\tbase\thead\treview\tci" ]
       + [$A.rows[] | [.repo, .slug, .pr, .state, .base, .head, .review, .ci] | join("\t")]
       + ["exit=\($A.exit)"]) | join("\n")
    else   # story
      # Jira couldn't say what the key is: unknown (exit 4), never "not a story" on a failed read (JSW-89)
      if $A.kind == "-" then
        ([ "story=\($A.key)", "branch=-", "state=unknown", "action=retry", "who=-", "code=-", "qa=\($F.config.qa)",
           "round=0", "rounds=\($F.config.rounds)", "findings=0", "qa_result=-", "hold=-", "key\tkind\tstate\taction\twho\tcode\tby\treason", "exit=4" ]) | join("\n")
      elif $A.kind != "story" or ($A.story_read.features | length) == 0 then
        "error=\($A.key) is not a Story with sub-tasks: repos.sh next \($A.key) reads it\nexit=1"
      else
        $A.story_read as $s
        | ($s.qa_round // {}) as $q
        # the jsw/qa result on the story's heads now, every head read together (JSW-92: the app's clearance reads it)
        | (($q.states // []) as $st
           | if ($st | length) == 0 then "-"
             elif ($st | index("invalid")) != null then "invalid"
             elif ($st | index("unknown")) != null then "-"
             elif ($st | index("failure")) != null then "failed"
             elif ($st | index("error")) != null then "incomplete"
             elif ($st | all(. == "success")) then "passed"
             else "-" end) as $qres
        | ([ "story=\($s.story)", "branch=\($s.branch // "-")", "state=\($A.state)", "action=\($A.action)", "who=\($A.who)",
             "code=\($A.code)", "qa=\($s.qa)", "round=\($s.round)", "rounds=\($s.rounds)", "findings=\($s.findings | length)",
             "qa_result=\($qres)",
             # the landing lock held for this story (JST_STORY_QA_ON_REFRESH=hold): held or past JST_QA_HOLD_TTL
             # (expired), since when (UTC, - when the lock doesn't say); - when it holds for none or another (JSW-92)
             (($F.landing_hold // {}) as $h
              | if ($h.story // "") == $s.story
                then "hold=\(if $h.expired == true then "expired" else "held" end) \(if $h.since != null then ($h.since | todate) else "-" end)"
                else "hold=-" end) ]
           + [$s.waiting[] | "waiting=\(.)"]
           + [$s.findings[] | "finding=\(.id) \(.first)"]
           # the round's plans, in order, each with the result its run recorded on these heads (JSW-92: the app queues
           # QA from them, never from the reason)
           + [($q.plans // [])[] as $p
              | "plan=\($p) \(([($q.results // [])[] | select(.plan == $p) | .result] | last) // "-")"]
           + ["key\tkind\tstate\taction\twho\tcode\tby\treason"]
           + [$s.features[] | [.key, .kind, .state, .action, .who, .code,
                               (if (.by | length) > 0 then (.by | join(",")) else "-" end), .reason] | join("\t")]
           + ["exit=\(if $A.state == "unknown" then 4 else 0 end)"]) | join("\n")
      end
    end
