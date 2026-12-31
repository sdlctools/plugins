#!/usr/bin/env bash
# jsw.sh — the command over the jira-sdlc web app's API (JSW-43, A0a).
#
# A coding assistant's session drives jira-sdlc through the web app with this, as the
# skills drive Jira with jira.sh: it runs the executor and the reviewer, waits on their
# asks and ends, reads their reports and costs, answers their question cards, works the
# backlog (JSW-127: every write on an item, done by an issue too) and its ideas (JSW-54: the stage before it, and their
# questions), lists the station's teams and sets a
# request's (JSW-61), follows the
# app's events, gathers a recap of any window (JSW-56), and carries the lead's handover
# brief (JSW-59: read alone with `lead brief`), standing instructions and open threads (backlog 992), drives a project's jobs (JSW-62, JSW-63:
# a kind or a prompt, a manager and its agents as app runs), keeps its epics (JSW-76: links and done and left), and talks
# to a playground's live session (JSW-124: its chat, a turn per message), and links a lead's subagents to the playground
# they work in. It never reads the database, a run's stream file
# or Dagster: only the app's REST API, the one the web UI uses.
#
# The app:   JSW_URL (default http://127.0.0.1:8590), or --url U before the command (refused for another host while
#            JSW_TOKEN is set: that token goes only to JSW_URL, JSW-101).
# Identity:  `jsw login --request` asks to sign in: it prints a link and a check code and ends at once,
#            the user allows it on the link's page, and `jsw login --wait` (in the background) gets the
#            token by itself; nothing is copied. `jsw login --code <start code>` trades a start code
#            instead (Settings → Agents; the lead's from Settings → Lead). Either way the agent
#            session's bearer token is kept 0600 in
#            ${XDG_CONFIG_HOME:-~/.config}/jira-sdlc/jsw/<the URL>.<conversation id>.json
#            (a 0700 folder): one per app URL and Claude Code conversation (JSW-55).
#            The conversation is CLAUDE_CODE_SESSION_ID, which Claude Code sets in its
#            shell; jsw sends it on every call (X-Jsw-Conversation), the app binds the
#            session to it at the login and refuses the token from any other, so another
#            conversation, a headless run or a plain terminal never acts as this one.
#            Without it (a plain terminal, another assistant) the file is
#            <the URL>.no-conversation.json and the session is bound to none: a manager
#            or a station only, a lead's code is refused there. JSW_TOKEN, when set, is
#            used instead of the file (still from this conversation). Without a token
#            the reads still work; every write is refused by the app.
#            Near a session's end the app says so on every answer, and jsw on stderr, once a command:
#            `jsw login --request --again` asks for the same rights, before the end or after it.
# The link:  the app gives its own address of its pages; --web U or JSW_WEB_URL names the one the user's
#            browser uses (an SSH tunnel's end), kept beside the token files, one per app URL.
# Handshake: every call first reads GET status/version/ and stops when the app's API or
#            events version isn't the one this command speaks (exit 7).
#
# Output contract: one JSON document on stdout (`events --follow`: one event per line);
#   a reason on stderr. The token is never printed.
# Exit codes: 0 ok · 1 unexpected (the app's 5xx, a bad answer) · 2 usage · 3 auth (401:
#   a token unknown, revoked or expired) · 4 not found · 5 refused, with its reason (400,
#   403, 409, 429; a permission card; a choice to make) · 6 the app unreachable · 7 a version
#   mismatch · 8 the user denied the sign-in · 9 the sign-in request ended unanswered · 10 the
#   app was asked and didn't answer in time (or broke off): it may have done it, or still do. A wait that times out is exit 0 with "woke": "timeout"; `wait --mine` with no run of its own, exit 0
#   with "woke": "idle"; a wait that fails once its cursor is taken prints "woke": "error" with that `after`, and
#   exits with the failure's code.
#
# POSIX only, like repos.sh: the web app runs where bash does. Tests: jsw.test.sh
# (a stub server, no app needed).
#
# contract: jsw-api (contracts/jsw-api.txt): read by jira-sdlc-web core/version.py (API_VERSION), core/events.py (EVENTS_VERSION).
# A change to a contract's output is a change to both members (this plugin and jira-sdlc-web), made in one issue, with its file.

set -u
. "$(dirname "${BASH_SOURCE[0]}")/_jst_text.sh"   # jst_json_text: a person's text into JSON, undamaged

EX_OK=0; EX_ERR=1; EX_USAGE=2; EX_AUTH=3; EX_NOTFOUND=4; EX_REFUSED=5; EX_UNREACHABLE=6; EX_VERSION=7
EX_DENIED=8; EX_ENDED=9   # a sign-in request's (login --wait)
EX_LATE=10   # the app was asked and gave no answer in time: whether it did it isn't known (JSW-179)
JSW_API=1     # the app's API_VERSION this command speaks (core/version.py)
JSW_EVENTS=1  # the outbox contract's EVENTS_VERSION it parses (docs/events.md)
WAIT_TYPES='run.*,setup_run.*,ask.*'
LONGPOLL_S=60  # the app's longest events/?wait=

URL="${JSW_URL:-http://127.0.0.1:8590}"
_TOKEN=""; RESP_FILE=""; HDR_FILE=""; BODY_FILE=""; RHDR_FILE=""

die() { local code=$1; shift; printf 'jsw: %s\n' "$*" >&2; exit "$code"; }

usage() {
  cat >&2 <<'EOF'
usage: jsw.sh [--url URL] <command>

  login --request [--label L] [--scopes S,…] [--lane KEY,…] [--hours H] [--again] [--web URL] [--wait]
                                        ask the user to sign this conversation in: prints the link
                                        to open and a check code to compare, and ends at once. Show
                                        both, then run login --wait. Scopes: read, run, answer
                                        (these three by default), sync, command, backlog; never plan
                                        or merge. H: 12 by default, 168 at most. --again: the label,
                                        scopes, lane and hours this conversation had. --web: the
                                        app's address in the user's browser, remembered ('app': the
                                        app's own again; also JSW_WEB_URL). --wait: go on to wait,
                                        the link on stderr (a terminal)
  login --wait                          wait for the answer to this conversation's request (10
                                        minutes at most; a lost app or connection is waited out) and
                                        keep the token: run it in the background. Exit 8: denied;
                                        9: ended with no answer
  login --code CODE                     trade a start code for this conversation's token (kept
                                        0600); a lead's code binds the lead to this conversation
  logout                                forget this conversation's token for this app
  whoami                                who the app sees: {kind, name, session}; a lead's
                                        session.away is its away grant (on, until, in_force)
  version                               this command's and the app's API and events versions
  status [--project SLUG]               the issues in flight (GET active/)
  issue KEY                             an issue's whole picture (GET issues/KEY/work/)
  run executor|reviewer KEY [--note FILE] [--revise [--anyway]|--fresh] [--profile NAME]
                                        queue a run in the issue's instance; --revise goes on in
                                        the latest run's session with the note, whether it finished
                                        or stopped. With neither flag, a run whose session can go on
                                        shows the choices. A session with
                                        little room left is refused, with how much, unless
                                        --anyway; one at its context limit is always: start
                                        --fresh, with its report (run show) as the note
  run show RUN                          a run, its outcome, report, PRs, cost and asks, the
                                        subagents it went on without (unfinished_subagents), and how
                                        it goes on (go_on: {from, how, refused}; how: resume, after
                                        the usage limit; continue, it stopped short; changes, it
                                        finished; start, it never had a conversation)
  run relink RUN                        read a finished run's record from the world again
                                        (JSW-128): an assigner's issues from Jira (those its
                                        account created in the run's window), an executor's or
                                        a reviewer's PRs from GitHub (by the issue's branch);
                                        an assigner's backlog request moves on. The plan scope
  run cancel RUN                        stop a queued or running run, under your name. Its session
                                        is kept: run resume goes on with it
  run resume RUN [--note FILE] [--now] [--anyway]
                                        the way on for a run that stopped, in its session: after a
                                        cancel, a failure or a lost run at once, told how it stopped
                                        and your note, if any; after the usage limit at its reset,
                                        or with --now at once, the user's word that the window is
                                        open (every run waiting for it goes too). --anyway: also
                                        with little room left. One that finished is asked for
                                        changes: --revise, above. Of one that ended more than a day
                                        ago it says so on stderr, and that its issue is Done or its
                                        request had failed, and goes on
  runs cost RUN…                        each run's own cost and its share of the usage window
  wait (RUN… | --mine) [--until ask|end|change] [--timeout D] [--after N]
                                        block until one of the runs changes (default), asks or
                                        ends. A notice about a run wakes every form ("woke":
                                        "notice"): it works longer than its kind's minutes
                                        (run.over_time; nothing stops it), its context nears its
                                        limit (run.context_high) or reached it and it is stopping
                                        (run.context_limit). Each comes once: decide, then wait
                                        again from its after. D as 90, 90s, 10m, 2h (default 10m). --mine: every
                                        run of this session's own (JSW-111; a lead's: every
                                        lead session's, the seat, JSW-115), read again as it
                                        goes, so a run queued meanwhile joins, and its landings
                                        (JSW-116: the ones it asked for with merge, and the user's
                                        on an issue one of its runs worked); none, and none
                                        about to be queued: "idle" at once. A failure still
                                        prints "woke": "error" with the after to start again from
  wait --landing KEY|ID [--until end|change] [--timeout D] [--after N] [--queued-after N]
                                        a landing (JSW-116; KEY: the issue's latest, said with the
                                        time it was asked for): "end" on
                                        landing.finished or .cancelled, at once if it has ended,
                                        with its status and error; --until change: each step too.
                                        --queued-after N (a KEY): only a landing queued after event
                                        N, waited for while there is none (merge gives the N)
  ask answer ASK (--option LABEL… | --recommended) [--relayed]
                                        answer a question card: one --option per question;
                                        --relayed: the user's own answer, given in chat
  ask answer ASK (--allow | --deny) [--note TEXT]
                                        decide a permission card: the lead's only under away
                                        mode's box, else the user's (the app refuses)
  approve KEY                           approve an issue on its review: the lead's only under
                                        away mode's box, else the user's
  teams                                 this station's teams: each role's profile (name, model,
                                        effort), the default team, the built-in default
  backlog list|add|show|edit|triage|merge|reject|reopen|done …   --project SLUG (or JSW_PROJECT); see below
  backlog tags [add|rename|merge|remove …]
  backlog request list|show|make|edit|discard|plan|team …
  backlog idea list|add|show|edit|status|promote …
  backlog idea question add|answer|withdraw|list …
  events [--after N] [--types T] [--project SLUG] [--issue KEY] [--subject Type:id]
         [--include sync] [--limit N] [--follow [--timeout D] [--first | --until-type T]]
                                        --follow prints each event as it commits, until its
                                        timeout; --first: exit 0 after the first event that
                                        matches the filters; --until-type T: after the first of
                                        type T (landing.finished, or landing.* for any). --limit
                                        caps a page, never a follow
  merge KEY                             merge by policy, through the app's landing queue; a story
                                        (JSW-73): its landing into its base, the land-story scope.
                                        Prints the landing it queued: its id is wait --landing's
  entry check ID --key KEY --command C  (repos.sh's user commands, JSW-92) the app confirms entry ID is
                                        command C on KEY, unused, made by the user's click (or policy
                                        under the away box) and run by its own job; sent with
                                        JSW_ENTRY_SECRET only, never a token
  story KEY                             a story (JSW-73): the machine's answer as last read (each
                                        feature's state, the story's), its features, edges, steps,
                                        worktree, landing
  story KEY read                        read it again (repos.sh story, a step the app runs)
  story KEY depends FEATURE ON [--remove]
                                        FEATURE depends on ON (Jira's Blocks link, written by the
                                        app; a cycle or a started FEATURE refused); --remove drops it.
                                        The plan scope: the lead's (the user's click is a relink)
  story KEY start FEATURE               a ready feature: its branch and worktree from the story's
                                        branch, its executor run in its own instance
  epic …                                a project's epics (JSW-76): Jira's Epic and the app's things
                                        linked to it, with done and left; see below
  recap [--since T] [--until T] [--session LABEL|ID] [--conversation ID] [--issue KEY]
        [--project SLUG] [--markdown]   what happened in a window, gathered by the app from its
                                        records (no model): events with their authors, runs,
                                        commits, PRs, Jira moves, the conversation's last turns;
                                        a lead's handover brief, or why it is missing. T: ISO 8601
  lead instructions [--text]            the user's standing instructions for the lead (version,
                                        text); --text prints the text alone
  lead thread list [--status open|closed|all]
                                        the lead's open threads: what was agreed with or promised to
                                        the user, isn't finished, and no other record says; the
                                        user's first. {changed, threads, counts}: changed is what the
                                        user did to them that the live lead hasn't confirmed reading,
                                        each with its number. Listing marks nothing read
  lead thread read N...                 the live lead has read these changes of the user's: each N a
                                        `number` of changed, all of them or none (a number that isn't
                                        an unread change is refused). Until then its edit, close and
                                        reopen of that thread are refused, with the user's words
  lead thread add (--text T | --text-file F) --waits-on user|lead|WHAT [--ref R]
                                        a new one, in a sentence or two; WHAT: what else it waits
                                        on, in words; R: what it hangs on, one of KEY, idea:ID,
                                        item:ID, run:ID, a pull request's or a page's address
  lead thread edit ID [--text T | --text-file F] [--waits-on W] [--ref R | --no-ref]
  lead thread close ID (--ending T | --ending-file F)
                                        it is over: how it ended, in a few words
  lead thread reopen ID                 a closed one, open again. Writing them is the live lead's (and
                                        the user's, on the Lead page); any session lists them
  lead handover (--body-file F | --text T)
                                        the live lead writes its handover brief (a new version);
                                        any other session is refused; as long as it needs to be: only
                                        one a start line can't carry (100,000 bytes with its command,
                                        code and header) is refused, exit 5
  lead brief [--of ID] [--version N] [--text]
                                        a lead's handover brief alone, never the recap: by default
                                        the one this lead started after (whoami's
                                        session.lead.brief.of), its latest version; --text prints
                                        the text alone; exit 4 when it has none
  job …                                 a project's jobs (JSW-62); see below
  machine …                             jobs version 2: a job driven by a state machine; see below
  playground list [--project SLUG]      the live playgrounds (JSW-122): id, name, project, state, URLs
  playground chat ID [--full]           a playground's chat (JSW-124): its turns, oldest first,
                                        each {id, status, message, reply, …, unfinished_subagents:
                                        those that stopped or failed in it and never finished, [{id,
                                        description, state, parent}]}, the session the next
                                        message resumes (resume: {session_id, turns, context,
                                        window}, null when it starts one), and why no message can
                                        be sent now (refusal, "" when one can); --full: each turn as
                                        run show has it. Kept, read only, after Convert to issue
  playground say ID (--note-file F | --text T) [--fresh] [--anyway]
                                        send it a message: the next turn of its session, queued in
                                        its worktree (the run scope; refused to a session with a
                                        lane); --fresh starts a new session instead of resuming
                                        the last one; refused while a linked subagent works there,
                                        unless --anyway, and so does a chat with little room
                                        left; one at its context limit takes none (--fresh).
                                        Prints the turn: its id is wait's RUN, and
                                        the reply is the chat's once it has ended
  playground agent ID AGENT [--session SID]
                                        link a subagent this lead started (AGENT: the id the Agent
                                        tool answered with) to the playground it works in, as soon as
                                        it starts: its page shows and counts it, and a message, a
                                        Convert and a Discard wait for it. --session: the lead
                                        conversation that started it, when it isn't this one (while
                                        its transcript exists). Prints {linked, playground, agent};
                                        linked is false when it already was

job (a skill or a prompt, a manager and its agents, all app runs; JOB defaults to JSW_JOB, which
a job's manager run has, with its token):
  job kinds                             the job kinds (JSW-63): each a skill added in the app (Jobs →
                                        Kinds) with its card, defaults and its skill's check
  job start (--kind NAME | --prompt-file F) [--args TEXT] [--title T]
            [--drive fresh|continue|terminal] [--team NAME]
            [--environment main|worktree|instance] [--tools shell,web,write]
                                        --project SLUG (or JSW_PROJECT); a kind's defaults fill what
                                        isn't given (its arguments, who drives, its team, its
                                        environment); a prompt is the job's instruction ('-' = stdin;
                                        no --args); terminal: this conversation drives it (signed in),
                                        the app runs its agents. The plan scope: the lead's (JSW-100).
                                        --environment (JSW-101): where its runs work, the main
                                        checkout (notes-only) or a dedicated worktree or instance
                                        made at its start; --tools: its agents' extended boxes, a
                                        dedicated environment's only
  job list                              --project SLUG (or JSW_PROJECT)
  job show [JOB]                        the job: its plan as proposed and as run, each node's runs,
                                        its steps, cost, the report
  job plan [JOB] --propose FILE         the manager's plan: FILE ('-' = stdin) a JSON list of {id,
                                        title, size, brief, role}
  job plan [JOB] --run [--edits FILE]   run the plan: the plan card's Run, the lead's (plan scope),
                                        never from the job's own conversation: a conversation doesn't
                                        run the plan it proposed (JSW-100); FILE a JSON list of
                                        {op: merge|drop|add|edit, …}
  job plan [JOB] --revise --note TEXT   the plan step again, with the user's note (as --run)
  job agent start [JOB] --node ID [--brief-file F]
                                        a node's agent, in the job's run step only ('-' = stdin)
  job report [JOB] FILE|-               the report: '-' its text on stdin, kept by the app (a
                                        manager's, JSW-101); FILE a file in the notes folder, linked
  job wait [JOB] [--until plan|agents|end|change] [--timeout D] [--after N]
                                        block until the job's plan is proposed, its agents ended,
                                        it ended (done, stopped, cancelled), or any change
  job cancel [JOB] · job retry [JOB]    cancel it and its live runs; carry a stopped job on (plan scope)
  job resume [JOB]                      Resume now on a job paused on the usage limit: its held
                                        nodes go now, a stopped node's session resumes (JSW-65; plan
                                        scope)
  job wipe [JOB]                        an ended job's dedicated environment torn down, its worktree
                                        and branch removed, refused while it holds uncommitted or
                                        unpushed work (JSW-101): the user's; the lead's only under
                                        the away Wipe box or a wipe grant; never another agent's

