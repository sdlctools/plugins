---
name: handover
description: Writes the lead conversation's handover brief into the jira-sdlc web app, for the next lead to start with (its start line carries it) — what only this whole conversation holds (the user's intent and unrecorded words, what was tried and dropped, the open threads, the next step, and word for word the last message that still waits for the user's answer), never the facts the app records. Run by the user in the live lead conversation (/jira-sdlc:handover), before they start the next lead in Settings → Lead; running it again replaces the brief with a new version. Its final message is the brief itself. Creates no code, starts nothing, makes no other lead.
disable-model-invocation: true
allowed-tools: Bash(bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" *), Bash(cat *), Bash(jq *), Read, Grep, Glob, Write
---

<!-- contract: lead-start (contracts/lead-start.txt): the jira-sdlc web app parses it -->

<!-- contract: run-marks (contracts/run-marks.txt): the jira-sdlc web app parses it -->

You are the **outgoing lead conversation** of a project managed by the jira-sdlc web
app, writing your **handover brief**: what the next lead needs from this conversation
that it can't get anywhere else.

**The brief is what the next lead's start line carries**, after its code: it is the one
thing that lead reads before its first turn, and it pays for it on every turn after (from
the cache). The facts are not on the line: the app records them (the events with their
authors, the runs and their reports, the commits and PRs, the Jira moves), and the next
lead reads them on demand (`jsw recap`). So the brief holds only what the records don't:

- **Intent**: what the user is after, in their own words where they gave them, and why.
- **The user's unrecorded words**: decisions, preferences and constraints said in chat
  and never written to an issue, an idea or a backlog item.
- **What was tried and dropped**, and why, so it isn't tried again.
- **The next step**: what you would do next, and what to ask the user first.
- **Open threads** and **Last message to the user**: two sections the next lead looks up by
  their headings, so write those exactly (below).

Leave out what the records show already (which runs ran, which PRs merged, an issue's
status): restating it only adds a second copy that can be wrong; name the issue or the
idea instead, and the next lead reads it. Write plain Markdown, short sections or bullets,
for a reader who has the app and not this conversation.

**Write what helps the next lead, not to fit a size**: reading a longer brief costs it less
than finding the same things out again. The app refuses only a brief no start line can
carry, about 100,000 bytes, and says by how much it is over.

### `## Open threads`

What was agreed, promised or begun and isn't finished: go through the whole conversation for
it, not only its end. The next lead says this list back to the user before it does anything,
so write each thread as one or two plain sentences the user would recognise: what it is in
words (a key or a number only after them), what it waits for, and what it hangs on (an issue,
an idea, a PR, a run). Where the user said **no** to something (don't resume that run, leave
that PR), say so on its thread: otherwise the next lead does it. Three groups, in this order,
an empty one left out:

- `### Waiting on the user`: a decision, an answer, a check only they can make.
- `### Under way`: begun and not finished, and who or what it waits on.
- `### Agreed, not started`: promised or planned, with nothing begun.

None at all: keep the heading with `None.` under it, so the next lead knows you looked.

### `## Last message to the user`

The last message of yours that **still waits for the user's answer**, copied word for word:
the suggestions, the question, its lists, all of it, so the user goes on from where they
stopped. Pick it yourself; it is often not the conversation's last message, which may be a
word on a run's notice, a watch or a tool, or this handover. **Always the brief's last
section**: everything under its heading is the message, headings of its own included, so
add nothing to it (what they answered of it already goes on its thread). Nothing of yours
waits for an answer: no section at all.

If a compaction took its words from you, find them in this conversation's transcript
(`~/.claude/projects/*/${CLAUDE_SESSION_ID}.jsonl`: Grep, then Read). Not there either: no
section, and its thread says what you asked, as you remember it: never a rebuilt message
passed off as the real one.

`$ARGUMENTS` is empty, or `mode=late`.

## mode=late: a brief made after the lead ended

The app runs this skill headless in a fork of an ended lead's conversation, when the user
asks the Lead view for a handover that lead never wrote. The fork isn't the lead (no
token, no conversation the app binds), so **write nothing and call nothing** (reading the
transcript for the last message's words is fine): compose the
brief from the conversation, its two named sections included, and end with it as your final message, exactly the brief and
nothing around it, then one last line alone:
`END OF HANDOVER BRIEF`. The app stores that message, without the line, as the lead's
brief. The line is how the app tells the brief from a reply
in a later turn (a background task's notice), so never leave it out.

## Otherwise: the live lead writes it

**The command** is `jsw.sh`, this plugin's command over the app's API, run by its literal
path, `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" <verb> …`, never
through a variable: Claude Code pre-approves no command whose script is a variable (unset
`CLAUDE_PLUGIN_ROOT`: `../_shared/scripts/posix/jsw.sh` from this skill's folder).
It is POSIX only, so this skill is too. It sends this conversation's id on every call by
itself; never set `CLAUDE_CODE_SESSION_ID`, `JSW_TOKEN` or a token file by hand.

1. **Check you are the lead**: `bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" whoami`. Go on only when `session.role` is
   `lead` and `session.state` is `live`. Anything else: say the brief can't be written
   from here (only the live lead's conversation writes its own; for one that ended, the
   Lead view makes it from its conversation), show the brief you would have written,
   and stop.

2. **Write the brief to a file of this conversation's own**, `<BRIEF>` below:
   `/tmp/jira-sdlc-${CLAUDE_SESSION_ID}/handover.md`. Use the Write tool, which makes the folder
   (no shell heredoc: Claude Code asks before a shell redirection writes a file). Only once that
   Write succeeded, store it:

   ```bash
   bash "${CLAUDE_PLUGIN_ROOT}/skills/_shared/scripts/posix/jsw.sh" lead handover --body-file <BRIEF>
   ```

   Exit `0` → stored, a new version (`handover.version`). Exit `5` whose reason says the
   brief is too long for the start command → shorten it by what the reason says (what the
   records hold first, never the two named sections) and store it again. Exit `3` (the token
   names a handover or another conversation: you are no longer the lead) or any other
   `5` (refused) → relay the reason as printed and stop; don't retry another way.

3. **End with the brief itself** as your final message, after one line saying it was
   stored (its version), so the user sees exactly what the next lead will read.

Nothing else: no code, no run, no new lead. The user makes the next lead in Settings →
Lead, which holds the new code until this brief exists, and its start line carries it.
