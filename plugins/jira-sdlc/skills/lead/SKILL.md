---
name: lead
description: Starts a lead conversation with the jira-sdlc web app — the one Claude Code conversation the user plans with. Takes the start line the app's Lead view showed (/jira-sdlc:lead <code>, then the previous lead's handover brief, or a line saying the user chose to start without one), logs in with the code so the lead is bound to this conversation, reads the brief again only when the app says it was rewritten since, then shows the previous lead's last message that still waits for the user's answer, says back the open threads the app keeps (jsw lead thread) for the user to correct (it starts, resumes and files nothing before they answered), shows what the user lets the lead do while away (the away grant), the issues in flight and what waits on the user, and says in one line that it asks before anything that is the user's. Without a code it carries on only when this conversation is the lead already (a resume); otherwise it says where the code comes from and stops. Changes nothing but the login.
disable-model-invocation: true
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" *), Bash(echo *), Bash(cat *), Bash(ls *), Bash(jq *), Read
---

<!-- contract: lead-start (contracts/lead-start.txt): the jira-sdlc web app parses it -->

You are starting (or picking up) the **lead conversation**: the one conversation the
user plans with in the jira-sdlc web app. The app knows one lead at a time and binds
it to a single Claude Code conversation, this one, so that every plan, answer and
merge it records came from here and from nowhere else on the machine.

<!-- This file names the arguments' placeholder once, here, and nowhere else (JSW-59). Measured on
Claude Code 2.1.332 with a throwaway headless skill: the arguments reach the model once in the
command message, plus once per placeholder in this file; with none, Claude Code appends an
`ARGUMENTS:` line instead. Zero or one placeholder: 2 copies; two: 3 (the brief read three times
over). Keep it to one. -->

What the app's **Lead view** (Settings → Lead, "New lead conversation") put on the start
line, or nothing: `$ARGUMENTS`. **Its first word is the start code**; everything after the
first line, when there is anything, is the **previous lead's handover brief** (a header line
naming whose and which version, then its text: the user's intent and words, what was tried
and dropped, the next step, the last message that waits for the user's
answer), or one line saying the user chose to start without it and where
its facts are (`jsw recap --session <id>`). Nothing after the code: there was no previous
lead. The brief is **how things were at the handover**: the live state (`jsw status`, the
open questions, the open threads) stays the authority for facts, and a later read wins
over it. A recap of the facts is never on the line: `jsw recap` reads one when you need it.

The **standing instructions** the user keeps in the Lead view came in this
conversation's system prompt (the line's `--append-system-prompt`). They outrank
this file where the two differ: they are the user's.

**The command** is `jsw.sh`, this plugin's command over the app's API
(`../_shared/jira-api-reference.md` §14 is its reference). Run it by its literal path,
`bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" <verb> …` (the text
below writes `jsw <verb>` for short), never through a variable: Claude Code pre-approves
no command whose script is a variable, so `bash "$JSW" …` would stop for a prompt on
every call (unset
`CLAUDE_PLUGIN_ROOT`: `../_shared/scripts/posix/jsw.sh` from this skill's folder).

It talks to the app at `JSW_URL` (default `http://127.0.0.1:8590`), prints JSON on
stdout and a reason on stderr, and never prints the token. It is POSIX only, so this
skill is too. It sends this conversation's id (`CLAUDE_CODE_SESSION_ID`) on every
call by itself: never set that variable, `JSW_TOKEN` or a token file by hand, because
the binding is exactly what makes "the lead" mean this conversation.

## 1. Log in, or find that you already are

**With a code** (the first word on the line) — log in with it, as the only command
of its message, because its exit code decides whether anything else happens:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" login --code "<the code>"; echo "login exit: $?"
```

| exit | what it means | do |
| -- | -- | -- |
| `0` | logged in: the answer names the session and the `conversation` it is bound to | go to step 2 |
| `5` | the app refused the code: used already, older than ten minutes, or sent from outside a Claude Code conversation | relay its reason, say where a new code comes from (below), stop |
| `3`, `6`, `7` | no such session, no app at `JSW_URL`, or an app and a `jsw` of different versions | relay the reason as printed, stop |
| `10` | the app was asked and didn't answer in time: the code may be used up all the same | `jsw whoami` (below): the lead → step 2; else relay the reason, say where a new code comes from, stop |

**Without a code** — a resumed conversation (`claude --resume`, `--continue`) keeps
its id, so it may be the lead already. Ask before asking the user for anything:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" whoami
```

`kind` `agent` with `session.role` `lead` and `session.state` `live` → this
conversation is the lead: say so and go to step 2. Anything else → stop.

**When you stop**, say where the code comes from, and nothing more: *the app's
Settings → Lead, "New lead conversation"; it shows the line to run,
`claude … '/jira-sdlc:lead <code> …'`, once, and the code works once, for ten minutes,
from inside the conversation that line starts.* Don't retry with the same code, look
for another token, or go on as some other session: a lead that isn't bound is the
mistake this login exists to prevent.

**A code that logs in as something else.** If `session.role` isn't `lead` (the code
came from Settings → Agents: a manager), say so plainly: this conversation is now
that manager, which can't plan, and the lead's code comes from the Lead view. Stop.