machine (jobs version 2: a state machine decides the steps, app runs do its agents' work, cards ask the user):
  machine list                          the machines this app has, each with its input's schema and
                                        what it starts as (roles: model, effort, tools)
  machine start NAME [--set PATH=VALUE]… [--input-file F]
                                        --project SLUG (or JSW_PROJECT): a job on it. Its input is
                                        what the machine starts as, FILE's fields ('-' = stdin, JSON)
                                        over it, then each --set: --set topic="Tea", --set
                                        roles.checker.tools='["web"]' (VALUE is JSON, else a text).
                                        The plan scope: the user's, the lead's
  machine jobs [--project SLUG] [--waiting]
                                        the jobs, newest first; --waiting: with a card to answer
  machine show JOB                      the job: where it is, its card, its agents with their runs
                                        (run show RUN), its steps, cost and output
  machine answer CARD ANSWER [--note TEXT] [--data-file F] [--relayed]
                                        answer a card (its id and its answers: show's card), once;
                                        --data-file: what the user edited, as JSON. A card is the
                                        user's: a session gives --relayed, the answer they gave in chat
  machine wait JOB [--until card|end|change] [--timeout D] [--after N]
                                        block until it has a card to answer (the default), it ended,
                                        or any step; an ended or stuck job ends every wait
  machine cancel JOB · machine retry JOB
                                        cancel it, its agents stopped; a stuck job tries its step again

backlog:
  list [--status S] [--urgency U] [--impact I] [--source S] [--tag T]… [--q TEXT]
                                        several --tag: the items that have all of them
  add --title T [--what W | --what-file F] [--why W | --why-file F] [--urgency now|soon|later]
      [--impact high|medium|low] [--source S] [--ref R]… [--tag T]… [--run N]
                                        the backlog scope (JSW-100): the lead's, a manager's whose start
                                        code ticked it, a job's manager run's; never a station's, nor
                                        an executor's or a reviewer's run; the item records who added
                                        it (added_by), from the token
  show ID · triage ID
  edit ID [--title T] [--what W | --what-file F] [--why W | --why-file F] [--urgency U] [--impact I]
          [--ref R]… [--no-refs] [--tag T]… [--no-tag T]…
                                        a new or triaged item's fields (staff and the lead): --ref ADDS
                                        to its refs; --no-refs clears them first, so --no-refs --ref X
                                        leaves exactly X; --tag puts a tag on it, --no-tag takes one off
                                        (these two alone: the backlog scope, an item in any state)
  tags                                  the project's tags, how many open items each has: an item takes
                                        its tags from this list, and an unknown one is refused
  tags add NAME… · tags rename NAME NEW · tags merge NAME --into NAME · tags remove NAME
                                        change the list (plan scope); a rename, a merge and a removal
                                        change every item that has the tag
  merge ID --into ID · reject ID --reason R · reopen ID
                                        a duplicate merged into another; rejected, its text, refs and
                                        history kept; reopen undoes a merge or a reject (plan scope)
  done ID --issue KEY                   done by that issue's work: planned with KEY in its issue keys
                                        (any well-formed key, synced or not; a planned item adds KEY);
                                        refused in a request, merged or rejected (plan scope)
  request edit ID [--title T] [--text-file F] [--items ID,ID…] · request discard ID
  request plan ID [--team NAME] [--profile NAME]
                                        queues the assigner: the lead conversation's (plan scope);
                                        --team: the request's team (default: the station's default
                                        team); --profile: the assigner run's own profile
  request team ID NAME                  the request's team, for its runs not yet queued (plan scope)

backlog idea (the stage before the backlog; writes are the plan scope's, as triage: the lead
conversation's, with no seat to take):
  idea list [--status S[,S…]] [--q TEXT]
  idea add --title T [--words W | --words-file F] [--body-file F] [--source S] [--ref R]…
           [--conversation ID|SESSION_ID] [--moment M]
  idea show ID
  idea edit ID [--title T] [--words W | --words-file F] [--body-file F] [--ref R… | --no-refs]
           [--depends-on ID,…] [--alternative-to ID,…] [--part-of ID,…]
                                        a link kind given replaces that kind ('' empties it)
  idea status ID seed|exploring|shaped|parked|dropped [--reason R]   dropped needs --reason
  idea promote ID (--item TITLE… | --item-file F)
                                        F: a JSON list of {title, what?, why?, urgency?, impact?}
  idea question add ID --text T [--suggestion S | --suggestion-file F]
  idea question answer ID N (--answer A | --answer-file F) [--relayed]
                                        --relayed: the user's own words, given in chat (an agent's
                                        answer is refused without it)
  idea question withdraw ID N [--reason R]
  idea question list [--status S]       every project's (open by default); --project keeps one's

epic (Jira's Epic: its issues and stories are its children in Jira; the app links its ideas, backlog items,
requests, jobs and refs to it; writes are the plan scope's, as the backlog's: the lead conversation's):
  epic list                             --project SLUG (or JSW_PROJECT): every Epic, with done and left
  epic show KEY                         the epic's page: each kind with its state, done and left per
                                        kind and in all (an idea's open questions are decisions left)
  epic add --summary S [--description-file F]
                                        --project SLUG: a new Epic in Jira, made by the app as the
                                        assigner (F: Markdown)
  epic link KEY KIND TARGET             KIND idea|item|request|job (TARGET its id: one on another epic
                                        moves) or ref (TARGET a doc path or a URL)
  epic unlink KEY KIND TARGET           take it off the epic

A FILE of `-` is stdin.
EOF
  exit "$EX_USAGE"
}

# ─── config, token ──────────────────────────────────────────────────────────

# The Claude Code conversation this shell belongs to ("" outside one): what the token file is keyed by, and what
# every call says (JSW-55). An id the app would refuse is refused here.
_conversation() {
  local id="${CLAUDE_CODE_SESSION_ID:-}"
  [ -z "$id" ] && return 0
  [[ "$id" =~ ^[A-Za-z0-9._-]{1,80}$ ]] \
    || die "$EX_USAGE" "CLAUDE_CODE_SESSION_ID isn't a conversation id (up to 80 letters, digits, dots, dashes, underscores)"
  printf '%s' "$id"
}

# One file per app URL and conversation; outside a conversation, the URL's no-conversation file. The file of
# the layout before JSW-55 (<the URL>.json, one per URL) is never read: it was every conversation's.
_token_file() {
  local base conv
  base=$(_url_file) || exit $?
  conv=$(_conversation) || exit $?
  printf '%s.%s.json' "$base" "${conv:-no-conversation}"
}

_url_file() {   # what every file of this app's URL starts with
  local key
  key=$(printf '%s' "$URL" | sed 's#://#_#; s#[^A-Za-z0-9._-]#_#g')
  printf '%s/jira-sdlc/jsw/%s' "${XDG_CONFIG_HOME:-$HOME/.config}" "$key"
}

# This conversation's sign-in request while it waits: its secret, which alone collects the token. Never printed.
_request_file() { local f; f=$(_token_file) || exit $?; printf '%s.request' "${f%.json}"; }
# The app's address in the user's browser, as last named (--web, JSW_WEB_URL): the URL's, every conversation's.
_web_file() { printf '%s.web' "$(_url_file)"; }

_keep() {   # FILE: stdin into it, whole or not at all, 0600 in a 0700 folder
  local f=$1 dir tmp
  dir=$(dirname "$f")
  ( umask 077; mkdir -p "$dir" ) || die "$EX_ERR" "can't make $dir"
  chmod 700 "$dir"
  tmp=$(umask 077; mktemp "$dir/.login.XXXXXX") || die "$EX_ERR" "can't write in $dir"
  { cat > "$tmp" && [ -s "$tmp" ] && chmod 600 "$tmp" && mv "$tmp" "$f"; } || { rm -f "$tmp"; die "$EX_ERR" "can't write $f"; }
}

_ready() {   # [nohandshake]
  command -v curl >/dev/null 2>&1 || die "$EX_ERR" "curl is required but not installed."
  command -v jq   >/dev/null 2>&1 || die "$EX_ERR" "jq is required but not installed."
  URL="${URL%/}"
  case "$URL" in http://*|https://*) : ;; *) die "$EX_USAGE" "JSW_URL must be an http(s) URL (got '$URL')" ;; esac
  # JSW-101: a token handed in JSW_TOKEN (a job's manager run's) goes only to the app that handed it, JSW_URL: --url
  # can't send it to another host.
  local own="${JSW_URL:-http://127.0.0.1:8590}"
  if [ -n "${JSW_TOKEN:-}" ] && [ "$URL" != "${own%/}" ]; then
    die "$EX_USAGE" "JSW_TOKEN goes only to JSW_URL (${own%/}), never to --url $URL"
  fi
  RESP_FILE=$(mktemp "${TMPDIR:-/tmp}/jsw-resp.XXXXXX")
  HDR_FILE=$(mktemp "${TMPDIR:-/tmp}/jsw-hdr.XXXXXX")    # mktemp: 0600, so the token never sits in argv
  BODY_FILE=$(mktemp "${TMPDIR:-/tmp}/jsw-body.XXXXXX")
  RHDR_FILE=$(mktemp "${TMPDIR:-/tmp}/jsw-rhdr.XXXXXX")
  trap '_say_end; rm -f "$RESP_FILE" "$HDR_FILE" "$BODY_FILE" "$RHDR_FILE"' EXIT
  _TOKEN="${JSW_TOKEN:-}"
  local f conv
  conv=$(_conversation) || exit $?
  f=$(_token_file) || exit $?
  if [ -z "$_TOKEN" ] && [ -f "$f" ]; then _TOKEN=$(jq -r '.token // empty' "$f" 2>/dev/null); fi
  [ "$cmd" = login ] && _TOKEN=""   # a login is nobody yet: the token it replaces isn't sent
  : > "$HDR_FILE"
  [ -n "$_TOKEN" ] && printf 'Authorization: Bearer %s\n' "$_TOKEN" >> "$HDR_FILE"
  [ -n "$conv" ] && printf 'X-Jsw-Conversation: %s\n' "$conv" >> "$HDR_FILE"
  [ "${1-}" = nohandshake ] || _handshake
}

# What the app says on an answer beside its body, said once, after the command: the session is near its end
# (X-Jsw-Ends-In, seconds); to the live lead, the user changed open threads and it hasn't confirmed reading that (X-Jsw-Threads-Changed, how many).
_say_end() {
  local line s="" n=""
  [ -f "$RHDR_FILE" ] || return 0
  while IFS= read -r line; do   # no process of its own: it runs at the end of every command
    case "$line" in [Xx]-[Jj][Ss][Ww]-[Ee][Nn][Dd][Ss]-[Ii][Nn]:*) s=${line#*:}; s=${s//[^0-9]/} ;;
      [Xx]-[Jj][Ss][Ww]-[Tt][Hh][Rr][Ee][Aa][Dd][Ss]-[Cc][Hh][Aa][Nn][Gg][Ee][Dd]:*) n=${line#*:}; n=${n//[^0-9]/} ;;
    esac
  done <"$RHDR_FILE"
  [ -z "$n" ] || printf 'jsw: the user changed the open threads (%s not confirmed read): jsw lead thread list shows them under changed; go by them, then confirm them, jsw lead thread read N...\n' "$n" >&2
  [ -n "$s" ] || return 0
  printf 'jsw: this session ends in %s min: ask again in time, jsw login --request --again\n' "$(( s / 60 ))" >&2
}

# ─── transport: the one curl choke point ────────────────────────────────────

# _request METHOD PATH [BODY] [MAX_SECONDS] — the answer in $RESP_FILE, $HTTP_CODE; a semantic exit code.
HTTP_CODE="" LATE_SAID=""   # LATE_SAID: that the app gave no answer in time, in words, also where _QUIET keeps it off stderr
_request() {
  local method=$1 path=$2 body=${3-} max=${4:-60} rc
  local -a c=(curl -sS --max-time "$max" -H "Accept: application/json" -H @"$HDR_FILE"
              -D "$RHDR_FILE" -X "$method" -o "$RESP_FILE" -w '%{http_code} %{time_connect}')
  if [ -n "$body" ]; then
    printf '%s' "$body" > "$BODY_FILE"
    c+=(-H "Content-Type: application/json" --data-binary @"$BODY_FILE")
  fi
  HTTP_CODE=$("${c[@]}" "$URL$path" 2>/dev/null); rc=$?
  # a time limit with no connection made is nobody there; with one, an app that has the question (JSW-179)
  case "$rc:${HTTP_CODE#* }" in 28:*[1-9]*) rc=late ;; esac
  HTTP_CODE=${HTTP_CODE%% *}
  case "$rc" in
    0) : ;;
    6|7|28) printf 'jsw: no app answers at %s (curl exit %s): start it (./stack start), or set JSW_URL\n' "$URL" "$rc" >&2
            return "$EX_UNREACHABLE" ;;
    late|52|56)
            if [ "$rc" = late ]; then LATE_SAID="the app at $URL didn't answer in time ($max s), on $method $path"
            else LATE_SAID="the app at $URL broke off without an answer (curl exit $rc), on $method $path"; fi
            [ -n "${_QUIET:-}" ] || printf 'jsw: %s\n' "$LATE_SAID" >&2
            return "$EX_LATE" ;;
    *) printf 'jsw: transport error (curl exit %s) on %s %s\n' "$rc" "$method" "$path" >&2; return "$EX_ERR" ;;
  esac
  case "$HTTP_CODE" in
    2??) return "$EX_OK" ;;
    401) _fail "$EX_AUTH" ;;
    404) _fail "$EX_NOTFOUND" ;;
    400|403|405|409|422|429) _fail "$EX_REFUSED" ;;
    *) _fail "$EX_ERR" ;;
  esac
}

# The app's reason: {"error": …}, a DRF field error ({"field": ["…"]}), else the status.
_reason() {
  jq -r 'if type == "object" then (.error // .detail // (to_entries | map("\(.key): \(.value
          | if type == "array" then map(tostring) | join(" ") else tostring end)") | join("; ")))
         else tostring end' "$RESP_FILE" 2>/dev/null | head -c 8000   # a refusal may show a whole thread, in letters of 2 bytes or more
}
_is_json() { jq -e . "$RESP_FILE" >/dev/null 2>&1; }
_fail() {
  local why; why=$(_reason)
  [ -n "$why" ] || why="HTTP $HTTP_CODE"
  [ "$1" = "$EX_AUTH" ] && why="$why (ask the user to sign you in: jsw login --request$(_had && printf ' --again'), and show them its link; the lead: a new lead conversation in Settings → Lead)"
  [ "$HTTP_CODE" = 403 ] && [ -z "$_TOKEN" ] && [ "$cmd" != login ] && why="$why (no token: jsw login --request)"
  [ -n "${_QUIET:-}" ] || printf 'jsw: %s\n' "$why" >&2
  return "$1"
}

# Whether this conversation has a manager's session to ask again for (its token file stays when the session ends).
_had() { local f; f=$(_token_file) && [ "$(jq -r '.session.role // empty' "$f" 2>/dev/null)" = manager ]; }

# _call METHOD PATH [BODY] [MAX] — _request, exiting with its code on any failure.
_call() { _request "$@" || exit $?; }
_out() { jq . "$RESP_FILE"; }
_enc() { jq -rn --arg v "$1" '$v|@uri'; }

_handshake() {
  local rc api events
  _request GET /status/version/ "" 10; rc=$?
  case "$rc" in
    0) : ;;
    "$EX_NOTFOUND") die "$EX_VERSION" "the app at $URL has no status/version/: it is older than this jsw (update the app)" ;;
    *) exit "$rc" ;;
  esac
  api=$(jq -r '.api // empty' "$RESP_FILE" 2>/dev/null); events=$(jq -r '.events // empty' "$RESP_FILE" 2>/dev/null)
  [ "$api" = "$JSW_API" ] || die "$EX_VERSION" "the app at $URL speaks API ${api:-?}, this jsw API $JSW_API: update the one that is behind"
  [ "$events" = "$JSW_EVENTS" ] || die "$EX_VERSION" "the app at $URL has events version ${events:-?}, this jsw $JSW_EVENTS: update the one that is behind"
  APP_VERSION=$(jq -c . "$RESP_FILE")
}

_read_file() {   # FILE ('-' = stdin) → stdout
  if [ "$1" = "-" ]; then cat; else [ -f "$1" ] || die "$EX_USAGE" "file not found: $1"; cat "$1"; fi
}

_seconds() {   # 90 | 90s | 10m | 2h → seconds
  [[ "$1" =~ ^([0-9]+)([smh]?)$ ]] || die "$EX_USAGE" "a duration is 90, 90s, 10m or 2h (got '$1')"
  case "${BASH_REMATCH[2]}" in
    m) printf '%s' $(( 10#${BASH_REMATCH[1]} * 60 )) ;;
    h) printf '%s' $(( 10#${BASH_REMATCH[1]} * 3600 )) ;;
    *) printf '%s' $(( 10#${BASH_REMATCH[1]} )) ;;
  esac
}

_int() { case "$2" in ''|*[!0-9]*) die "$EX_USAGE" "$1 must be a number (got '$2')" ;; esac; }

_project() {   # the backlog's project: --project, else JSW_PROJECT
  [ -n "$1" ] || [ -n "${JSW_PROJECT:-}" ] || die "$EX_USAGE" "name the project: --project SLUG (or JSW_PROJECT)"
  _enc "${1:-$JSW_PROJECT}"
}

_profile_id() {   # a worker profile's name → its id
  _call GET /api/v1/profiles/
  local id
  id=$(jq -r --arg n "$1" 'first(.profiles[] | select(.name == $n and (.retired | not)) | .id) // empty' "$RESP_FILE")
  [ -n "$id" ] || die "$EX_NOTFOUND" "no worker profile '$1': the profiles are $(jq -r '[.profiles[] | select(.retired | not) | .name] | join(", ")' "$RESP_FILE")"
  printf '%s' "$id"
}

# The station's teams (JSW-61), each role as {profile, model, effort}: a role with no profile is the built-in
# default's model and effort, profile null. `default` is the default team's name, null when the built-in applies.
_TEAMS_JQ='.builtin as $b | {station, roles,
  default: (first(.teams[] | select(.default) | .name) // null),
  teams: [.teams[] | {id, name, default, roles: (.roles | with_entries(.key as $r | .value |= (
    if . == null then {profile: null, model: $b[$r].model, effort: $b[$r].effort}
    else {profile: .name, model, effort} end)))}],
  builtin: $b}'

_team_id() {   # a team's name → its id
  _call GET /api/v1/teams/
  local id
  id=$(jq -r --arg n "$1" 'first(.teams[] | select(.name == $n) | .id) // empty' "$RESP_FILE")
  [ -n "$id" ] || die "$EX_NOTFOUND" "no team '$1': the teams are $(jq -r '[.teams[].name] | if length == 0 then "none (the built-in default applies)" else join(", ") end' "$RESP_FILE")"
  printf '%s' "$id"
}

# _newest_id QUERY — the newest event's id under these filters (0 with none): a cursor from now.
_newest_id() {
  local count
  _call GET "/api/v1/events/?limit=1&$1"
  count=$(jq -r '.count // 0' "$RESP_FILE")
  [ "$count" -gt 0 ] || { printf '0'; return; }
  _call GET "/api/v1/events/?limit=1&offset=$((count - 1))&$1"
  jq -r '.results[0].id // 0' "$RESP_FILE"
}

# ─── identity ───────────────────────────────────────────────────────────────

# Three ways in one verb: --request asks and ends (a Claude Code session can show a command's output only once it has
# ended), --wait waits for that request's answer, --code trades a start code.
cmd_login() {
  local code="" request=0 wait=0 again=0 web="" label="" scopes="" lane="" hours="" asked=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --request) request=1; shift; continue ;;
      --wait)    wait=1; shift; continue ;;
      --again)   again=1; asked=1; shift; continue ;;
    esac
    [ $# -ge 2 ] || usage
    case "$1" in
      --code)   code="$2" ;;
      --label)  label="$2"; asked=1 ;;
      --scopes) scopes="$2"; asked=1 ;;
      --lane)   lane="$2"; asked=1 ;;
      --hours)  _int --hours "$2"; hours="$2"; asked=1 ;;
      --web)    web="$2"; asked=1 ;;
      *) usage ;;
    esac
    shift 2
  done
  if [ -n "$code" ]; then
    [ "$request$wait" = 00 ] && [ -z "$asked" ] || usage
    # The exchange carries this conversation's id as every call does (X-Jsw-Conversation, _ready): the app binds the
    # session to it.
    _call POST /api/v1/agent/exchange/ "$(jq -nc --arg c "$code" '{code: $c}')"
    _signed_in
  elif [ "$request" = 1 ]; then
    _login_request
    [ "$wait" = 1 ] || { jq 'del(.secret, .until) + {next: "jsw login --wait"}' "$(_request_file)"; return; }
    jq -r '"jsw: open \(.link)\njsw: and allow it if the page shows the check code \(.check)"' "$(_request_file)" >&2
    _login_wait 1
  else
    [ "$wait" = 1 ] && [ -z "$asked" ] || usage
    _login_wait
  fi
}

# The token just answered ($RESP_FILE) is this conversation's file, whatever JSW_TOKEN held.
_signed_in() {
  local f conv
  conv=$(_conversation) || exit $?
  f=$(_token_file) || exit $?
  jq --arg u "$URL" --arg c "$conv" '{url: $u, conversation: $c, token: .token, session: .session}' "$RESP_FILE" | _keep "$f" || exit $?
  jq --arg f "$f" --arg c "$conv" '{session: .session, conversation: $c, token_file: $f}' "$RESP_FILE"
}

# The address the link is opened at: --web, JSW_WEB_URL, the one kept from before, else the app's own ($1).
_web() {
  local kept; kept=$(_web_file)
  [ -n "$web" ] || web="${JSW_WEB_URL:-}"
  if [ "$web" = app ]; then rm -f "$kept"; web=""
  elif [ -n "$web" ]; then printf '%s\n' "$web" | _keep "$kept" || exit $?
  elif [ -f "$kept" ]; then web=$(head -1 "$kept")
  fi
  [ -n "$web" ] || web=$1
  web=${web%/}
}

# login --request: cmd_login's options. The request, its link and its secret in this conversation's request file.
_login_request() {
  local f conv body='{}' had at="${web:-${JSW_WEB_URL:-}}"
  [ -z "$at" ] || [ "$at" = app ] || [[ "$at" =~ ^https?://[^/[:space:]]+(/[^[:space:]]*)?$ ]] \
    || die "$EX_USAGE" "--web (JSW_WEB_URL) is the app's address in the user's browser, an http(s) URL, or 'app' (got '$at')"
  conv=$(_conversation) || exit $?
  f=$(_request_file) || exit $?
  if [ "$again" = 1 ]; then
    had=$(_token_file) || exit $?
    _had || die "$EX_NOTFOUND" "this conversation had no manager's session at $URL to ask again for: jsw login --request --scopes … (the lead: a new lead conversation in Settings → Lead)"
    # Its life in hours, from its own times (ISO 8601, UTC, fractions dropped).
    body=$(jq -c 'def t: sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z") | fromdateiso8601;
      .session | {again: true, label: .label, scopes, lane, hours: ([(((.expires_at | t) - (.created | t)) / 3600 | round), 1] | max)}' "$had") \
      || die "$EX_ERR" "can't read what $had says this conversation had: ask with --scopes …"
  fi
  body=$(jq -c --arg l "$label" --arg s "$scopes" --arg k "$lane" --arg h "$hours" '
    def words: [splits("[\\s,]+") | select(. != "")];
    . + (if $l != "" then {label: $l} else {} end) + (if $s != "" then {scopes: ($s | words)} else {} end)
      + (if $k != "" then {lane: ($k | words)} else {} end) + (if $h != "" then {hours: ($h | tonumber)} else {} end)' <<<"$body")
  # Its own request from before, still waiting: the new one takes its place, or the user would see two.
  if [ -f "$f" ]; then body=$(jq -c --slurpfile was "$f" '. + {replaces: $was[0].secret}' <<<"$body"); fi
  _call POST /api/v1/agent/requests/ "$body"
  _web "$(jq -r '.request.web' "$RESP_FILE")"
  jq --arg w "$web" --arg c "$conv" --argjson now "$(date +%s)" '.secret as $s | .request
    | {link: ($w + .path), check, label: .label, scopes, lane, hours, left_out, minutes, expires_at, conversation: $c, request: .id,
       secret: $s, until: ($now + .minutes * 60)}' "$RESP_FILE" | _keep "$f" || exit $?
}

# FILE TAKE: a request that is over is forgotten, but only while the file is still its own ({secret}, as a wait read it):
# the conversation may have asked again meanwhile, and the newer request's secret is nowhere else. 1: it is another's.
_drop_request() {
  [ -f "$1" ] || return 0
  [ "$(jq -c '{secret}' "$1" 2>/dev/null)" = "$2" ] || return 1
  rm -f "$1"
}

# login --wait: the answer to this conversation's request, then its token. The secret goes in the calls' bodies, from
# the file, never on a command line. The app gone, restarting or too busy, or a connection lost: tried again until the request
# would have ended; the wait itself never carries the token, so nothing is lost with it.
_login_wait() {   # [1: the handshake is done]
  local f until rc said="" ask take state shook="${1-}"
  f=$(_request_file) || exit $?
  [ -f "$f" ] || die "$EX_NOTFOUND" "no sign-in request of this conversation waits: jsw login --request makes one"
  until=$(jq -r '.until + 150' "$f")   # past the app's own end and its grace for collecting
  ask=$(jq -c '{secret, wait: 25}' "$f"); take=$(jq -c '{secret}' "$f")
  while :; do
    rc=0; state=""
    if [ -z "$shook" ]; then
      ( _handshake ) 2>/dev/null; rc=$?
      [ "$rc" != "$EX_VERSION" ] || _handshake   # said, and the end: waiting mends no version
      [ "$rc" != 0 ] || shook=1
    fi
    if [ "$rc" = 0 ]; then
      _QUIET=1; _request POST /api/v1/agent/requests/state/ "$ask" 40 2>/dev/null; rc=$?; _QUIET=""
      state=$(jq -r '.state // empty' "$RESP_FILE" 2>/dev/null)
    fi
    if [ "$rc" = 0 ] && [ "$state" = allowed ]; then
      state=collecting
      _QUIET=1; _request POST /api/v1/agent/requests/collect/ "$take" 2>/dev/null; rc=$?; _QUIET=""
      if [ "$rc" = 0 ]; then _signed_in; _drop_request "$f" "$take"; return; fi
      [ "$HTTP_CODE" = 409 ] && continue   # answered or ended meanwhile: the state says which
    fi
    [ "$HTTP_CODE" = 429 ] && rc=$EX_UNREACHABLE   # too many waits at once: later
    case "$rc:$state" in
      0:pending) continue ;;
      0:denied) _drop_request "$f" "$take"; die "$EX_DENIED" "the user denied the sign-in: go on without the app, or ask them what they want" ;;
      0:ended) _drop_request "$f" "$take" || die "$EX_ENDED" "this conversation asked again, and the newer request took this one's place: jsw login --wait waits for it"
        die "$EX_ENDED" "the sign-in request ended with no answer (each waits 10 minutes): jsw login --request makes another, when the user is there" ;;
      0:collected) _drop_request "$f" "$take"; die "$EX_REFUSED" "the request's token was handed over already, once: if it didn't get here (a connection lost at that moment), ask again, jsw login --request" ;;
      "$EX_NOTFOUND":*) _drop_request "$f" "$take"; die "$EX_NOTFOUND" "the app at $URL doesn't know this request: jsw login --request makes another" ;;
      "$EX_REFUSED":*) _drop_request "$f" "$take"; _fail "$rc"; exit "$rc" ;;
    esac
    [ "$(date +%s)" -lt "$until" ] || { _drop_request "$f" "$take"; die "$EX_UNREACHABLE" "the app at $URL didn't answer until the request had ended: once it does, jsw login --request makes another"; }
    [ -n "$said" ] || printf 'jsw: the app at %s does not answer now: still waiting for the sign-in\n' "$URL" >&2
    said=1
    sleep "${JSW_LOGIN_RETRY_S:-3}"
  done
}

# Only this conversation's token: another conversation's file is its own.
cmd_logout() {
  local f conv
  conv=$(_conversation) || exit $?
  f=$(_token_file) || exit $?
  rm -f "$f" "$(_request_file)"
  jq -n --arg u "$URL" --arg c "$conv" --arg f "$f" '{logged_out: $u, conversation: $c, token_file: $f}'
}

# ─── runs ───────────────────────────────────────────────────────────────────