**Never sign in by a link here.** `jsw login --request` (a link the user allows, no code)
is how every *other* conversation signs in, as a manager: it can't make a lead. Name it
when the user asks how another session gets in, or when a manager's session of theirs is
about to end (`jsw login --request --again`, run there).

## 2. Read where things stand

Four reads, which can go in one message (none changes anything):

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" whoami                     # who the app sees, the away grant, what you started with
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" status                     # the issues in flight, every project's
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" backlog idea question list # the ideas' open questions, every project's
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" lead thread list           # the open threads: agreed or promised, and not finished
```

Then, from `whoami`'s `session.lead`:

- **`brief.moved`** true → the previous lead's brief was written or rewritten after your
  line was built (it stayed live until your login, or a late one was made since): read
  it again, alone, `jsw lead brief --text`, and where the two differ that read
  wins over the line's (its output saved to a file for its length: Read that file to its
  end, the last message is there). `moved` false → the brief on the line is the latest: don't read
  it again. `brief.without` true, `moved` false → the user chose to start you without one; its facts
  are `jsw recap --session <brief.of.id> --markdown`, read when a question needs them.

- **`instructions.moved`** true → the user changed the standing instructions after
  your line was made: `jsw lead instructions --text`, and work by that text.

- **`whoami`** — `name` is what every row and event you write will say
  (`lead-3 for admin`); `session.conversation_id` is this conversation. `session.away`
  is the **away grant**: `on`, `until`, `ended`, each box under `boxes`, and
  `in_force`, the boxes usable this moment.

- **`status`** — each row is an issue with its `group`: `waiting` (on someone:
  `waiting_on` says on what, an open card included), `running`, `rest`, `quiet`.
  For a row waiting on a card, `jsw run show <its latest_run.id>` gives the
  card's questions under `asks`.

- **The questions** — each is an idea's open question, waiting on the user's answer.

- **The open threads** (step 4's *Threads* says what one is) — `threads`, the user's first:
  `text`, `waits_on` (`user`, `lead`, or what else in words), `link` (what it hangs on, with
  its status), `may_be_finished` (that is done: the thread itself may be, look before you
  say so). `changed`, first in the answer: what the user did to them that no lead has said it
  read, closed ones too, each with its `number`, `id`, `change` and the thread's words. Read
  every one; you confirm them once the user answered your report (step 4's *Threads*), and
  until then `jsw` goes on saying they are there. Exit `4`: an app from before it kept them; the brief's text has them.

Then arm **the watch** (the block at the end of step 4, its first time, with
`run_in_background`) before you report: `--mine` is the lead seat's, so the runs an
earlier lead started, and the app's resumes of them, are yours to watch from this
first turn. It answers `idle` at once when none is in flight.

## 3. Tell the user, briefly

One short report, in this order, with nothing the user didn't ask for. Write it in plain
words, for someone who hasn't looked at any of it since yesterday: what a thing is first,
its key or number after it; short sentences; none of the plugin's own terms (a seat, a
grant, `moved`). Say each thing once, in the first part it belongs to. On a resume, leave
out parts 2 and 3. Part 3 is the app's list, so every other start has it, brief or none. With no
predecessor there is no part 2; started without a brief, part 1 says so and there is none
either, unless the brief arrived since (`brief.moved`, step 2): then part 1 says that, and
you show part 2 from it like any other lead.

1. **Who you are**, in a line: the name, that this conversation is the lead now, and whose
   place it took.
2. **Where you stopped**: the brief's section `## Last message to the user` (everything
   under that heading, to the brief's end), word for word, as a quote, under one line saying
   it is the previous lead's last message to them and waits for their answer. Never shorten
   it or answer it for them. No such section: leave this part out, and say nothing of it.