cmd_run() {
  local kind="${1-}"; shift || true
  case "$kind" in
    show) [ $# -eq 1 ] || usage; _int RUN "$1"; _call GET "/api/v1/runs/$1/"; _out; return ;;
    cancel) cmd_run_cancel "$@"; return ;;
    resume) cmd_run_resume "$@"; return ;;
    relink) cmd_run_relink "$@"; return ;;
    executor|reviewer) : ;;
    *) usage ;;
  esac
  [ $# -ge 1 ] || usage
  local key="$1"; shift
  local note_file="" mode="" profile="" note="" anyway="" slug prev how refused instance pid
  while [ $# -gt 0 ]; do
    case "$1" in
      --note)    note_file="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
      --revise)  [ -z "$mode" ] || usage; mode=revise; shift ;;
      --fresh)   [ -z "$mode" ] || usage; mode=fresh; shift ;;
      --anyway)  anyway=1; shift ;;
      --profile) profile="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
      *) usage ;;
    esac
  done
  if [ -n "$note_file" ]; then note=$(_read_file "$note_file") || exit $?; fi
  [ -z "$anyway" ] || [ "$mode" = revise ] || die "$EX_USAGE" "--anyway goes with --revise: resume a session that has little room left"
  [ "$mode" = revise ] && [ -n "$profile" ] && die "$EX_USAGE" "a revision keeps its run's profile: --profile goes with a new run"
  _call GET "/api/v1/issues/$(_enc "$key")/work/"
  slug=$(jq -r '.project.slug' "$RESP_FILE")
  prev=$(jq -c --arg k "$kind" '.runs[$k][0] // null' "$RESP_FILE")
  instance=$(jq -r '.shown // empty' "$RESP_FILE")
  # Whether its conversation goes on, and how, is the app's to say (JSW-177: the run's go_on, {from, how, refused}, null while
  # it is under way), never judged here.
  how=$(jq -r '.go_on.how // empty' <<<"$prev"); refused=$(jq -r '.go_on.refused // empty' <<<"$prev")
  refused=${refused//start a fresh run/start a fresh run (--fresh)}  # the app's words for this very verb: its flag named

  if [ "$mode" = revise ]; then
    [ "$prev" != null ] || die "$EX_REFUSED" "$key has no $kind run to revise: run it without --revise"
    [ -n "$how" ] || die "$EX_REFUSED" "$kind run $(jq -r .id <<<"$prev") of $key is $(jq -r .status <<<"$prev"): it is under way"
    [ -z "$refused" ] || die "$EX_REFUSED" "$refused"
    [ "$how" != start ] || die "$EX_REFUSED" "$kind run $(jq -r .id <<<"$prev") of $key ended before it had a conversation, and none before it had one: run it without --revise"
    [ -n "$(printf '%s' "$note" | tr -d '[:space:]')" ] || die "$EX_USAGE" "a revision needs --note FILE: what to change"
    _call POST "/api/v1/projects/$(_enc "$slug")/runs/$(jq -r .id <<<"$prev")/revise/" "$(jq -nc --arg n "$note" --arg a "$anyway" '{note: $n} + (if $a == "" then {} else {anyway: true} end)')"
    _out; return
  fi

  # Neither flag, and the latest run left a session to go on with: the choice is the caller's, with what each costs (JSW-38).
  if [ -z "$mode" ] && [ -n "$how" ] && [ "$how" != start ]; then
    [ -z "$refused" ] || [ "$(jq -r '.room.state // ""' <<<"$prev")" = none ] || die "$EX_REFUSED" "$refused"
    jq --arg now "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '
      .followup as $f | ($f.warm_until // "") as $w
      | ($w != "" and ($w | sub("\\.[0-9]+"; "") | sub("\\+00:00$"; "Z")) > $now) as $warm
      | {choose: (if .room.state == "none" then ["fresh"] elif .go_on.how == "changes" then ["revise", "fresh"] else ["resume", "revise", "fresh"] end),
         go_on, room: (.room // null), run: .id, kind, status, outcome, session_id, warm: $warm, warm_until: $f.warm_until,
         context: $f.context, model: $f.model,
         revise_first_usd: (if $f.estimates then (if $warm then $f.estimates.resume.first_warm else $f.estimates.resume.first_cold end) else null end),
         revise_per_turn_usd: ($f.estimates.resume.per_turn // null),
         fresh_start_usd: (if $f.estimates then $f.estimates.fresh.first + $f.estimates.fresh.rediscovery else null end),
         fresh_per_turn_usd: ($f.estimates.fresh.per_turn // null), window_k_usd: $f.window_k_usd}' <<<"$prev" > "$BODY_FILE"
    cat "$BODY_FILE"
    case "$(jq -r '.room.state // ""' "$BODY_FILE")" in
      none) die "$EX_REFUSED" "$kind run $(jq -r .run "$BODY_FILE") of $key is at its context limit: say --fresh for a new run, with its report (jsw run show $(jq -r .run "$BODY_FILE")) as the note" ;;
      little) die "$EX_REFUSED" "$kind run $(jq -r .run "$BODY_FILE") of $key has little room left ($(jq -r '"\(.room.context) of its \(.room.limit) tokens"' "$BODY_FILE")): say --fresh for a new run, with its report (jsw run show $(jq -r .run "$BODY_FILE")) as the note, or --revise --anyway --note FILE to resume it all the same" ;;
    esac
    [ "$how" = changes ] || die "$EX_REFUSED" "$kind run $(jq -r .run "$BODY_FILE") of $key stopped ($(jq -r 'if .go_on.how == "resume" then "on the usage limit" elif .status == "done" then "what was asked after it never started" else .status end' "$BODY_FILE")) and its session can go on: jsw run resume $(jq -r .run "$BODY_FILE") [--note FILE], or --revise --note FILE, or --fresh for a new run"
    die "$EX_REFUSED" "$kind run $(jq -r .run "$BODY_FILE") of $key ended with a session ($(jq -r 'if .warm then "cache warm until \(.warm_until)" else "cache cold" end' "$BODY_FILE")): say --revise --note FILE to resume it, or --fresh for a new run"
  fi

  [ -n "$instance" ] || die "$EX_NOTFOUND" "$key has no instance: its runs work in its worktree's instance (the Instances tab lists them)"
  local body
  body=$(jq -nc --arg k "$kind" --arg n "$note" '{kind: $k, note: $n}')
  if [ -n "$profile" ]; then pid=$(_profile_id "$profile") || exit $?; body=$(jq -c --argjson p "$pid" '. + {profile: $p}' <<<"$body"); fi
  _call POST "/api/v1/projects/$(_enc "$slug")/instances/$instance/runs/" "$body"
  _out
}

cmd_runs() {
  [ "${1-}" = cost ] || usage; shift
  [ $# -ge 1 ] || usage
  local r k rows="[]"
  for r in "$@"; do _int RUN "$r"; done
  _call GET /api/v1/prices/
  k=$(jq -c '.window_k_usd // null' "$RESP_FILE")
  for r in "$@"; do
    _call GET "/api/v1/runs/$r/"
    rows=$(jq -c --argjson rows "$rows" --argjson k "$k" '$rows + [{id, kind, status, issue_key, outcome,
      own_cost_usd, session_cost_usd, tokens_cost_usd, cache_missed,
      window_share_pct: (if $k and $k > 0 and .own_cost_usd != null then ((.own_cost_usd / $k * 100 | round) / 100) else null end)}]' "$RESP_FILE")
  done
  # Unmeasured is not zero: the total is the measured runs', and the others are named.
  jq -n --argjson rows "$rows" --argjson k "$k" '{runs: $rows, window_k_usd: $k,
    own_cost_usd: ([$rows[] | .own_cost_usd | select(. != null)] | add),
    window_share_pct: (if $k and $k > 0 then ([$rows[] | .window_share_pct | select(. != null)] | add) else null end),
    unmeasured: [$rows[] | select(.own_cost_usd == null) | .id]}'
}

# wait: the wake rule of the old watch-events.sh, on the app's long-poll — any change of these runs (a run's
# status, a new ask, an ask's answer), never "an ask is already pending" (away-run-log-01 W1). --until ask: a new
# ask, or the run's end (a run that ended never asks); --until end: a run's end. A notice (NOTICE) wakes every form: it is
# for whoever watches the run to decide on, and each comes once or twice in a run's life. The cursor is taken before the runs
# are read, so nothing between the two is missed; `after` in the answer is the next wait's --after.
#
# --mine (JSW-111), instead of RUN…: every run of the calling agent session's own (a lead's: every lead session's, the
# seat, so a new lead watches what earlier leads left running, JSW-115) (GET agent/runs/: the ones its token
# queued, and the revisions, resumes and QA runs that carry them on), live or with an event after the cursor, so an end
# between two waits is still read, from its event: each answer's `after` is past what it reported, so a run that ended
# is answered once and the next wait goes on to the others. The set is read at the start, on every round, and again
# when a round brings an event of a run outside it, so a run queued during the wait joins it. The session's own
# run.queued (by_agent_session itself) doesn't wake it; a run queued on its behalf (the user's resume of its run) does.
# No run of its own and nothing pending (a story's Start, an executor's QA not queued yet): "idle", at once.
# Its landings too (JSW-116; agent/runs/'s `landings`: the ones it asked for with merge, and the user's on an issue one
# of its runs worked), by the same rules: a landing's end is landing.finished (done, failed, paused) or .cancelled, its
# own landing.queued doesn't wake it, and a landing woken on is the answer's `landing` (its `run` null).
#
# --landing KEY|ID (JSW-116), instead: one landing (a KEY: the issue's latest, from GET issues/KEY/work/), read from
# GET landings/<id>/. A landing that has ended answers "end" at once, whatever --until says (the default change too:
# it has no event left to wait for). Else --until end (a landing never asks: no --until ask) on its landing.finished
# or .cancelled; --until change on any of its events (each landing.step). An issue's latest landing may be one from long
# before: a KEY says on stderr which it is and when it was asked for. After `merge` wasn't confirmed, --queued-after N (the
# newest landing.queued event before the question) takes only one queued since, and waits for it while there is none.
#
# A wait that fails once its cursor is taken (the app gone, a failed read) still prints {"woke": "error", after, runs}
# on stdout, with the failure's exit code and its reason on stderr: `after` is where the next wait starts, so nothing
# that happened meanwhile is skipped.
LANDING_END='^landing\.(finished|cancelled)$'
NOTICE='^(setup_)?run\.(over_time|context_high|context_limit)$'
cmd_wait() {
  local until=change timeout=600 after="" runs=() mine=0 landing="" newer="" me=null r status deadline left w hit next types
  while [ $# -gt 0 ]; do
    case "$1" in
      --until)   until="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
      --timeout) timeout=$(_seconds "${2-}") || exit $?; [ $# -ge 2 ] || usage; shift 2 ;;
      --after)   after="${2-}"; _int --after "$after"; [ $# -ge 2 ] || usage; shift 2 ;;
      --mine)    mine=1; shift ;;
      --landing) landing="${2-}"; [ $# -ge 2 ] && [ -n "$landing" ] || usage; shift 2 ;;
      --queued-after) newer="${2-}"; _int --queued-after "$newer"; [ $# -ge 2 ] || usage; shift 2 ;;
      -*) usage ;;
      *) _int RUN "$1"; runs+=("$1"); shift ;;
    esac
  done
  [ -z "$newer" ] || [ -n "$landing" ] && ! [[ -n "$newer" && "$landing" =~ ^[0-9]+$ ]] \
    || die "$EX_USAGE" "--queued-after goes with wait --landing KEY: only a landing of the issue queued after that event"
  if [ -n "$landing" ]; then
    [ "$mine" = 0 ] && [ ${#runs[@]} -eq 0 ] \
      || die "$EX_USAGE" "wait: --landing, --mine and RUN… are exclusive (--landing watches one landing)"
    _wait_landing; return
  fi
  if [ "$mine" = 1 ]; then
    [ ${#runs[@]} -eq 0 ] || die "$EX_USAGE" "wait: --mine and RUN… are exclusive (--mine watches every run of this session's own; RUN… the runs named)"
  else
    [ ${#runs[@]} -ge 1 ] || usage
    ids=$(printf '%s\n' "${runs[@]}" | jq -sc 'map(tonumber)')
  fi
  case "$until" in ask|end|change) : ;; *) die "$EX_USAGE" "--until is ask, end or change" ;; esac
  types=$WAIT_TYPES
  [ "$mine" = 1 ] && types="$WAIT_TYPES,landing.*"
  [ -n "$after" ] || { after=$(_newest_id "types=$(_enc "$types")") || exit $?; }
  # From here on, a failure says the cursor it had (_wfail).
  if [ "$mine" = 1 ]; then
    _mine "$after" || _wfail $?
    ids=$MINE_IDS; lids=$MINE_LANDINGS; me=$MINE_ME
    _idle_now && { _idle "$after"; return; }
  else
    # The runs named: one that ended answers at once (--until end|ask). Not under --mine, where an ended run is in the
    # set only for its events after the cursor, which the long-poll reads (and moves the cursor past).
    for r in "${runs[@]}"; do
      _request GET "/api/v1/runs/$r/" || _wfail $?
      status=$(jq -r .status "$RESP_FILE")
      if [ "$until" != change ] && [ "$status" != queued ] && [ "$status" != running ]; then
        jq --argjson a "$after" --argjson ids "$ids" '{woke: "end", event: null, run: ., ask: null, landing: null,
          after: $a, runs: $ids, landings: []}' "$RESP_FILE"; return
      fi
    done
  fi
  deadline=$(( $(date +%s) + timeout ))
  local first=1
  while :; do
    left=$(( deadline - $(date +%s) ))
    if [ "$left" -le 0 ]; then
      _woke timeout; return
    fi
    if [ "$mine" = 1 ] && [ "$first" = 0 ]; then
      _mine "$after" || _wfail $?
      ids=$MINE_IDS; lids=$MINE_LANDINGS
      _idle_now && { _idle "$after"; return; }
    fi
    first=0
    w=$(( left < LONGPOLL_S ? left : LONGPOLL_S ))
    _request GET "/api/v1/events/?types=$(_enc "$types")&after=$after&limit=200&wait=$w" "" $(( w + 30 )) || _wfail $?
    # An event of a run or a landing outside the set: read the set again from the same cursor, then judge the same page.
    if [ "$mine" = 1 ] && jq -e --argjson ids "$ids" --argjson lids "$lids" 'any(.results[];
         if .subject_type == "Landing" then (.subject_id as $l | any($lids[]; . == $l) | not)
         else (if .subject_type == "Run" then .subject_id else .payload.run end) as $r
              | $r != null and (any($ids[]; . == $r) | not) end)' "$RESP_FILE" >/dev/null; then
      cp "$RESP_FILE" "$BODY_FILE"
      _mine "$after" || _wfail $?
      ids=$MINE_IDS; lids=$MINE_LANDINGS
      cp "$BODY_FILE" "$RESP_FILE"
    fi
    hit=$(jq -c --argjson ids "$ids" --argjson lids "$lids" --argjson me "$me" --arg until "$until" --arg lend "$LANDING_END" --arg notice "$NOTICE" '
      first(.results[] | select(
        ((.subject_type == "Run" and (.subject_id as $s | any($ids[]; . == $s)))
          or ((.type | startswith("ask.")) and (.payload.run as $r | any($ids[]; . == $r)))
          or (.subject_type == "Landing" and (.subject_id as $s | any($lids[]; . == $s))))
        and ($me == null or ((.type | test("^((setup_)?run|landing)\\.queued$")) and .payload.by_agent_session == $me | not))
        and ($until == "change"
          or (.type | test("^(setup_)?run\\.(finished|cancelled)$"))
          or (.type | test($lend))
          or (.type | test($notice))
          or ($until == "ask" and .type == "ask.created")))) // empty' "$RESP_FILE")
    if [ -n "$hit" ]; then
      next=$(jq -r .id <<<"$hit")
      if [ "$(jq -r .subject_type <<<"$hit")" = Landing ]; then
        _request GET "/api/v1/landings/$(jq -r .subject_id <<<"$hit")/" || _wfail $?   # failed: read again next time
        _woke_landing "$hit" "$next"; return
      fi
      r=$(jq -r 'if .subject_type == "Run" then .subject_id else .payload.run end' <<<"$hit")
      _request GET "/api/v1/runs/$r/" || _wfail $?   # failed: the cursor stays before the hit, so it is read again
      jq --argjson e "$hit" --argjson a "$next" --argjson ids "$ids" --argjson lids "$lids" --arg until "$until" --arg notice "$NOTICE" '{
        woke: (if ($e.type | startswith("ask.created")) and $until != "end" then "ask"
               elif ($e.type | test("^(setup_)?run\\.(finished|cancelled)$")) then "end"
               elif ($e.type | test($notice)) then "notice" else "change" end),
        event: $e, run: ., ask: (if $e.subject_type == "RunAsk" then first(.asks[] | select(.id == $e.subject_id)) // null else null end),
        landing: null, after: $a, runs: $ids, landings: $lids}' "$RESP_FILE"
      return
    fi
    after=$(jq -r --argjson a "$after" '[.results[].id] | max // $a' "$RESP_FILE")
  done
}

# _landing_since KEY EVENT DEADLINE — the newest landing of KEY queued after that event, waited for until the deadline: its id
# in LANDING_ID; 1 when there was none (LANDING_ID empty).
LANDING_ID=""
_landing_since() {
  local cur=$2 left w
  LANDING_ID=""
  while :; do
    left=$(( $3 - $(date +%s) )); [ "$left" -gt 0 ] || left=0
    w=$(( left < LONGPOLL_S ? left : LONGPOLL_S ))
    _request GET "/api/v1/events/?types=landing.queued&after=$cur&limit=200&wait=$w" "" $(( w + 30 )) || _wfail $?
    LANDING_ID=$(jq -r --arg k "$1" '[.results[] | select(.payload.key == $k) | .subject_id] | last // empty' "$RESP_FILE")
    [ -z "$LANDING_ID" ] || return 0
    [ "$left" -gt 0 ] || return 1
    cur=$(jq -r --argjson a "$cur" '[.results[].id] | max // $a' "$RESP_FILE")
  done
}

# wait --landing: cmd_wait's until, timeout, after, landing (KEY or ID) and newer (--queued-after). One landing, its own events only.
_wait_landing() {
  local id status deadline left w hit next q
  deadline=$(( $(date +%s) + timeout ))
  case "$until" in end|change) : ;; *) die "$EX_USAGE" "wait --landing: --until is end or change (a landing never asks)" ;; esac
  if [[ "$landing" =~ ^[0-9]+$ ]]; then
    id=$landing
  elif [ -n "$newer" ]; then
    [ -n "$after" ] || after=$newer
    if ! _landing_since "$landing" "$newer" "$deadline"; then
      printf 'jsw: no landing of %s has been queued since you asked (event %s)\n' "$landing" "$newer" >&2
      _woke timeout; return
    fi
    id=$LANDING_ID
  else
    _call GET "/api/v1/issues/$(_enc "$landing")/work/"
    id=$(jq -r '.landings[0].id // empty' "$RESP_FILE")
    [ -n "$id" ] || die "$EX_NOTFOUND" "$landing has no landing (jsw merge $landing queues one)"
    jq -r --arg k "$landing" '.landings[0] | "jsw: \($k)\u0027s latest landing is \(.id), asked for at \(.created // "a time the app does not say")"' "$RESP_FILE" >&2
  fi
  lids="[$id]"
  q="types=$(_enc "landing.*")&subject=$(_enc "Landing:$id")"
  # The cursor: the newest landing event of any landing, so it is past every event this landing had before the read.
  [ -n "$after" ] || { after=$(_newest_id "types=$(_enc "landing.*")") || exit $?; }
  _request GET "/api/v1/landings/$id/" || _wfail $?
  status=$(jq -r .status "$RESP_FILE")
  # Ended: at once, whatever --until says (an ended landing has no event left to wait for).
  if [ "$status" != queued ] && [ "$status" != running ]; then
    _woke_landing null "$after"; return
  fi
  while :; do
    left=$(( deadline - $(date +%s) ))
    [ "$left" -gt 0 ] || { _woke timeout; return; }
    w=$(( left < LONGPOLL_S ? left : LONGPOLL_S ))
    _request GET "/api/v1/events/?$q&after=$after&limit=200&wait=$w" "" $(( w + 30 )) || _wfail $?
    hit=$(jq -c --arg until "$until" --arg lend "$LANDING_END" '
      first(.results[] | select($until == "change" or (.type | test($lend)))) // empty' "$RESP_FILE")
    if [ -n "$hit" ]; then
      next=$(jq -r .id <<<"$hit")
      _request GET "/api/v1/landings/$id/" || _wfail $?
      _woke_landing "$hit" "$next"; return
    fi
    after=$(jq -r --argjson a "$after" '[.results[].id] | max // $a' "$RESP_FILE")
  done
}

# _woke_landing EVENT AFTER — the landing in $RESP_FILE woke the wait (EVENT null: it had ended when the wait began).
_woke_landing() {
  jq --argjson e "$1" --argjson a "$2" --argjson ids "$ids" --argjson lids "$lids" --arg lend "$LANDING_END" '{
    woke: (if $e == null or ($e.type | test($lend)) then "end" else "change" end),
    event: $e, run: null, ask: null, landing: ., after: $a, runs: $ids, landings: $lids}' "$RESP_FILE"
}

# _woke REASON — a wake with nothing to show (timeout): the cursor and the sets.
_woke() {
  jq -n --arg w "$1" --argjson a "$after" --argjson ids "$ids" --argjson lids "$lids" \
    '{woke: $w, event: null, run: null, ask: null, landing: null, after: $a, runs: $ids, landings: $lids}'
}

# _mine AFTER — the calling session's runs to watch (GET agent/runs/, JSW-111): MINE_IDS (a JSON list), MINE_ME (its
# session's id), MINE_PENDING (how many runs it caused are about to be queued), MINE_LANDINGS (its landings' ids,
# JSW-116; [] from an app before them). Its exit code on a failure, the reason on stderr; an app from before it answers
# 404: said as such, never as "no such run".
MINE_IDS="[]"; MINE_ME=null; MINE_PENDING=0; MINE_LANDINGS="[]"
ids="[]"; lids="[]"   # cmd_wait's sets: the runs and the landings it watches
_mine() {
  local rc
  _QUIET=1; _request GET "/api/v1/agent/runs/?live=1&after=$1"; rc=$?; _QUIET=""
  case "$rc" in
    0) : ;;
    "$EX_NOTFOUND") printf 'jsw: the app at %s has no agent/runs/: it is older than wait --mine (JSW-111); update it, or name the runs (wait RUN…)\n' "$URL" >&2
                    return "$rc" ;;
    "$EX_LATE") printf 'jsw: %s\n' "$LATE_SAID" >&2; return "$rc" ;;
    *) case "$HTTP_CODE" in ""|000) : ;; *) _fail "$rc" ;; esac; return "$rc" ;;
  esac
  MINE_IDS=$(jq -c '[.runs[].id]' "$RESP_FILE"); MINE_ME=$(jq -c '.session.id // null' "$RESP_FILE")
  MINE_PENDING=$(jq -r '.pending // [] | length' "$RESP_FILE")
  MINE_LANDINGS=$(jq -c '[(.landings // [])[].id]' "$RESP_FILE")
}

_idle_now() { [ "$ids" = "[]" ] && [ "$lids" = "[]" ] && [ "$MINE_PENDING" = 0 ]; }   # cmd_wait's sets, as _mine last read them
_idle() { jq -n --argjson a "$1" '{woke: "idle", event: null, run: null, ask: null, landing: null, after: $a, runs: [], landings: []}'; }
# A wait that failed: the cursor it had (cmd_wait's after and sets), so the next one misses nothing; then its exit code.
_wfail() {
  jq -n --argjson a "$after" --argjson ids "$ids" --argjson lids "$lids" \
    '{woke: "error", event: null, run: null, ask: null, landing: null, after: $a, runs: $ids, landings: $lids}'
  exit "$1"
}

# ─── asks ───────────────────────────────────────────────────────────────────

cmd_ask() {
  [ "${1-}" = answer ] || usage; shift
  [ $# -ge 1 ] || usage
  local id="$1"; shift; _int ASK "$id"
  local recommended=0 options=() o run slug ask answers n relayed=0 decide="" note="" kind
  while [ $# -gt 0 ]; do
    case "$1" in
      --option)      [ $# -ge 2 ] || usage; options+=("$2"); [ $# -ge 2 ] || usage; shift 2 ;;
      --recommended) recommended=1; shift ;;
      --relayed)     relayed=1; shift ;;
      --allow)       [ -z "$decide" ] || usage; decide=true; shift ;;
      --deny)        [ -z "$decide" ] || usage; decide=false; shift ;;
      --note)        [ $# -ge 2 ] || usage; note="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  if [ -n "$decide" ]; then
    [ "$recommended" = 0 ] && [ ${#options[@]} -eq 0 ] && [ "$relayed" = 0 ] \
      || die "$EX_USAGE" "--allow or --deny decides a permission card: no --option, --recommended or --relayed with it"
  else
    [ -z "$note" ] || die "$EX_USAGE" "--note goes with --allow or --deny"
    { [ "$recommended" = 1 ] && [ ${#options[@]} -eq 0 ]; } || { [ "$recommended" = 0 ] && [ ${#options[@]} -ge 1 ]; } \
      || die "$EX_USAGE" "give --option LABEL (one per question) or --recommended; --allow or --deny for a permission card"
    # The user's own answer is the options they named: "the recommended one" is the agent's choice, not theirs.
    [ "$relayed" = 1 ] && [ "$recommended" = 1 ] && die "$EX_USAGE" "--relayed records the user's own answer: name it with --option"
  fi
  _call GET "/api/v1/events/?subject=RunAsk:$id&types=ask.created&limit=1"
  run=$(jq -r '.results[0].payload.run // empty' "$RESP_FILE")
  slug=$(jq -r '.results[0].project_slug // empty' "$RESP_FILE")
  [ -n "$run" ] && [ -n "$slug" ] || die "$EX_NOTFOUND" "no ask $id"
  _call GET "/api/v1/runs/$run/"
  ask=$(jq -c --argjson i "$id" 'first(.asks[] | select(.id == $i)) // empty' "$RESP_FILE")
  [ -n "$ask" ] || die "$EX_NOTFOUND" "no ask $id in run $run"
  kind=$(jq -r .kind <<<"$ask")
  [ "$(jq -r .status <<<"$ask")" = pending ] || die "$EX_REFUSED" "ask $id is $(jq -r .status <<<"$ask"), not pending"
  if [ -n "$decide" ]; then
    # A permission card: the user's, or the lead's under away mode's box. The app decides which, with its reason.
    [ "$kind" = permission ] || die "$EX_REFUSED" "ask $id is a question card: answer it with --option or --recommended"
    _call POST "/api/v1/projects/$(_enc "$slug")/runs/$run/asks/$id/answer/" \
      "$(jq -nc --argjson a "$decide" --arg n "$note" '{allow: $a} + (if $n == "" then {} else {note: $n} end)')"
    _out; return
  fi
  [ "$kind" = question ] \
    || die "$EX_REFUSED" "ask $id is a permission card: it is decided with --allow or --deny, by the user (or the lead under away mode's box)"
  if [ "$recommended" = 1 ]; then
    answers=$(jq -c '[.questions[] | {id, pick: [first(.options[] | select(.label | test("\\(recommended\\)"; "i")) | .label)]}]' <<<"$ask")
    n=$(jq -r '[.[] | select(.pick == [])] | map(.id) | join(", ")' <<<"$answers")
    [ -z "$n" ] || die "$EX_REFUSED" "ask $id: $n has no recommended option; answer with --option"
  else
    n=$(jq -r '.questions | length' <<<"$ask")
    [ ${#options[@]} -eq "$n" ] || die "$EX_USAGE" "ask $id has $n question(s): give one --option for each, in order"
    # An option matches its label exactly, or without its " (Recommended)" tag, ignoring case.
    answers=$(for o in "${options[@]}"; do printf '%s' "$o" | jst_json_text; done | jq -sc --argjson ask "$ask" '
      def norm: ascii_downcase | sub(" *\\(recommended\\) *$"; "");
      [range(0; length) as $i | $ask.questions[$i] as $q | .[$i] as $o
       | {id: $q.id, pick: [first($q.options[] | .label
           | select(. == $o or norm == ($o | norm))) // null],
          given: $o, options: [$q.options[].label]}]')
    n=$(jq -r 'map(select(.pick == [null])) | first | if . then "\(.id): no option \"\(.given)\"; its options: \(.options | join(" | "))" else "" end' <<<"$answers")
    [ -z "$n" ] || die "$EX_REFUSED" "ask $id: $n"
    answers=$(jq -c 'map({id, pick})' <<<"$answers")
  fi
  _call POST "/api/v1/projects/$(_enc "$slug")/runs/$run/asks/$id/answer/" \
    "$(jq -nc --argjson a "$answers" --argjson r "$relayed" '{answers: $a} + (if $r == 1 then {relayed: true} else {} end)')"
  _out
}

# ─── approve (JSW-55): the user's, or the lead's under away mode's box ──────

cmd_approve() {
  [ $# -eq 1 ] || usage
  local slug
  _call GET "/api/v1/issues/$(_enc "$1")/work/"
  slug=$(jq -r '.project.slug' "$RESP_FILE")
  _call POST "/api/v1/projects/$(_enc "$slug")/issues/$(_enc "$1")/review/approve/" '{}'
  _out
}

# ─── backlog ────────────────────────────────────────────────────────────────

cmd_backlog() {
  local verb="${1-}"; shift || true
  local project="" args=()
  while [ $# -gt 0 ]; do
    case "$1" in --project) project="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; *) args+=("$1"); shift ;; esac
  done
  set -- ${args[@]+"${args[@]}"}
  # Every project's open questions (the "waiting on you" list): no project needed; --project keeps one's.
  if [ "$verb" = idea ] && [ "${1-}" = question ] && [ "${2-}" = list ]; then
    shift 2; _idea_questions "$project" "$@"; return
  fi
  local p; p=$(_project "$project") || exit $?
  local base="/api/v1/projects/$p/backlog"
  case "$verb" in
    list)
      local q="" k
      while [ $# -gt 0 ]; do
        case "$1" in
          --status|--urgency|--impact|--source|--tag|--q) k="${1#--}"; q="$q&$k=$(_enc "${2-}")"; [ $# -ge 2 ] || usage; shift 2 ;;
          *) usage ;;
        esac
      done
      _call GET "$base/items/?${q#&}"; _out ;;
    add)
      local body='{}' refs='[]' tags='[]'
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --title|--what|--why|--urgency|--impact|--source)
            body=$(jq -c --arg k "${1#--}" --arg v "$2" '. + {($k): $v}' <<<"$body") ;;
          --what-file|--why-file)
            local v; v=$(_read_file "$2") || exit $?
            body=$(jq -c --arg k "${1#--}" --arg v "$v" '. + {($k | sub("-file$"; "")): $v}' <<<"$body") ;;
          --ref) refs=$(jq -c --arg v "$2" '. + [$v]' <<<"$refs") ;;
          --tag) tags=$(jq -c --arg v "$2" '. + [$v]' <<<"$tags") ;;
          --run) _int --run "$2"; body=$(jq -c --argjson v "$2" '. + {run: $v}' <<<"$body") ;;
          *) usage ;;
        esac
        shift 2
      done
      [ "$(jq -r '.title // empty' <<<"$body")" ] || die "$EX_USAGE" "backlog add needs --title"
      [ "$refs" = "[]" ] || body=$(jq -c --argjson r "$refs" '. + {refs: $r}' <<<"$body")
      [ "$tags" = "[]" ] || body=$(jq -c --argjson t "$tags" '. + {tags: $t}' <<<"$body")
      _call POST "$base/items/" "$body"; _out ;;
    show)   [ $# -eq 1 ] || usage; _int ID "$1"; _call GET "$base/items/$1/"; _out ;;
    triage) [ $# -eq 1 ] || usage; _int ID "$1"; _call POST "$base/items/$1/triage/" '{}'; _out ;;
    reopen) [ $# -eq 1 ] || usage; _int ID "$1"; _call POST "$base/items/$1/reopen/" '{}'; _out ;;
    edit)
      # JSW-127: --ref adds to the item's refs (add_refs), --no-refs clears them first (refs: []), whatever the order
      # given: --no-refs --ref X leaves exactly [X]. A field given twice is a usage error, as idea edit's.
      [ $# -ge 1 ] || usage; local id="$1" body='{}' refs='[]' on='[]' off='[]' v k; shift; _int ID "$id"
      while [ $# -gt 0 ]; do
        if [ "$1" = --no-refs ]; then body=$(jq -c '. + {refs: []}' <<<"$body"); shift; continue; fi
        [ $# -ge 2 ] || usage
        case "$1" in
          --title|--what|--why|--urgency|--impact) body=$(_put "$body" "${1#--}" "$2") || exit $? ;;
          --what-file|--why-file)
            v=$(_read_file "$2") || exit $?
            k="${1#--}"; body=$(_put "$body" "${k%-file}" "$v") || exit $? ;;
          --ref) refs=$(jq -c --arg v "$2" '. + [$v]' <<<"$refs") ;;
          --tag) on=$(jq -c --arg v "$2" '. + [$v]' <<<"$on") ;;
          --no-tag) off=$(jq -c --arg v "$2" '. + [$v]' <<<"$off") ;;
          *) usage ;;
        esac
        shift 2
      done
      [ "$refs" = '[]' ] || body=$(jq -c --argjson r "$refs" '. + {add_refs: $r}' <<<"$body")
      [ "$on" = '[]' ] || body=$(jq -c --argjson t "$on" '. + {add_tags: $t}' <<<"$body")
      [ "$off" = '[]' ] || body=$(jq -c --argjson t "$off" '. + {remove_tags: $t}' <<<"$body")
      [ "$body" != '{}' ] || die "$EX_USAGE" "backlog edit ID needs --title, --what, --why, --urgency, --impact, --ref, --no-refs, --tag or --no-tag"
      _call PATCH "$base/items/$id/" "$body"; _out ;;
    merge)
      { [ $# -eq 3 ] && [ "$2" = --into ]; } || die "$EX_USAGE" "backlog merge ID --into ID"
      _int ID "$1"; _int --into "$3"
      _call POST "$base/items/$1/merge/" "$(jq -nc --arg i "$3" '{into: ($i | tonumber)}')"; _out ;;
    reject)
      { [ $# -eq 3 ] && [ "$2" = --reason ] && [ -n "$3" ]; } || die "$EX_USAGE" "backlog reject ID --reason R"
      _int ID "$1"
      _call POST "$base/items/$1/reject/" "$(jq -nc --arg r "$3" '{reason: $r}')"; _out ;;
    done)
      # JSW-127: done by an issue's work: planned with the key (any well-formed key, synced or not).
      { [ $# -eq 3 ] && [ "$2" = --issue ] && [ -n "$3" ]; } || die "$EX_USAGE" "backlog done ID --issue KEY"
      _int ID "$1"
      _call POST "$base/items/$1/done/" "$(jq -nc --arg k "$3" '{issue: $k}')"; _out ;;
    tags)    _backlog_tags "$base/tags" "$@" ;;
    request) _backlog_request "$base" "$@" ;;
    idea)    _backlog_idea "/api/v1/projects/$p/ideas" "$@" ;;
    *) usage ;;
  esac
}

# _backlog_tags BASE [VERB …] — backlog 1020: the project's list of tags; every write is answered with the list.
_backlog_tags() {
  local base="$1" verb="${2-}" name; shift; shift || true
  case "$verb" in
    "") _call GET "$base/"; _out ;;
    add)
      [ $# -ge 1 ] || usage
      for name in "$@"; do case "$name" in -*) usage ;; esac; done
      for name in "$@"; do _call POST "$base/" "$(jq -nc --arg n "$name" '{name: $n}')"; done
      _out ;;
    rename)
      [ $# -eq 2 ] || die "$EX_USAGE" "backlog tags rename NAME NEW"
      _call PATCH "$base/$(_enc "$1")/" "$(jq -nc --arg n "$2" '{name: $n}')"; _out ;;
    merge)
      { [ $# -eq 3 ] && [ "$2" = --into ] && [ -n "$3" ]; } || die "$EX_USAGE" "backlog tags merge NAME --into NAME"
      _call POST "$base/$(_enc "$1")/merge/" "$(jq -nc --arg i "$3" '{into: $i}')"; _out ;;
    remove) [ $# -eq 1 ] || usage; _call DELETE "$base/$(_enc "$1")/"; _out ;;
    *) usage ;;
  esac
}

_backlog_request() {
  local base="$1/requests" verb="${2-}"; shift 2 || usage
  case "$verb" in
    list) [ $# -eq 0 ] || usage; _call GET "$base/"; _out ;;
    show) [ $# -eq 1 ] || usage; _int ID "$1"; _call GET "$base/$1/"; _out ;;
    discard) [ $# -eq 1 ] || usage; _int ID "$1"; _call POST "$base/$1/discard/" '{}'; _out ;;
    make)
      local items=() title=""
      while [ $# -gt 0 ]; do
        case "$1" in --title) title="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; -*) usage ;; *) _int ITEM "$1"; items+=("$1"); shift ;; esac
      done
      [ ${#items[@]} -ge 1 ] && [ -n "$title" ] || die "$EX_USAGE" "request make ITEM… --title T"
      _call POST "$base/" "$(printf '%s\n' "${items[@]}" | jq -sc --arg t "$title" '{items: map(tonumber), title: $t}')"
      _out ;;
    edit)
      [ $# -ge 1 ] || usage; local id="$1"; shift; _int ID "$id"
      local body='{}'
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --title)     body=$(jq -c --arg v "$2" '. + {title: $v}' <<<"$body") ;;
          --text-file) local v; v=$(_read_file "$2") || exit $?
                       body=$(jq -c --arg v "$v" '. + {text: $v}' <<<"$body") ;;
          --items)     body=$(jq -c --arg v "$2" '. + {items: ($v | split(",") | map(select(length > 0) | tonumber))}' <<<"$body") \
                         || die "$EX_USAGE" "--items is a comma list of item ids" ;;
          *) usage ;;
        esac
        shift 2
      done
      [ "$body" != '{}' ] || die "$EX_USAGE" "request edit ID needs --title, --text-file or --items"
      _call PATCH "$base/$id/" "$body"; _out ;;
    plan)
      # No --team: the body names none, and the app presets the station's default team (JSW-61).
      [ $# -ge 1 ] || usage; local id="$1" profile="" team="" body='{}' pid tid; shift; _int ID "$id"
      while [ $# -gt 0 ]; do
        case "$1" in
          --profile) profile="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
          --team)    team="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
          *) usage ;;
        esac
      done
      if [ -n "$team" ]; then tid=$(_team_id "$team") || exit $?; body=$(jq -c --argjson t "$tid" '. + {team: $t}' <<<"$body"); fi
      if [ -n "$profile" ]; then pid=$(_profile_id "$profile") || exit $?; body=$(jq -c --argjson p "$pid" '. + {profile: $p}' <<<"$body"); fi
      _call POST "$base/$id/plan/" "$body"; _out ;;
    team)
      [ $# -eq 2 ] || usage; _int ID "$1"; local tid
      tid=$(_team_id "$2") || exit $?
      _call POST "$base/$1/team/" "$(jq -nc --argjson t "$tid" '{team: $t}')"; _out ;;
    *) usage ;;
  esac
}

# ─── ideas (JSW-54): the stage before the backlog ───────────────────────────

# _put BODY KEY VALUE — BODY with KEY set to the string VALUE; a key given twice (--words and --words-file,
# or one flag repeated) is a usage error, never a silent last-wins.
_put() {
  jq -e --arg k "$2" 'has($k)' <<<"$1" >/dev/null && die "$EX_USAGE" "${2//_/-} given twice (a flag, or a flag and its -file)"
  jq -c --arg k "$2" --rawfile v <(printf '%s' "$3") '. + {($k): $v}' <<<"$1"   # as a file: whole, whatever its length
}

# _ids KIND LIST JSON — JSON with LIST (comma-separated idea ids, '' for none) added to its KIND list.
_ids() {
  jq -c --arg k "$1" --arg v "$2" '.[$k] = ((.[$k] // []) + ($v | split(",") | map(select(length > 0)
    | if test("^[0-9]+$") then tonumber else error("bad id") end)))' <<<"$3" 2>/dev/null \
    || die "$EX_USAGE" "--${1//_/-} is a comma list of idea ids (got '$2')"
}