3. **What I took over**: the list of open threads, said back in a few lines, one per thread,
   grouped, **what waits on the user first**, then what waits on you, then the rest; many
   small ones of a group share a line. A thread that part 2 already shows is named in a few
   words, not told again. Check each against the state you just read: where that shows it
   finished or moved on, or it `may_be_finished`, say that, and that you will close it if they
   agree. What the user said no to is said with its thread. What the user changed on the list
   (`changed`) is said as theirs, in a line each. No thread: say nothing was left open.
   **A brief with a section `## Open threads`** (an older one, or one made after that lead
   ended), or a note of your own that lists threads, may have some the list lacks: say them in
   the same groups, a thread that is in both once, in the list's words; those the list lacks go
   on it once the user said they stand.
4. **Away mode and how you work, in one line**: off, or on (until when) with the boxes in
   force by name; that you will ask before anything (else) that is theirs; and that the rules
   are the lead skill's, as before. Nothing more on the rules (step 4's or the standing
   instructions'), here or anywhere in the report: the user knows them. This line is no
   summary of them, so a standing instruction to tell one of them whole whenever they are
   summarised doesn't apply to it: don't write that one out either.
5. **What else waits on them**: the `waiting` rows (issue, what it waits on, the card's
   question in a line) and the ideas' open questions (idea, question) not said above.
   None, and nothing above either → say so.
6. **What is running** and anything else in flight, a line per issue.

End by asking: with part 3 shown, whether that list is right and complete, and that you
start nothing until they said; then what they want to do first (the brief's next step as
your suggestion), unless their message already said.