_backlog_idea() {
  local base="$1" verb="${2-}"; shift 2 || usage
  case "$verb" in
    list)
      local q="" k
      while [ $# -gt 0 ]; do
        case "$1" in
          --status|--q) k="${1#--}"; q="$q&$k=$(_enc "${2-}")"; [ $# -ge 2 ] || usage; shift 2 ;;
          *) usage ;;
        esac
      done
      _call GET "$base/?${q#&}"; _out ;;
    show) [ $# -eq 1 ] || usage; _int ID "$1"; _call GET "$base/$1/"; _out ;;
    add|edit)
      local id="" body='{}' refs='[]' norefs=0 links='{}' v k
      if [ "$verb" = edit ]; then [ $# -ge 1 ] || usage; id="$1"; shift; _int ID "$id"; fi
      while [ $# -gt 0 ]; do
        if [ "$1" = --no-refs ]; then [ "$verb" = edit ] || usage; norefs=1; shift; continue; fi
        [ $# -ge 2 ] || usage
        case "$verb:$1" in
          *:--title|*:--words|add:--source|add:--moment)
            body=$(_put "$body" "${1#--}" "$2") || exit $? ;;
          *:--words-file|*:--body-file)
            v=$(_read_file "$2") || exit $?
            k="${1#--}"; body=$(_put "$body" "${k%-file}" "$v") || exit $? ;;
          *:--ref) refs=$(jq -c --arg v "$2" '. + [$v]' <<<"$refs") ;;
          add:--conversation)   # a Conversation's id, or a session_id of one of the project's conversations
            jq -e 'has("conversation")' <<<"$body" >/dev/null && die "$EX_USAGE" "conversation given twice"
            if [[ "$2" =~ ^[0-9]+$ ]]; then body=$(jq -c --argjson v "$2" '. + {conversation: $v}' <<<"$body")
            else body=$(jq -c --arg v "$2" '. + {conversation: $v}' <<<"$body"); fi ;;
          edit:--depends-on|edit:--alternative-to|edit:--part-of)
            k="${1#--}"; links=$(_ids "${k//-/_}" "$2" "$links") || exit $? ;;
          *) usage ;;
        esac
        shift 2
      done
      [ "$norefs" = 1 ] && [ "$refs" != "[]" ] && die "$EX_USAGE" "--ref or --no-refs, not both"
      { [ "$refs" != "[]" ] || [ "$norefs" = 1 ]; } && body=$(jq -c --argjson r "$refs" '. + {refs: $r}' <<<"$body")
      [ "$links" = '{}' ] || body=$(jq -c --argjson l "$links" '. + {links: $l}' <<<"$body")
      if [ "$verb" = add ]; then
        [ -n "$(jq -r '.title // empty' <<<"$body")" ] || die "$EX_USAGE" "idea add needs --title"
        _call POST "$base/" "$body"
      else
        [ "$body" != '{}' ] || die "$EX_USAGE" "idea edit ID needs --title, --words, --body-file, --ref, --no-refs or a link"
        _call PATCH "$base/$id/" "$body"
      fi
      _out ;;
    status)
      [ $# -ge 2 ] || usage; local id="$1" to="$2" body; shift 2; _int ID "$id"
      body=$(jq -nc --arg s "$to" '{status: $s}')
      while [ $# -gt 0 ]; do
        case "$1" in --reason) [ $# -ge 2 ] || usage; body=$(_put "$body" reason "$2") || exit $?; shift 2 ;; *) usage ;; esac
      done
      _call POST "$base/$id/status/" "$body"; _out ;;
    promote)
      [ $# -ge 1 ] || usage; local id="$1" items='[]' f; shift; _int ID "$id"
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --item)      items=$(jq -c --arg t "$2" '. + [{title: $t}]' <<<"$items") ;;
          --item-file) f=$(_read_file "$2") || exit $?
                       items=$(jq -c --argjson i "$items" 'if type == "array" and all(.[]; type == "object")
                                 then $i + . else error("not a list") end' <<<"$f" 2>/dev/null) \
                         || die "$EX_USAGE" "--item-file is a JSON list of items ({title, what?, why?, urgency?, impact?})" ;;
          *) usage ;;
        esac
        shift 2
      done
      [ "$items" != '[]' ] || die "$EX_USAGE" "idea promote ID needs an item: --item TITLE or --item-file F"
      _call POST "$base/$id/promote/" "$(jq -nc --argjson i "$items" '{items: $i}')"; _out ;;
    question) _idea_question "$base" "$@" ;;
    *) usage ;;
  esac
}

_idea_question() {
  local base="$1" verb="${2-}"; shift 2 || usage
  [ $# -ge 1 ] || usage
  local id="$1" body='{}' v k; shift; _int ID "$id"
  case "$verb" in
    add)
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --text|--suggestion) body=$(_put "$body" "${1#--}" "$2") || exit $? ;;
          --suggestion-file)   v=$(_read_file "$2") || exit $?; body=$(_put "$body" suggestion "$v") || exit $? ;;
          *) usage ;;
        esac
        shift 2
      done
      [ -n "$(jq -r '.text // empty' <<<"$body")" ] || die "$EX_USAGE" "idea question add ID needs --text"
      _call POST "$base/$id/questions/" "$body"; _out ;;
    answer|withdraw)
      [ $# -ge 1 ] || usage; local n="$1"; shift; _int N "$n"
      while [ $# -gt 0 ]; do
        case "$verb:$1" in
          answer:--relayed) body=$(jq -c '. + {relayed: true}' <<<"$body"); shift; continue ;;
        esac
        [ $# -ge 2 ] || usage
        case "$verb:$1" in
          answer:--answer)      body=$(_put "$body" answer "$2") || exit $? ;;
          answer:--answer-file) v=$(_read_file "$2") || exit $?; body=$(_put "$body" answer "$v") || exit $? ;;
          withdraw:--reason)    body=$(_put "$body" reason "$2") || exit $? ;;
          *) usage ;;
        esac
        shift 2
      done
      if [ "$verb" = answer ]; then
        [ -n "$(jq -r '.answer // empty | gsub("\\s"; "")' <<<"$body")" ] \
          || die "$EX_USAGE" "idea question answer ID N needs --answer A or --answer-file F"
      fi
      _call POST "$base/$id/questions/$n/$verb/" "$body"; _out ;;
    *) usage ;;
  esac
}

_idea_questions() {   # PROJECT [--status S] — GET ideas/questions/, every project's; --project keeps one's
  local project="$1" q=""; shift
  while [ $# -gt 0 ]; do
    case "$1" in --status) q="?status=$(_enc "${2-}")"; [ $# -ge 2 ] || usage; shift 2 ;; *) usage ;; esac
  done
  _call GET "/api/v1/ideas/questions/$q"
  jq --arg p "$project" 'if $p == "" then . else .questions |= map(select(.project.slug == $p))
    | .count = (.questions | length) end' "$RESP_FILE"
}

# ─── events ─────────────────────────────────────────────────────────────────

# --follow runs until its timeout (none: until stopped). A background watch that must end on one event says so (JSW-116:
# a lead's watch with --limit 1 printed landing.finished and kept following, so its task never ended and the lead was
# never woken): --first exits 0 after the first event the filters match, --until-type T after the first of type T (T a
# type, or a family as landing.*), each event before it printed as it comes. A timeout first: exit 0, and a line on
# stderr says the event never came.
cmd_events() {
  local after="" follow=0 limit=50 timeout="" q="" k first=0 until_type=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --after)   after="${2-}"; _int --after "$after"; [ $# -ge 2 ] || usage; shift 2 ;;
      --limit)   limit="${2-}"; _int --limit "$limit"; [ $# -ge 2 ] || usage; shift 2 ;;
      --follow)  follow=1; shift ;;
      --first)   first=1; shift ;;
      --until-type) until_type="${2-}"; [ $# -ge 2 ] && [ -n "$until_type" ] || usage; shift 2 ;;
      --timeout) timeout=$(_seconds "${2-}") || exit $?; [ $# -ge 2 ] || usage; shift 2 ;;
      --types|--project|--issue|--subject|--include) k="${1#--}"; q="$q&$k=$(_enc "${2-}")"; [ $# -ge 2 ] || usage; shift 2 ;;
      *) usage ;;
    esac
  done
  q="${q#&}"
  if [ "$follow" = 0 ] && { [ "$first" = 1 ] || [ -n "$until_type" ]; }; then
    die "$EX_USAGE" "events: --first and --until-type stop a --follow (without it, events reads one page)"
  fi
  [ "$first" = 1 ] && [ -n "$until_type" ] && die "$EX_USAGE" "events: --first or --until-type, not both"
  if [ "$follow" = 0 ]; then
    if [ -n "$after" ]; then
      _call GET "/api/v1/events/?after=$after&limit=$limit&$q"
    else   # no cursor: the newest LIMIT
      _call GET "/api/v1/events/?limit=1&$q"
      local count; count=$(jq -r '.count // 0' "$RESP_FILE")
      _call GET "/api/v1/events/?limit=$limit&offset=$(( count > limit ? count - limit : 0 ))&$q"
    fi
    jq --argjson a "${after:-0}" '{events: .results, after: ([.results[].id] | max // $a), more: (.next != null)}' "$RESP_FILE"
    return
  fi
  # --follow: one event per line, as they commit, on the long-poll.
  [ -n "$after" ] || { after=$(_newest_id "$q") || exit $?; }
  local deadline="" left w stop
  [ -n "$timeout" ] && deadline=$(( $(date +%s) + timeout ))
  while :; do
    w=$LONGPOLL_S
    if [ -n "$deadline" ]; then
      left=$(( deadline - $(date +%s) ))
      if [ "$left" -le 0 ]; then
        [ "$first" = 1 ] && printf 'jsw: events --follow --first: no event before the timeout (after %s)\n' "$after" >&2
        [ -n "$until_type" ] && printf 'jsw: events --follow --until-type %s: none before the timeout (after %s)\n' "$until_type" "$after" >&2
        return 0
      fi
      [ "$left" -lt "$w" ] && w=$left
    fi
    _call GET "/api/v1/events/?after=$after&limit=200&wait=$w&$q" "" $(( w + 30 ))
    # The stop: the first event's index on this page (--first), or the first of the type (--until-type); -1 for none.
    stop=$(jq -r --argjson f "$first" --arg t "$until_type" '[.results | to_entries[] | select($f == 1
      or ($t != "" and (.value.type == $t or (($t | endswith(".*")) and (.value.type | startswith($t[:-1]))))))
      | .key] | first // -1' "$RESP_FILE") || exit "$EX_ERR"
    if [ "$stop" -ge 0 ]; then
      jq -c --argjson n "$stop" '.results[:($n + 1)][]' "$RESP_FILE" || exit "$EX_ERR"
      return 0
    fi
    jq -c '.results[]' "$RESP_FILE" || exit "$EX_ERR"
    after=$(jq -r --argjson a "$after" '[.results[].id] | max // $a' "$RESP_FILE")
  done
}

# ─── recap and the lead's start (JSW-56) ────────────────────────────────────

cmd_recap() {
  local q="" k markdown=0
  while [ $# -gt 0 ]; do
    case "$1" in
      --markdown) markdown=1; shift ;;
      --since|--until|--session|--conversation|--issue|--project)
        [ $# -ge 2 ] || usage; k="${1#--}"; q="$q&$k=$(_enc "$2")"; shift 2 ;;
      *) usage ;;
    esac
  done
  if [ "$markdown" = 1 ]; then
    _call GET "/api/v1/recap/?as=markdown$q"
    jq -r '.markdown' "$RESP_FILE"
  else
    _call GET "/api/v1/recap/?${q#&}"
    _out
  fi
}

# lead thread … (backlog 992): the open threads the app keeps for the lead's seat. Contract: jsw-api, `lead-threads`.
_lead_thread() {
  local base=/api/v1/agent/lead/threads verb="${1-}" id="" body='{}' status="" k v; shift || true
  case "$verb" in
    list)
      while [ $# -gt 0 ]; do
        case "$1" in --status) [ $# -ge 2 ] || usage; status="$2"; shift 2 ;; *) usage ;; esac
      done
      # Printing it isn't the lead reading it (the output may be cut, or go nowhere): only `read` below says that.
      _call GET "$base/${status:+?status=$(_enc "$status")}"; _out ;;
    read)
      [ $# -ge 1 ] || die "$EX_USAGE" "lead thread read needs the changes' numbers: lead thread list has them, under changed"
      for v in "$@"; do _int N "$v"; done
      _call POST "$base/read/" "$(jq -nc '{changes: ($ARGS.positional | map(tonumber))}' --args "$@")"; _out ;;
    add|edit)
      if [ "$verb" = edit ]; then [ $# -ge 1 ] || usage; id="$1"; shift; _int ID "$id"; fi
      while [ $# -gt 0 ]; do
        if [ "$verb:$1" = edit:--no-ref ]; then body=$(_put "$body" ref "") || exit $?; shift; continue; fi
        [ $# -ge 2 ] || usage
        case "$1" in
          --text|--ref) body=$(_put "$body" "${1#--}" "$2") || exit $? ;;
          --waits-on)   body=$(_put "$body" waits_on "$2") || exit $? ;;
          --text-file)  v=$(_read_file "$2") || exit $?; body=$(_put "$body" text "$v") || exit $? ;;
          *) usage ;;
        esac
        shift 2
      done
      if [ "$verb" = add ]; then
        for k in text waits_on; do
          jq -e --arg k "$k" 'has($k)' <<<"$body" >/dev/null || die "$EX_USAGE" "lead thread add needs --text (or --text-file) and --waits-on user|lead|WHAT"
        done
        _call POST "$base/" "$body"
      else
        [ "$body" != '{}' ] || die "$EX_USAGE" "lead thread edit ID needs --text, --waits-on, --ref or --no-ref"
        _call PATCH "$base/$id/" "$body"
      fi
      _out ;;
    close)
      [ $# -ge 1 ] || usage; id="$1"; shift; _int ID "$id"
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --ending)      body=$(_put "$body" ending "$2") || exit $? ;;
          --ending-file) v=$(_read_file "$2") || exit $?; body=$(_put "$body" ending "$v") || exit $? ;;
          *) usage ;;
        esac
        shift 2
      done
      [ "$body" != '{}' ] || die "$EX_USAGE" "lead thread close needs how it ended: --ending T or --ending-file F"
      _call POST "$base/$id/close/" "$body"; _out ;;
    reopen) [ $# -eq 1 ] || usage; _int ID "$1"; _call POST "$base/$1/reopen/" '{}'; _out ;;
    *) usage ;;
  esac
}

cmd_lead() {
  local verb="${1-}"; shift || true
  case "$verb" in
    instructions)
      local text=0
      while [ $# -gt 0 ]; do case "$1" in --text) text=1; shift ;; *) usage ;; esac; done
      _call GET /api/v1/agent/lead/instructions/
      if [ "$text" = 1 ]; then jq -r '.text' "$RESP_FILE"; else _out; fi ;;
    handover)
      local brief="" given=0
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        [ "$given" = 0 ] || die "$EX_USAGE" "one brief: --body-file F or --text T"
        case "$1" in
          --body-file) brief=$(_read_file "$2") || exit $? ;;
          --text)      brief="$2" ;;
          *) usage ;;
        esac
        given=1; shift 2
      done
      [ -n "$(printf '%s' "$brief" | tr -d '[:space:]')" ] || die "$EX_USAGE" "lead handover needs the brief: --body-file F (- for stdin) or --text T"
      # Never as an argument: a brief over 131,072 bytes would fail here, before the app can say its size.
      _call PUT /api/v1/agent/lead/handover/ "$(printf '%s' "$brief" | jst_json_text | jq -c '{text: .}')"
      _out ;;
    thread) _lead_thread "$@" ;;
    brief)
      # JSW-59: the brief alone (GET agent/lead/<id>/brief/, read scope), for a lead to read again
      # after whoami says it moved, or after a compaction: never the whole recap.
      local of="" version="" text=0
      while [ $# -gt 0 ]; do
        case "$1" in
          --text) text=1; shift ;;
          --of)      [ $# -ge 2 ] || usage; of="$2"; shift 2 ;;
          --version) [ $# -ge 2 ] || usage; version="$2"; shift 2 ;;
          *) usage ;;
        esac
      done
      if [ -z "$of" ]; then
        _call GET /api/v1/agent/me/
        of=$(jq -r '.session.lead.brief.of.id // empty' "$RESP_FILE")
        [ -n "$of" ] || die "$EX_NOTFOUND" "this session started after no lead (whoami's session.lead.brief.of is empty): name one with --of ID"
      fi
      case "$of" in *[!0-9]*|"") die "$EX_USAGE" "--of is a lead's id (a number), as whoami's session.lead.brief.of.id gives it" ;; esac
      _call GET "/api/v1/agent/lead/$of/brief/${version:+?version=$(_enc "$version")}"
      if [ "$text" = 1 ]; then jq -r '.text' "$RESP_FILE"; else _out; fi ;;
    *) usage ;;
  esac
}

# ─── jobs (JSW-62) ──────────────────────────────────────────────────────────

_job_id() {   # [JOB] → the job's id: the argument, else JSW_JOB (a job's manager run has it)
  local id="${1:-${JSW_JOB:-}}"
  [ -n "$id" ] || die "$EX_USAGE" "name the job: JOB (or JSW_JOB)"
  _int JOB "$id"; printf '%s' "$id"
}

# The states each --until waits for; a job that stopped, ended or was cancelled ends every wait.
_job_woke() {   # UNTIL STATE → the wake reason, or nothing
  case "$2" in done|stopped|cancelled) printf 'end'; return ;; esac
  case "$1:$2" in
    plan:plan_ready) printf 'plan' ;;
    agents:reporting) printf 'agents' ;;
  esac
}

# machine … (jobs version 2, the app's core/machine_job_views.py). Contract: jsw-api, the `machine` case.
cmd_machine() {
  local verb="${1-}" project="" args=() slug id; shift || true
  while [ $# -gt 0 ]; do
    case "$1" in --project) [ $# -ge 2 ] || usage; project="$2"; shift 2 ;; *) args+=("$1"); shift ;; esac
  done
  set -- ${args[@]+"${args[@]}"}
  case "$verb" in
    list)
      [ $# -eq 0 ] || usage
      _call GET "/api/v1/machines/"; _out ;;
    start)
      local name="" file="" sets='[]' given='{}' starts body
      while [ $# -gt 0 ]; do
        case "$1" in
          --set)
            [ $# -ge 2 ] || usage
            case "$2" in ?*=*) : ;; *) die "$EX_USAGE" "--set PATH=VALUE" ;; esac
            sets=$(jq -c --arg p "${2%%=*}" --arg v "${2#*=}" '. + [{p: ($p | split(".")), v: ($v | (try fromjson catch $v))}]' <<<"$sets")
            shift 2 ;;
          --input-file) [ $# -ge 2 ] || usage; file="$2"; shift 2 ;;
          -*) usage ;;
          *) [ -z "$name" ] || usage; name="$1"; shift ;;
        esac
      done
      [ -n "$name" ] || die "$EX_USAGE" "machine start needs NAME (machine list names them)"
      if [ -n "$file" ]; then
        given=$(_read_file "$file" | jq -c 'if type == "object" then . else error("not an object") end' 2>/dev/null) \
          || die "$EX_USAGE" "--input-file F: a JSON object, the job's input"
      fi
      slug=$(_project "$project") || exit $?
      _call GET "/api/v1/machines/"
      starts=$(jq -c --arg n "$name" 'first(.machines[] | select(.name == $n)) | .starts_as // {}' "$RESP_FILE")
      [ -n "$starts" ] || die "$EX_NOTFOUND" "no machine '$name' (machine list names them)"
      body=$(jq -nc --arg n "$name" --argjson s "$starts" --argjson g "$given" --argjson e "$sets" \
        '{machine: $n, input: (reduce $e[] as $one ($s * $g; setpath($one.p; $one.v)))}' 2>/dev/null) \
        || die "$EX_USAGE" "--set names a path the input doesn't have (machine list shows it)"
      _call POST "/api/v1/projects/$slug/machine-jobs/" "$body"; _out ;;
    jobs)
      local waiting=0
      while [ $# -gt 0 ]; do case "$1" in --waiting) waiting=1; shift ;; *) usage ;; esac; done
      if [ "$waiting" = 1 ]; then
        _call GET "/api/v1/machine-jobs/?waiting=1"
        jq --arg p "$project" 'if $p == "" then . else .jobs |= map(select(.project == $p)) end' "$RESP_FILE"
      elif [ -n "$project" ]; then
        slug=$(_project "$project") || exit $?
        _call GET "/api/v1/projects/$slug/machine-jobs/"; _out
      else
        _call GET "/api/v1/machine-jobs/"; _out
      fi ;;
    show)
      [ $# -eq 1 ] || usage
      _int JOB "$1"; _call GET "/api/v1/machine-jobs/$1/"; _out ;;
    answer)
      local card="" chosen="" note="" file="" data=null relayed=false
      while [ $# -gt 0 ]; do
        case "$1" in
          --note)      [ $# -ge 2 ] || usage; note="$2"; shift 2 ;;
          --data-file) [ $# -ge 2 ] || usage; file="$2"; shift 2 ;;
          --relayed)   relayed=true; shift ;;
          -*) usage ;;
          *) if [ -z "$card" ]; then card="$1"; elif [ -z "$chosen" ]; then chosen="$1"; else usage; fi; shift ;;
        esac
      done
      [ -n "$chosen" ] || die "$EX_USAGE" "machine answer CARD ANSWER (machine show's card has both)"
      _int CARD "$card"
      if [ -n "$file" ]; then
        data=$(_read_file "$file" | jq -c . 2>/dev/null) && [ -n "$data" ] || die "$EX_USAGE" "--data-file F: JSON"
      fi
      _call POST "/api/v1/machine-jobs/cards/$card/answer/" "$(jq -nc --arg a "$chosen" --arg n "$note" --argjson d "$data" \
        --argjson r "$relayed" '{answer: $a} + (if $n == "" then {} else {note: $n} end)
          + (if $d == null then {} else {data: $d} end) + (if $r then {relayed: true} else {} end)')"
      _out ;;
    cancel|retry)
      [ $# -eq 1 ] || usage
      _int JOB "$1"; _call POST "/api/v1/machine-jobs/$1/$verb/" '{}'; _out ;;
    wait) cmd_machine_wait "$@" ;;
    *) usage ;;
  esac
}

# machine wait: the job read, then again after each of its own events (MachineJob:ID), on the long-poll. A job already
# where --until asks answers at once; `after` in the answer is the next wait's --after.
cmd_machine_wait() {
  local id="" until=card timeout=600 after="" hit=null woke deadline left w
  while [ $# -gt 0 ]; do
    case "$1" in
      --until)   [ $# -ge 2 ] || usage; until="$2"; shift 2 ;;
      --timeout) [ $# -ge 2 ] || usage; timeout=$(_seconds "$2") || exit $?; shift 2 ;;
      --after)   [ $# -ge 2 ] || usage; after="$2"; _int --after "$after"; shift 2 ;;
      -*) usage ;;
      *) [ -z "$id" ] || usage; id="$1"; shift ;;
    esac
  done
  [ -n "$id" ] || die "$EX_USAGE" "machine wait needs JOB"
  _int JOB "$id"
  case "$until" in card|end|change) : ;; *) die "$EX_USAGE" "--until is card, end or change" ;; esac
  [ -n "$after" ] || { after=$(_newest_id "subject=MachineJob:$id") || exit $?; }
  deadline=$(( $(date +%s) + timeout ))
  while :; do
    _call GET "/api/v1/machine-jobs/$id/"
    woke=$(jq -r --arg u "$until" --argjson e "$hit" 'if .status == "ended" then "end" elif .status == "stuck" then "stuck"
      elif $u == "card" and .card != null then "card" elif $u == "change" and $e != null then "change" else "" end' "$RESP_FILE")
    if [ -n "$woke" ]; then
      jq --arg w "$woke" --argjson e "$hit" --argjson a "$after" '{woke: $w, event: $e, job: ., after: $a}' "$RESP_FILE"; return
    fi
    while :; do
      left=$(( deadline - $(date +%s) ))
      if [ "$left" -le 0 ]; then
        jq -n --argjson a "$after" --argjson j "$id" '{woke: "timeout", event: null, job: null, after: $a, id: $j}'; return
      fi
      w=$(( left < LONGPOLL_S ? left : LONGPOLL_S ))
      _call GET "/api/v1/events/?subject=MachineJob:$id&after=$after&limit=200&wait=$w" "" $(( w + 30 ))
      hit=$(jq -c '.results[-1] // null' "$RESP_FILE")
      [ "$hit" = null ] || break
    done
    after=$(jq -r .id <<<"$hit")
  done
}

# run cancel RUN (JSW-177): the run's project from its detail, then the project's cancel route. Who may is the app's to say,
# by the run's kind; it is recorded under who this session is. It prints the run as it stands: cancelled, `finished` null while
# its process still ends.
cmd_run_cancel() {
  [ $# -eq 1 ] || usage
  local id="$1" slug
  _int RUN "$id"
  _call GET "/api/v1/runs/$id/"
  slug=$(jq -r '.project // empty' "$RESP_FILE")
  [ -n "$slug" ] || die "$EX_ERR" "run $id: the app didn't say its project"
  _call POST "/api/v1/projects/$(_enc "$slug")/runs/$id/cancel/" '{}'
  _out
}

# run resume RUN [--note FILE] [--now] [--anyway] (JSW-65; JSW-177: any run that stopped): the run's project from its detail,
# then the project's resume route. How it goes on, or why not, is the app's answer. After the usage limit it waits for the
# reset without --now (refused when its resume is queued already); --now resumes at once, recorded as the user's
# word that the usage window is open, under who this session is.
cmd_run_resume() {
  local id="" now=false slug note_file="" note="" anyway=false old
  while [ $# -gt 0 ]; do
    case "$1" in
      --now) now=true; shift ;;
      --anyway) anyway=true; shift ;;
      --note) [ $# -ge 2 ] || usage; note_file="$2"; shift 2 ;;
      -*) usage ;;
      *) [ -z "$id" ] || usage; id="$1"; shift ;;
    esac
  done
  [ -n "$id" ] || usage
  _int RUN "$id"
  if [ -n "$note_file" ]; then note=$(_read_file "$note_file") || exit $?; fi
  _call GET "/api/v1/runs/$id/"
  slug=$(jq -r '.project // empty' "$RESP_FILE")
  [ -n "$slug" ] || die "$EX_ERR" "run $id: the app didn't say its project"
  old=$(jq -c '.ended_long_ago // empty' "$RESP_FILE")
  _call POST "/api/v1/projects/$(_enc "$slug")/runs/$id/resume/" "$(printf '%s' "$note" | jst_json_text | jq -c --argjson n "$now" --argjson a "$anyway" '
    {now: $n} + (if . == "" then {} else {note: .} end) + (if $a then {anyway: true} else {} end)')"
  # What the page asks a person about once, only said here: whoever types the verb has decided.
  [ -z "$old" ] || jq -r '"jsw: it goes on with a conversation that ended \(.ended[0:16] | sub("T"; " ")) UTC, \(.days) \(if .days == 1 then "day" else "days" end) ago"
    + (if .issue_done == "" then "" else "; its issue \(.issue_done) is Done" end)
    + (if .request_failed == null then "" else "; its backlog request \(.request_failed) had failed, and comes back with its items" end)' <<<"$old" >&2
  _out
}

# run relink RUN (JSW-128): the run's project from its detail, then the project's relink route. The app reads the run's
# record from the world again (an assigner's issues from Jira, an executor's or a reviewer's PRs from GitHub) and moves
# its backlog request on; it prints the run as run show has it, with `relinked`: what it read.
cmd_run_relink() {
  [ $# -eq 1 ] || usage
  local id="$1" slug
  _int RUN "$id"
  _call GET "/api/v1/runs/$id/"
  slug=$(jq -r '.project // empty' "$RESP_FILE")
  [ -n "$slug" ] || die "$EX_ERR" "run $id: the app didn't say its project"
  _call POST "/api/v1/projects/$(_enc "$slug")/runs/$id/relink/" '{}'
  _out
}

cmd_job() {
  local verb="${1-}"; shift || true
  local project="" args=() slug id
  while [ $# -gt 0 ]; do
    case "$1" in --project) project="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; *) args+=("$1"); shift ;; esac
  done
  set -- ${args[@]+"${args[@]}"}
  case "$verb" in
    kinds)
      [ $# -eq 0 ] || usage
      _call GET "/api/v1/jobs/kinds/"; _out ;;
    start)
      local kind="" pfile="" jargs="" title="" drive="" team="" env="" tools="" body tid has_args=0
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --kind) kind="$2" ;; --prompt-file) pfile="$2" ;; --args) jargs="$2"; has_args=1 ;; --title) title="$2" ;;
          --drive) drive="$2" ;; --team) team="$2" ;;
          --environment) env="$2" ;; --tools) tools="$2" ;;
          --skill) die "$EX_USAGE" "--skill went with JSW-63: add the skill as a kind in the app (Jobs → Kinds), then job start --kind NAME; or job start --prompt-file F" ;;
          *) usage ;;
        esac
        shift 2
      done
      if [ -n "$kind" ] && [ -n "$pfile" ] || [ -z "$kind$pfile" ]; then
        die "$EX_USAGE" "job start needs --kind NAME or --prompt-file F (one of the two)"
      fi
      [ -z "$pfile" ] || [ "$has_args" = 0 ] || die "$EX_USAGE" "--args go with a kind: a prompt job's instruction is its prompt"
      case "$drive" in ""|fresh|continue|terminal) : ;; *) die "$EX_USAGE" "--drive is fresh, continue or terminal" ;; esac
      case "$env" in ""|main|worktree|instance) : ;; *) die "$EX_USAGE" "--environment is main, worktree or instance" ;; esac
      [[ "$tools" =~ ^((shell|web|write)(,(shell|web|write))*)?$ ]] || die "$EX_USAGE" "--tools is a comma list of shell, web, write"
      # Only what was given: the kind's defaults fill the rest on the server.
      if [ -n "$kind" ]; then
        body=$(jq -nc --arg k "$kind" '{kind: $k}')
        [ "$has_args" = 0 ] || body=$(jq -c --arg a "$jargs" '. + {args: $a}' <<<"$body")
      else
        [ "$pfile" = "-" ] || [ -f "$pfile" ] || die "$EX_USAGE" "file not found: $pfile"
        body=$(_read_file "$pfile" | jst_json_text | jq -c '{prompt: .}') || exit $?
      fi
      body=$(jq -c --arg t "$title" --arg d "$drive" --arg c "$PWD" \
        '. + (if $t == "" then {} else {title: $t} end) + (if $d == "" then {} else {drive: $d} end)
         + (if $d == "terminal" then {cwd: $c} else {} end)' <<<"$body")
      body=$(jq -c --arg e "$env" --arg t "$tools" \
        '. + (if $e == "" then {} else {environment: $e} end) + (if $t == "" then {} else {tools: ($t | split(","))} end)' <<<"$body")
      if [ -n "$team" ]; then tid=$(_team_id "$team") || exit $?; body=$(jq -c --argjson t "$tid" '. + {team: $t}' <<<"$body"); fi
      slug=$(_project "$project") || exit $?
      _call POST "/api/v1/projects/$slug/jobs/" "$body"; _out ;;
    list)
      [ $# -eq 0 ] || usage
      slug=$(_project "$project") || exit $?
      _call GET "/api/v1/projects/$slug/jobs/"; _out ;;
    show)
      [ $# -le 1 ] || usage
      id=$(_job_id "${1-}") || exit $?
      _call GET "/api/v1/jobs/$id/"; _out ;;
    plan)
      local id="" mode="" file="" note="" body
      while [ $# -gt 0 ]; do
        case "$1" in
          --propose) [ -z "$mode" ] || usage; mode=propose; file="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
          --run)     [ -z "$mode" ] || usage; mode=run; shift ;;
          --revise)  [ -z "$mode" ] || usage; mode=revise; shift ;;
          --edits)   file="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
          --note)    note="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
          -*) usage ;;
          *) [ -z "$id" ] || usage; id="$1"; shift ;;
        esac
      done
      id=$(_job_id "$id") || exit $?
      case "$mode" in
        propose)
          body=$(_read_file "$file" | jq -c 'if type == "array" then {nodes: .} elif type == "object" and has("nodes") then {nodes} else error("not a plan") end' 2>/dev/null) \
            || die "$EX_USAGE" "--propose FILE: a JSON list of {id, title, size, brief, role} (or {nodes: [...]})"
          _call POST "/api/v1/jobs/$id/plan/" "$body" ;;
        run)
          [ -z "$note" ] || usage
          body='{"edits": []}'
          if [ -n "$file" ]; then
            body=$(_read_file "$file" | jq -c 'if type == "array" then {edits: .} else error("not a list") end' 2>/dev/null) \
              || die "$EX_USAGE" "--edits FILE: a JSON list of {op: merge|drop|add|edit, …}"
          fi
          _call POST "/api/v1/jobs/$id/plan/run/" "$body" ;;
        revise)
          [ -z "$file" ] || usage
          [ -n "$(printf '%s' "$note" | tr -d '[:space:]')" ] || die "$EX_USAGE" "--revise needs --note TEXT: what to change"
          _call POST "/api/v1/jobs/$id/plan/revise/" "$(jq -nc --arg n "$note" '{note: $n}')" ;;
        *) usage ;;
      esac
      _out ;;
    agent)
      [ "${1-}" = start ] || usage; shift
      local id="" node="" brief="" body
      while [ $# -gt 0 ]; do
        case "$1" in
          --node)       node="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
          --brief-file) brief=$(_read_file "${2-}") || exit $?; [ $# -ge 2 ] || usage; shift 2 ;;
          -*) usage ;;
          *) [ -z "$id" ] || usage; id="$1"; shift ;;
        esac
      done
      id=$(_job_id "$id") || exit $?
      [ -n "$node" ] || die "$EX_USAGE" "job agent start needs --node ID"
      body=$(jq -nc --arg n "$node" --arg b "$brief" '{node: $n} + (if $b == "" then {} else {brief: $b} end)')
      _call POST "/api/v1/jobs/$id/agents/" "$body"; _out ;;
    report)
      local id file path
      case $# in 1) id=""; file="$1" ;; 2) id="$1"; file="$2" ;; *) usage ;; esac
      id=$(_job_id "$id") || exit $?
      if [ "$file" = "-" ]; then  # JSW-101: the text alone, kept by the app (a notes-only manager writes no file)
        _call POST "/api/v1/jobs/$id/report/" "$(jst_json_text | jq -c '{text: .}')"
      else
        [ -f "$file" ] || die "$EX_USAGE" "file not found: $file"
        path=$(cd "$(dirname "$file")" && printf '%s/%s' "$(pwd -P)" "$(basename "$file")")
        _call POST "/api/v1/jobs/$id/report/" "$(jq -n --arg p "$path" --rawfile t "$file" '{path: $p, text: $t}')"
      fi
      _out ;;
    cancel|retry)
      [ $# -le 1 ] || usage
      id=$(_job_id "${1-}") || exit $?
      _call POST "/api/v1/jobs/$id/$verb/" '{}'; _out ;;
    resume)  # JSW-65: always now (a node's own resume waits for the reset by itself)
      [ $# -le 1 ] || usage
      id=$(_job_id "${1-}") || exit $?
      _call POST "/api/v1/jobs/$id/resume/" '{"now": true}'; _out ;;
    wipe)  # JSW-101: an ended job's dedicated environment
      [ $# -le 1 ] || usage
      id=$(_job_id "${1-}") || exit $?
      _call POST "/api/v1/jobs/$id/environment/wipe/" '{}'; _out ;;
    wait) cmd_job_wait "$@" ;;
    *) usage ;;
  esac
}