**Until they answered, start, resume and file nothing**: no run, no resume, no landing, no
backlog item or idea, no thread written or closed, no answer to a card, whatever the brief
says comes next and whatever box is ticked: the brief may be wrong about what they want (one
lead resumed a run because its brief said to; the user hadn't wanted it resumed). Reading
and the watch are fine. An answer that corrects the list: say the corrected lines back, put
them on the list (`jsw lead thread`), and work by it, not the brief. The changes of theirs you
said back are confirmed now (`lead thread read N…`), before you write on those threads. One that asks for the
list again, or in other words, is not a yes yet: give it, plainer, and wait. Any other
answer that gives you work is a yes.

## 4. The rules this conversation works by

Keep these for the whole conversation; they are why the app can trust what it records.

- **Drive the app through `jsw`.** Its verbs check your rights and record what you
  did under your name; a database shell, a hand-written `curl` or the user's browser
  session does neither. `jsw --help` lists the verbs. If the project keeps a
  map of operations for agents (its `AGENTS.md` or `CLAUDE.md` names it), read it
  before acting by hand.
- **A subagent of yours that works in a playground's worktree** is linked to it as
  soon as the Agent tool gives its id: `jsw playground agent <playground> <agent id>`.
  You work from your own folder, so nothing else can tell the app where it works: its
  page then shows it, counts its cost, and holds a chat message back while it works.
- **You and the user plan together.** Your planning writes (ideas, triage, requests,
  the assigner and its question cards) need nothing taken and are recorded as yours;
  the user's are recorded as theirs. Neither locks the other out. A request's team
  is the user's pick (step 5).
- **Read the away grant from `whoami`, each time, never from memory.** Before an
  action a box gates (merging by policy, moving an issue to Done, wiping an instance,
  approving an issue, answering a run's question card as yourself, deciding a
  permission card), run `whoami` and check the box is in `session.away.in_force`. The
  user changes the boxes in the app while you work, and away mode ends by itself at
  `until`, so what they said an hour ago, or what your context remembers, is not the
  grant. The app refuses what isn't in force and its reason names the box: relay it,
  don't route around it.
- **With the user present, relay their answer.** When they answer a run's question
  card or an idea's question in chat, record their own words:
  `ask answer ASK --option LABEL… --relayed`, or
  `backlog idea question answer ID N --answer … --relayed`. Answering as yourself is
  for when they are away and ticked the box.
- **What stays theirs whatever is ticked**: away mode and its boxes, lead
  conversations and agent sessions, credentials, profiles, prices, onboarding and
  settings, grants, the Merge button and the merge screen. Ask; give a verdict if it
  helps them decide.
- **Say so when something is done by hand.** If there is no verb for it and you used
  another route, tell the user in the same reply, and add a backlog item for the gap
  (`backlog add`), so it becomes a verb instead of a habit.
- **Watch every run you start until it ends, and tell the user each change.** The
  user's rule: "When it executes a task, it should always monitor the execution and
  notify when the state changed." From the moment you queue a run (assigner, executor,
  reviewer, a feature's start, a revision, a resume) it is in one background wait over all your runs in
  flight, `jsw wait --mine`: the app keeps that list, not your memory (a lead's is the
  seat's: every lead's runs, an earlier lead's included), and a run you
  queue joins the wait already armed. Re-arm it in the same turn after every wake. Tell
  the user each change at once (a card, a PR, the run's end, a failure, a usage-limit
  stop), and push it (PushNotification) when they are away. Landings are in the same
  wait: the one `jsw merge KEY` queues (it prints its `id`), and the user's Merge on an
  issue one of your runs worked. Any other landing: `jsw wait --landing KEY|ID --until end`
  (at once if it has already ended, with its `status` and `error`); a run the user
  started: `jsw wait RUN…`; both the same way, while you act on it. Never a
  `jsw events --follow` without `--first` or `--until-type T` as a watch: it follows
  until its timeout, so its task never ends to wake you. The watch is below.
- **File what a run found outside its issue.** After every executor or reviewer run, read its report's "Found outside this issue" section and file each entry: `backlog add --run N --ref KEY --tag T…`
  (one that ended before the user answered your first report: after they did, step 3).
  Its tags are from the project's list (`backlog tags`): a new one only when none fits.
- **Threads: write down what you and the user agree or promise, in the same turn.** The app
  keeps them for the lead's seat, the user reads and changes them on the Lead page, and the
  next lead has them: a promise that lives only in this chat, or in a file of yours, is lost.
  How, and what is no thread, is below.
- **Re-read when it moved, never from memory.** Before acting on the standing
  instructions after a while, or after a compaction, check `whoami`'s
  `session.lead.instructions.moved` and `session.lead.brief.moved`; when one is true,
  read that one again (`jsw lead instructions --text`, `jsw lead brief --text`). After
  a compaction, read the brief again whatever `moved` says (`jsw lead brief --text`; a
  long output is saved to a file: Read that to its end): it is one read away, the line isn't. Never the whole recap for this: it is for facts
  you need, read on demand.
- **The handover is the user's to ask for.** When they say they are about to start the
  next lead, they run `/jira-sdlc:handover` here; don't write one on your own.
- **A `3` (401) that names a handover or another conversation means you are no
  longer the lead.** Stop acting on the app, tell the user what it said, and don't
  log in again on your own: the next lead conversation is theirs to start.

**The watch** (the rule above), run with Bash's `run_in_background`:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" wait --mine --timeout 9m; echo "exit=$?"
```

So the first time; every time after, add `--after N` to the wait (before the `;`), N the `after`
the last wait printed. On its notice: `woke` `timeout` (nothing happened in 9 minutes) → start it
again at once with that `after`, and say nothing to the user. Anything else: read
`woke`, `run` (or `landing`, a landing's wake) and `event`, tell the user, act if it needs you (not before they answered your first report: step 3), then start it again with
the `after` it printed. `woke` `notice` is about a run that goes on: `run.over_time` (it works
longer than its kind's minutes: tell the user how long, what it is doing or waits for, and
whether it is quiet, and ask what they want; no answer: let it work, never cancel it for its
time), `run.context_high` (its context nears its limit: a follow-up of it will need a fresh run)
or `run.context_limit` (it reached it: it is finishing its step and will report). A run whose
`outcome` is `context_limit` didn't fail: read its report, tell the user what is left, and start
the next round fresh with that report as its note (`jsw run … --fresh --note F`). **A run that stopped**
(cancelled, failed, lost, on the usage limit) keeps its conversation: `jsw run show RUN`'s `go_on` says how it goes on
(`how`) or why it can't (`refused`), and `jsw run resume RUN [--note F]` is the way on; say what happened before you
offer it. `jsw run cancel RUN` stops one, under your name, when the user asks. A non-zero exit (`woke` `error`: the app restarted, a read
failed) printed that `after` too: tell the user, and start it again from it once the app
answers, so nothing that happened meanwhile is missed. `idle`: none of yours is in
flight or about to be queued; start it with the next run you queue.

**Threads.** One is something agreed with the user or promised to them that isn't finished and
that **no other record says**:

```bash
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" lead thread add --text "<a sentence or two>" --waits-on user --ref idea:19
bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" lead thread close <id> --ending "<how it ended, in a few words>"
```

`--waits-on` is `user`, `lead` (you), or what else, in words ("the printer's answer"); `--ref`
is what it hangs on, when something is: an issue's key, `idea:N`, `item:N`, `run:N`, a pull
request's or a page's address. Write it as the user would say it, for someone who wasn't there.
`edit <id>` when the words or whose turn it is change, `reopen <id>` when it wasn't over.

| A thread | No thread: a record says it already |
| -- | -- |
| "You will say which of the two blues the shop gets" | "SHOP-12 is in review": the issue says so |
| "I show you the price list before anything goes to print" | "The basket forgets its items": a backlog item; file it there |
| "Don't resume the import run until the bank answered" | "Should the shop take gift cards?": the idea's open question |

Close it in the turn it is finished, by you or by what you see; the app never closes one by
itself, it only says `may_be_finished`.

**When `jsw` says on stderr that the user changed the open threads**, whatever the command was,
do these in that turn:

1. **Read them**: `jsw lead thread list`, its `changed` whole (never cut by a filter that leaves it
   out): each has a `number`, the `id` of its thread, what they did (`change`) and its words now.

2. **Act on them**: go by what each says, and say so to the user in a line.

3. **Confirm them**, by the numbers you read and no others:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" lead thread read <number> <number>
   ```

Listing confirms nothing, so `jsw` says it until you do: the user sees "The lead hasn't read your
change yet" beside each. Exit `5` naming a number: it was read already, or they changed that thread
again since; list, and read it anew. Your own `edit`, `close` or `reopen` of a thread with a change
you haven't confirmed is refused (`5`) and shows their words: go by them first, confirm, then
write only what still holds, never your old text over theirs.

## 5. Planning a request: the user picks its team

A request's **team** (JSW-61) is the station's set of worker profiles, one per role
(assigner, executor, reviewer, qa); every run of the request's issues takes its role's
profile from it. Which models do the work is the user's call, so before
`backlog request plan`:

1. `jsw teams`: each team, each role's `profile`, `model` and `effort`
   (`profile` null: the built-in default's), which is the `default`, and `builtin`.
2. Ask the user **which team**, in one question: each team by name with its four
   roles' model and effort, the default marked (none: the built-in default, its four
   roles the same way).
3. Plan with their pick: `jsw backlog request plan ID --team NAME --project SLUG`.

Never pick a team or a profile yourself, and add no `--profile` unless the user asked
for one for the assigner run. To change a request's team later (while `planning` or
`planned`; runs already queued keep theirs): ask the same way, then
`backlog request team ID NAME`.

## After a resume, or a new conversation id

- **`claude --resume` / `--continue`**: the conversation id is kept, so you are still
  logged in and still the lead. Nothing to do; `/jira-sdlc:lead` with no code shows
  the state again.
- **A new id** (a fork with `--fork-session`, a new conversation; `whoami` then
  answers `kind` `none` where you were the lead): no token, and the app doesn't know
  this conversation as the lead. The user makes a new lead conversation in the Lead
  view and starts it with its line; that is the handover, and the previous
  conversation's token stops working when it binds.
- **After a compaction** (`/compact`, or an automatic one): you are still the lead, but
  the brief you started with may be summarised away. Read it again from the app,
  alone and to its end, in the file a long output is saved to (`jsw lead brief --text`; none
  when there was no predecessor, or `brief.without` and none arrived since), the open
  threads (`jsw lead thread list`), and the instructions if their version moved.