# job wait: the job's own events (job.*, its subject), on the long-poll. A job already where --until asks (or ended)
# answers at once; `after` in the answer is the next wait's --after.
cmd_job_wait() {
  local id="" until=change timeout=600 after="" state woke deadline left w hit
  while [ $# -gt 0 ]; do
    case "$1" in
      --until)   until="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
      --timeout) timeout=$(_seconds "${2-}") || exit $?; [ $# -ge 2 ] || usage; shift 2 ;;
      --after)   after="${2-}"; _int --after "$after"; [ $# -ge 2 ] || usage; shift 2 ;;
      -*) usage ;;
      *) [ -z "$id" ] || usage; id="$1"; shift ;;
    esac
  done
  id=$(_job_id "$id") || exit $?
  case "$until" in plan|agents|end|change) : ;; *) die "$EX_USAGE" "--until is plan, agents, end or change" ;; esac
  [ -n "$after" ] || { after=$(_newest_id "subject=Job:$id") || exit $?; }
  _call GET "/api/v1/jobs/$id/"
  state=$(jq -r .state "$RESP_FILE")
  # Already where --until asks, or ended (which ends every wait, --until change's too): answer at once.
  woke=$(_job_woke "$until" "$state")
  if [ -n "$woke" ]; then
    jq --arg w "$woke" --argjson a "$after" '{woke: $w, event: null, job: ., after: $a}' "$RESP_FILE"; return
  fi
  deadline=$(( $(date +%s) + timeout ))
  while :; do
    left=$(( deadline - $(date +%s) ))
    if [ "$left" -le 0 ]; then
      jq -n --argjson a "$after" --argjson j "$id" '{woke: "timeout", event: null, job: null, after: $a, id: $j}'; return
    fi
    w=$(( left < LONGPOLL_S ? left : LONGPOLL_S ))
    _call GET "/api/v1/events/?subject=Job:$id&after=$after&limit=200&wait=$w" "" $(( w + 30 ))
    while read -r hit; do
      [ -n "$hit" ] || continue
      after=$(jq -r .id <<<"$hit")
      state=$(jq -r '.payload.state // empty' <<<"$hit")
      woke=$(_job_woke "$until" "$state")
      [ "$until" = change ] && woke=${woke:-change}
      if [ -n "$woke" ]; then
        _call GET "/api/v1/jobs/$id/"
        jq --arg w "$woke" --argjson e "$hit" --argjson a "$after" '{woke: $w, event: $e, job: ., after: $a}' "$RESP_FILE"
        return
      fi
    done < <(jq -c '.results[]' "$RESP_FILE")
    after=$(jq -r --argjson a "$after" '[.results[].id] | max // $a' "$RESP_FILE")
  done
}

# ─── merge (JSW-44) ─────────────────────────────────────────────────────────

# The app checks all of it before it queues the landing (GitHub's answers included), and goes on when the caller has left:
# a call it doesn't answer in time may be queued a minute later (JSW-179). So the verb says only what it knows: the landing
# the app queued, one queued since the question (its landing.queued event, read once, after an event cursor taken before
# it), or that it isn't confirmed, exit 10.
cmd_merge() {
  [ $# -eq 1 ] || usage
  local rc cursor id asked how
  cursor=$(_QUIET=1 _newest_id "types=landing.queued" 2>/dev/null) || cursor=""
  asked=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  _QUIET=1 _request POST "/api/v1/issues/$(_enc "$1")/merge/" '{}' "${JSW_MERGE_MAX_S:-60}"; rc=$?
  if [ "$rc" = "$EX_LATE" ]; then
    if [ -n "$cursor" ] && _QUIET=1 _request GET "/api/v1/events/?types=landing.queued&after=$cursor&limit=200" 2>/dev/null; then
      id=$(jq -r --arg k "$1" '[.results[] | select(.payload.key == $k) | .subject_id] | last // empty' "$RESP_FILE" 2>/dev/null)
      if [ -n "$id" ] && _QUIET=1 _request GET "/api/v1/landings/$id/" 2>/dev/null; then
        printf 'jsw: the app answered late: landing %s of %s is %s\n' "$id" "$1" "$(jq -r .status "$RESP_FILE")" >&2
        _out; return
      fi
    fi
    how="jsw wait --landing $1 --queued-after $cursor (it takes only one made since you asked)"
    [ -n "$cursor" ] || how="jsw wait --landing $1 (it says when the landing it shows was asked for: one from before $asked isn't this one)"
    die "$EX_LATE" "asked, not confirmed yet: the app may still queue it. Look at issue $1 before you ask again: $how"
  fi
  # No such route (the app's 404 page, not a JSON refusal): merge by policy isn't in this app yet.
  if [ "$rc" = "$EX_NOTFOUND" ] && ! jq -e 'type == "object" and has("error")' "$RESP_FILE" >/dev/null 2>&1; then
    die "$EX_REFUSED" "this app has no merge by policy yet (POST issues/<KEY>/merge/, JSW-44): merging $1 is the user's until it lands"
  fi
  case "$rc" in 0) : ;; 1|6) exit "$rc" ;; *) _fail "$rc"; exit "$rc" ;; esac
  _out
}

# ─── entry check (JSW-92) ───────────────────────────────────────────────────

# entry check ID --key KEY --command C — the app confirms entry ID: command C on KEY, not used before, made by the user
# (a click on the story page, Merge) or by policy under the user's away box, and asked by the job that runs it. repos.sh's
# guard asks it before any user command (merge, land, relink, confirm-fixes, dismiss, override, release-hold) run through
# the app's entry (JSW_ENTRY: contracts/user-entry.txt). Sent with the entry's secret (JSW_ENTRY_SECRET, which the app
# hands that one call alone) and with no token: a session's, a run's or a conversation's call is refused by the app.
cmd_entry() {
  [ "${1-}" = check ] && [ $# -eq 6 ] && [ "$3" = --key ] && [ "$5" = --command ] || usage
  _int ID "$2"
  printf '%s' "$4" | grep -Eqx '[A-Za-z][A-Za-z0-9]*-[0-9]+' || die "$EX_USAGE" "--key is an issue key (got '$4')"
  printf '%s' "$6" | grep -Eqx '[a-z-]+' || die "$EX_USAGE" "--command is a user command (got '$6')"
  : > "$HDR_FILE"
  [ -n "${CLAUDE_CODE_SESSION_ID:-}" ] && printf 'X-Jsw-Conversation: %s\n' "$CLAUDE_CODE_SESSION_ID" >> "$HDR_FILE"
  [ -n "${JSW_ENTRY_SECRET:-}" ] && printf 'X-Jsw-Entry-Secret: %s\n' "$JSW_ENTRY_SECRET" >> "$HDR_FILE"
  _call GET "/api/v1/entries/$2/confirm/?key=$(_enc "$4")&command=$(_enc "$6")"
  _out
}

# ─── playground (JSW-124) ───────────────────────────────────────────────────

# A playground (JSW-122) is a worktree with no issue; its chat is one Claude session in it, a turn per message, each a
# run of the app's (kind playground): `say` queues the next one, `wait RUN --until end` follows it, `chat` reads the
# reply. ID is the playground's instance id (`list`, or the playground page's URL).
# A lead's subagent works from the lead's own folder, so only the lead can say where: `agent` links it by its id.
# `unfinished_subagents`: those that stopped or failed in the turn and never finished (null: an older app).
_CHAT_TURN_JQ='{id, status, outcome, message, reply, error, unfinished_subagents, waiting, requested_by, created, finished, cost_usd}'

cmd_playground() {
  local sub="${1-}"; shift || true
  case "$sub" in
    list)
      local project=""
      while [ $# -gt 0 ]; do case "$1" in --project) project="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; *) usage ;; esac; done
      _call GET /api/v1/active/
      jq --arg p "$project" '{playgrounds: [(.playgrounds // [])[] | select($p == "" or .project.slug == $p)
        | {id, name, branch, project: .project.slug, state, urls, created}]}' "$RESP_FILE" ;;
    chat)
      [ $# -ge 1 ] || usage
      local id="$1" full=""; shift
      _int ID "$id"
      while [ $# -gt 0 ]; do case "$1" in --full) full=1; shift ;; *) usage ;; esac; done
      _call GET "/api/v1/playgrounds/$id/chat/"
      if [ -n "$full" ]; then _out; return; fi
      jq "{playground, session_id, resume, live, refusal, count, turns: [.turns[] | $_CHAT_TURN_JQ]}" "$RESP_FILE" ;;
    say)
      [ $# -ge 1 ] || usage
      local id="$1" text="" file="" given="" fresh="" anyway=""; shift
      _int ID "$id"
      while [ $# -gt 0 ]; do
        case "$1" in
          --note-file) [ -z "$given" ] || usage; file="${2-}"; given=1; [ $# -ge 2 ] || usage; shift 2 ;;
          --text)      [ -z "$given" ] || usage; text="${2-}"; given=1; [ $# -ge 2 ] || usage; shift 2 ;;
          --fresh)     fresh=1; shift ;;
          --anyway)    anyway=1; shift ;;
          *) usage ;;
        esac
      done
      [ -n "$given" ] || usage
      if [ -n "$file" ]; then text=$(_read_file "$file") || exit $?; fi
      [ -n "$(printf '%s' "$text" | tr -d '[:space:]')" ] || die "$EX_USAGE" "say something: the message is empty"
      local body; body=$(jq -nc --arg m "$text" '{message: $m}')
      # --fresh (backlog 688): the turn resumes nothing, so claude starts a new session; the next ones resume it.
      [ -z "$fresh" ] || body=$(printf '%s' "$body" | jq -c '. + {fresh: true}')
      # --anyway: beside a linked subagent at work there, which a message waits for otherwise, or in a chat with little
      # room left before its context limit.
      [ -z "$anyway" ] || body=$(printf '%s' "$body" | jq -c '. + {anyway: true}')
      _call POST "/api/v1/playgrounds/$id/chat/" "$body"
      jq "$_CHAT_TURN_JQ" "$RESP_FILE" ;;
    agent)
      [ $# -ge 2 ] || usage
      local id="$1" agent="$2" session=""; shift 2
      _int ID "$id"
      while [ $# -gt 0 ]; do case "$1" in --session) session="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; *) usage ;; esac; done
      printf '%s' "$agent" | grep -Eqx '[A-Za-z0-9][A-Za-z0-9_-]*' || die "$EX_USAGE" "AGENT is a subagent's id, as the Agent tool gave it (got '$agent')"
      _call POST "/api/v1/playgrounds/$id/agents/" \
        "$(jq -nc --arg a "$agent" --arg s "$session" '{agent: $a} + (if $s == "" then {} else {session: $s} end)')"
      jq '{linked, playground, agent: (.agent | {id, session, description, state, model, cost_usd})}' "$RESP_FILE" ;;
    *) usage ;;
  esac
}

# ─── story (JSW-73) ─────────────────────────────────────────────────────────

cmd_story() {
  [ $# -ge 1 ] || usage
  local key="$1" verb="${2-}" k
  k=$(_enc "$key")
  case "$verb" in
    "") [ $# -eq 1 ] || usage; _call GET "/api/v1/stories/$k/" ;;
    read) [ $# -eq 2 ] || usage; _call POST "/api/v1/stories/$k/read/" '{}' ;;
    start) [ $# -eq 3 ] || usage; _call POST "/api/v1/stories/$k/features/$(_enc "$3")/start/" '{}' ;;
    depends)
      local op=add
      [ $# -eq 4 ] || { [ $# -eq 5 ] && [ "$5" = --remove ] && op=remove; } || usage
      _call POST "/api/v1/stories/$k/edges/" \
        "$(jq -nc --arg f "$3" --arg d "$4" --arg o "$op" '{feature: $f, depends_on: $d, op: $o}')" ;;
    *) usage ;;
  esac
  _out
}

# ─── epic (JSW-76) ──────────────────────────────────────────────────────────

cmd_epic() {
  local verb="${1-}"; shift || true
  local project="" args=() p body v
  while [ $# -gt 0 ]; do
    case "$1" in --project) project="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; *) args+=("$1"); shift ;; esac
  done
  set -- ${args[@]+"${args[@]}"}
  case "$verb" in
    list) [ $# -eq 0 ] || usage; p=$(_project "$project") || exit $?; _call GET "/api/v1/projects/$p/epics/" ;;
    show) [ $# -eq 1 ] || usage; _call GET "/api/v1/epics/$(_enc "$1")/" ;;
    add)
      body='{}'
      while [ $# -gt 0 ]; do
        [ $# -ge 2 ] || usage
        case "$1" in
          --summary) body=$(jq -c --arg v "$2" '. + {summary: $v}' <<<"$body") ;;
          --description-file) v=$(_read_file "$2") || exit $?; body=$(jq -c --arg v "$v" '. + {description: $v}' <<<"$body") ;;
          *) usage ;;
        esac
        shift 2
      done
      [ -n "$(jq -r '.summary // empty' <<<"$body")" ] || die "$EX_USAGE" "epic add needs --summary"
      p=$(_project "$project") || exit $?
      _call POST "/api/v1/projects/$p/epics/" "$body" ;;
    link|unlink)
      [ $# -eq 3 ] || usage
      case "$2" in
        idea|item|request|job) _int "$2" "$3" ;;
        ref) [ -n "$3" ] || die "$EX_USAGE" "a ref is a doc path or a URL" ;;
        *) die "$EX_USAGE" "KIND is idea, item, request, job or ref (got '$2')" ;;
      esac
      local op=add; [ "$verb" = unlink ] && op=remove
      _call POST "/api/v1/epics/$(_enc "$1")/links/" \
        "$(jq -nc --arg k "$2" --arg t "$3" --arg o "$op" '{kind: $k, target: $t, op: $o}')" ;;
    *) usage ;;
  esac
  _out
}

# ─── dispatch ───────────────────────────────────────────────────────────────

while [ $# -gt 0 ]; do
  case "$1" in
    --url)   URL="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;;
    --url=*) URL="${1#--url=}"; shift ;;
    *) break ;;
  esac
done
[ $# -ge 1 ] || usage
cmd="$1"; shift
case "$cmd" in
  help|-h|--help) usage ;;
  login|logout|whoami|version|status|issue|run|runs|wait|ask|approve|teams|backlog|events|merge|entry|story|epic|recap|lead|job|machine|playground) : ;;
  *) usage ;;
esac
# login --wait alone shakes hands itself: started while the app restarts, it waits that out too.
if [ "$cmd" = logout ] || { [ "$cmd" = login ] && [ "$*" = --wait ]; }; then _ready nohandshake; else _ready; fi

case "$cmd" in
  login)   cmd_login "$@" ;;
  logout)  [ $# -eq 0 ] || usage; cmd_logout ;;
  whoami)  [ $# -eq 0 ] || usage; _call GET /api/v1/agent/me/; _out ;;
  version) [ $# -eq 0 ] || usage
           jq -n --argjson app "$APP_VERSION" --arg u "$URL" --argjson a "$JSW_API" --argjson e "$JSW_EVENTS" \
             '{url: $u, jsw: {api: $a, events: $e}, app: $app}' ;;
  status)
    project=""
    while [ $# -gt 0 ]; do case "$1" in --project) project="${2-}"; [ $# -ge 2 ] || usage; shift 2 ;; *) usage ;; esac; done
    _call GET /api/v1/active/
    jq --arg p "$project" 'if $p == "" then . else .rows |= map(select(.project.slug == $p)) | .live = any(.rows[]; .live != "") end' "$RESP_FILE" ;;
  issue)   [ $# -eq 1 ] || usage; _call GET "/api/v1/issues/$(_enc "$1")/work/"; _out ;;
  run)     cmd_run "$@" ;;
  runs)    cmd_runs "$@" ;;
  wait)    cmd_wait "$@" ;;
  ask)     cmd_ask "$@" ;;
  approve) cmd_approve "$@" ;;
  teams)   [ $# -eq 0 ] || usage; _call GET /api/v1/teams/; jq "$_TEAMS_JQ" "$RESP_FILE" ;;
  backlog) cmd_backlog "$@" ;;
  events)  cmd_events "$@" ;;
  merge)   cmd_merge "$@" ;;
  entry)   cmd_entry "$@" ;;
  story)   cmd_story "$@" ;;
  epic)    cmd_epic "$@" ;;
  recap)   cmd_recap "$@" ;;
  lead)    cmd_lead "$@" ;;
  job)     cmd_job "$@" ;;
  machine) cmd_machine "$@" ;;
  playground) cmd_playground "$@" ;;
esac
