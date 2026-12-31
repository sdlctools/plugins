#!/usr/bin/env bash
# jsw.test.sh — tests for jsw.sh against a stub of the web app's API.
#
# No app, no database, no network: a small Python server on 127.0.0.1 answers the
# endpoints jsw calls with canned rows, records each request (method, path, query,
# body, Authorization, X-Jsw-Conversation) for the asserts, and takes new events from
# the test (POST /stub/emit) so the long-poll waits can be woken. A scratch
# XDG_CONFIG_HOME keeps the token files away from the real ones, and
# CLAUDE_CODE_SESSION_ID is the test's own (a run from inside Claude Code has one).
# Run it after touching jsw.sh.
#
# Usage:  bash jsw.test.sh
# Exit 0 — all checks passed.   Exit 1 — one or more checks failed.

set -u
HERE=$(cd "$(dirname "$0")" && pwd)
JSW_SH="$HERE/jsw.sh"
command -v python3 >/dev/null 2>&1 || { echo "test: python3 is needed for the stub server" >&2; exit 1; }

PASS=0; FAIL=0
_c() { case "$1" in ok) PASS=$((PASS+1)); printf '  PASS  %s\n' "$2";; no) FAIL=$((FAIL+1)); printf '  FAIL  %s\n' "$2";; esac; }
eq()  { [ "$2" = "$3" ] && _c ok "$1" || _c no "$1 (expected '$2', got '$3')"; }
rc()  { [ "$2" = "$3" ] && _c ok "$1" || _c no "$1 (expected rc $2, got rc $3)"; }
has() { case "$3" in *"$2"*) _c ok "$1" ;; *) _c no "$1 (no '$2' in: $3)" ;; esac; }

TMP=$(mktemp -d "${TMPDIR:-/tmp}/jsw-test.XXXXXX")
STUB_PID=""
trap '[ -n "$STUB_PID" ] && kill "$STUB_PID" 2>/dev/null; rm -rf "$TMP"' EXIT

# ─── the stub ───────────────────────────────────────────────────────────────
mkdir -p "$TMP/stub"
cat > "$TMP/stub/stub.py" <<'PY'
import json, re, sys, threading, time
from http.server import ThreadingHTTPServer, BaseHTTPRequestHandler
from urllib.parse import urlsplit, parse_qs

LOCK = threading.Lock()
CONFIG = {"api": 1, "events": 1}
LOG = []
QUESTION = {"id": 7, "kind": "question", "status": "pending", "tool_name": "AskUserQuestion", "questions": [
    {"id": "q1", "header": "Scope", "question": "Which?", "multi": False,
     "options": [{"label": "Yes (Recommended)", "description": ""}, {"label": "No", "description": ""}]}]}
PERMISSION = {"id": 8, "kind": "permission", "status": "pending", "tool_name": "Bash", "questions": []}
FOLLOWUP = {"measured": True, "model": "claude-opus-5-5", "context": 300000, "turns": 40,
            "warm_until": "2999-01-01T00:00:00.000000+00:00", "window_k_usd": 0.5,
            "estimates": {"resume": {"first_warm": 0.06, "first_cold": 2.4, "per_turn": 0.07},
                          "fresh": {"first": 0.26, "rediscovery": 0.6, "rediscovery_turns": 8, "per_turn": 0.07}}}
RUNS = {
    10: {"id": 10, "kind": "executor", "status": "done", "issue_key": "JSW-1", "outcome": "pr", "revisable": True,
         "go_on": {"from": 10, "how": "changes", "refused": ""},
         "session_id": "s-10", "own_cost_usd": 2.5, "session_cost_usd": 2.5, "tokens_cost_usd": 2.4,
         "cache_missed": False, "followup": FOLLOWUP, "report": "done.", "prs": [], "asks": [], "project": "p"},
    11: {"id": 11, "kind": "reviewer", "status": "running", "issue_key": "JSW-1", "outcome": "", "revisable": False, "go_on": None,
         "session_id": "s-11", "own_cost_usd": None, "session_cost_usd": None, "tokens_cost_usd": None,
         "cache_missed": None, "followup": None, "report": "", "prs": [], "asks": [QUESTION, PERMISSION], "project": "p"},
    # JSW-65: a run stopped on the usage limit, its resume queued for the reset (run 22).
    12: {"id": 12, "kind": "agent", "status": "failed", "outcome": "limit_stopped", "project": "p", "job": 5,
         "queued_resume": 22, "limit": {"window": "five_hour", "resets_at": "2026-12-01T00:50:00Z"}},
    # JSW-177: one somebody cancelled; 14 another issue's, 15 an assigner's, 16 a Stack tab step's: not this session's to cancel.
    13: {"id": 13, "kind": "executor", "status": "cancelled", "outcome": "", "project": "p", "issue_key": "JSW-1"},
    14: {"id": 14, "kind": "executor", "status": "running", "project": "p", "issue_key": "JSW-9"},
    15: {"id": 15, "kind": "executor", "status": "cancelled", "outcome": "", "project": "p", "issue_key": "JSW-1",
         "ended_long_ago": {"ended": "2026-11-20T09:30:12.123456Z", "days": 40, "issue_done": "JSW-1", "request_failed": None}},
    16: {"id": 16, "kind": "assigner", "status": "cancelled", "outcome": "", "project": "p", "issue_key": "",
         "ended_long_ago": {"ended": "2026-12-28T09:30:12Z", "days": 1, "issue_done": "", "request_failed": 12}},
}
# JSW-111: manager-1's own runs (agent/runs/), as CONFIG["mine"] lists them.
for _i, _s in ((30, "running"), (31, "queued"), (32, "running"), (33, "queued"), (34, "done"), (35, "queued")):
    RUNS[_i] = {"id": _i, "kind": "executor", "status": _s, "issue_key": "JSW-1", "outcome": "", "asks": []}
EVENTS = []
# JSW-116: landings (GET landings/<id>/); 50 has ended, 51 is running. CONFIG["mine_landings"]: manager-1's.
LANDINGS = {50: {"id": 50, "issue_key": "JSW-1", "status": "failed", "error": "the gate read conflict", "project": "p",
                 "created": "2026-12-01T08:00:00Z"},
            51: {"id": 51, "issue_key": "JSW-3", "status": "running", "error": "", "project": "p"}}

def event(type_, subject_type, subject_id, payload, slug="p"):
    with LOCK:
        e = {"id": len(EVENTS) + 100, "type": type_, "project": 1, "project_slug": slug, "issue_key": "JSW-1",
             "subject_type": subject_type, "subject_id": subject_id, "payload": payload, "created": "2026-11-28T00:00:00Z"}
        EVENTS.append(e)
        return e

event("run.queued", "Run", 10, {"kind": "executor"})
event("run.finished", "Run", 10, {"status": "done"})
event("ask.created", "RunAsk", 7, {"run": 11, "kind": "question"})
event("ask.created", "RunAsk", 8, {"run": 11, "kind": "permission"})
event("project.git_synced", "Project", 1, {})

def matches(e, q):
    if "after" in q and e["id"] <= int(q["after"]):
        return False
    if q.get("subject") and q["subject"] != f'{e["subject_type"]}:{e["subject_id"]}':
        return False
    if q.get("types"):
        ok = any(e["type"] == t or (t.endswith(".*") and e["type"].startswith(t[:-1])) for t in q["types"].split(","))
        if not ok:
            return False
    if q.get("include") != "sync" and e["type"].endswith("_synced"):
        return False
    return True

class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, code, body, ctype="application/json"):
        data = body.encode() if isinstance(body, str) else json.dumps(body).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Content-Length", str(len(data)))
        if CONFIG.get("ends_in"):
            self.send_header("X-Jsw-Ends-In", str(CONFIG["ends_in"]))
        if CONFIG.get("threads_changed"):  # backlog 992
            self.send_header("X-Jsw-Threads-Changed", str(CONFIG["threads_changed"]))
        self.end_headers()
        self.wfile.write(data)

    def close_now(self):  # the connection lost, with no answer
        self.close_connection = True
        self.connection.shutdown(2)

    def handle_any(self):
        url = urlsplit(self.path)
        q = {k: v[-1] for k, v in parse_qs(url.query).items()}
        n = int(self.headers.get("Content-Length") or 0)
        raw = self.rfile.read(n).decode() if n else ""
        body = json.loads(raw) if raw else None
        auth = self.headers.get("Authorization") or ""
        conv = self.headers.get("X-Jsw-Conversation") or ""
        p, m = url.path, self.command
        if p.startswith("/stub/"):
            if p == "/stub/last":
                return self.send(200, LOG[-1] if LOG else {})
            if p == "/stub/config":
                CONFIG.update(body)
                return self.send(200, CONFIG)
            if p == "/stub/landing":  # a landing's status moves (JSW-116)
                LANDINGS[body["id"]].update(body)
                return self.send(200, LANDINGS[body["id"]])
            if p == "/stub/run":  # a run's status moves (JSW-111)
                RUNS[body["id"]]["status"] = body["status"]
                return self.send(200, RUNS[body["id"]])
            if p == "/stub/emit":
                return self.send(201, event(body["type"], body["subject_type"], body["subject_id"], body.get("payload", {})))
        LOG.append({"method": m, "path": p, "url": self.path, "query": q, "body": body, "auth": auth, "conversation": conv,
                    "secret": self.headers.get("X-Jsw-Entry-Secret") or ""})
        token = auth[7:] if auth.startswith("Bearer ") else ""
        if p.startswith("/api/v1/entries/") and p.endswith("/confirm/"):  # JSW-92: the entry's own job only
            ident = p.split("/")[4]
            if ident != "7":
                return self.send(404, {"error": f"no entry {ident}"})
            if auth or conv or self.headers.get("X-Jsw-Entry-Secret") != "s7":
                return self.send(409, {"error": "a session's, a run's or a conversation's call can't confirm an entry"})
            return self.send(200, {"confirmed": True, "entry": 7, "key": q.get("key"), "command": q.get("command"),
                                   "started": "user", "by": "admin"})
        if p == "/status/version/":   # no auth, as the app's
            if CONFIG.get("version_503"):
                CONFIG["version_503"] -= 1
                return self.send(503, "<h1>starting</h1>", "text/html")
            if CONFIG["api"] is None:
                return self.send(404, "<h1>Not Found</h1>", "text/html")
            return self.send(200, {"api": CONFIG["api"], "events": CONFIG["events"]})
        # tok-1: a manager's, bound to no conversation. tok-lead: the lead's, bound to the one that exchanged it.
        if token == "tok-job" and conv != "sess-job":  # a job's manager run's token (JSW-62): its own session only
            return self.send(401, {"error": "run 40's job token is bound to its own session (sess-job)"})
        if token and token not in ("tok-1", "tok-lead", "tok-job"):
            return self.send(401, {"error": "unknown agent token"})
        if token == "tok-lead" and conv != CONFIG.get("lead"):
            return self.send(401, {"error": f"lead-1 is bound to conversation {CONFIG.get('lead')}: this call comes "
                                            f"from {'conversation ' + conv if conv else 'no conversation'}"})
        # Signing in by a link: one request at a time. CONFIG: login_state (what a wait reads), login_drop (this many
        # waits lose their connection), login_503 (this many find the app restarting), collect_drop (the token's answer
        # is lost).
        if p == "/api/v1/agent/requests/":
            if CONFIG.get("login_refuse"):
                return self.send(409, {"error": "5 sign-in requests wait for the user already"})
            CONFIG["login_n"] = CONFIG.get("login_n", 0) + 1
            CONFIG.update(login_conv=conv, login_state=CONFIG.get("login_next", "pending"))
            n = CONFIG["login_n"]
            return self.send(201, {"secret": f"sec-{n}", "request": {
                "id": f"abc{n}", "check": "KXT-479", "label": body.get("label", ""), "scopes": body.get("scopes", ["read"]),
                "lane": body.get("lane", []), "hours": body.get("hours", 12), "left_out": [], "minutes": CONFIG.get("login_minutes", 10),
                "expires_at": "2999-01-01T00:00:00Z", "path": f"/allow/abc{n}", "web": "http://127.0.0.1:8790"}})
        if p in ("/api/v1/agent/requests/state/", "/api/v1/agent/requests/collect/"):
            what = "collect" if "collect" in p else "login"
            if CONFIG.get(what + "_drop"):
                CONFIG[what + "_drop"] -= 1
                if what == "collect":
                    CONFIG["login_state"] = "collected"
                return self.close_now()
            if CONFIG.get(what + "_503"):
                CONFIG[what + "_503"] -= 1
                return self.send(503, "<h1>starting</h1>", "text/html")
            if (body or {}).get("secret") != f"sec-{CONFIG.get('login_n', 0)}":
                return self.send(404, {"error": "no sign-in request answers to this secret"})
            if what == "login":
                deadline = time.time() + CONFIG.get("login_wait", 0)
                while CONFIG["login_state"] == "pending" and time.time() < deadline:
                    time.sleep(0.05)
                return self.send(200, {"state": CONFIG["login_state"]})
            if conv != CONFIG["login_conv"]:
                return self.send(403, {"error": "this request was made from another conversation"})
            if CONFIG["login_state"] != "allowed":
                return self.send(409, {"error": "not now"})
            CONFIG["login_state"] = "collected"
            return self.send(201, {"token": "tok-1", "session": {
                "id": 3, "label": "deploys", "role": "manager", "state": "live", "scopes": ["read", "run"], "lane": ["JSW-1"],
                "created": "2026-12-24T08:00:00.123456Z", "expires_at": "2026-12-24T14:00:00.123456Z", "conversation_id": conv}})
        if p == "/api/v1/agent/exchange/":
            code = (body or {}).get("code")
            if code == "good":
                return self.send(201, {"token": "tok-1", "session": {"id": 1, "label": "manager-1", "state": "live",
                                                                     "conversation_id": conv}})
            if code == "lead":
                if not conv:
                    return self.send(403, {"error": "a lead conversation's code is exchanged from inside its Claude "
                                                    "Code conversation, which this call doesn't name"})
                CONFIG["lead"] = conv
                return self.send(201, {"token": "tok-lead", "session": {"id": 2, "label": "lead-1", "state": "live",
                                                                        "conversation_id": conv}})
            return self.send(403, {"error": "this start code isn't valid (each works once)"})
        if p == "/api/v1/agent/me/":
            if token == "tok-lead":
                return self.send(200, {"kind": "agent", "name": "lead-1 for admin", "session": {
                    "label": "lead-1", "role": "lead", "conversation_id": conv,
                    "away": {"on": True, "until": None, "ended": False, "in_force": ["merge"],
                             "boxes": {"merge": True, "permission": False}},
                    "lead": {"brief": {"of": {"id": 4, "label": "lead-0"}, "started": 2, "current": 3,
                                       "moved": True, "without": False}}}})
            return self.send(200, {"kind": "agent", "name": "manager-1 for admin"} if token else
                             {"kind": "none", "name": "anonymous", "session": None})
        if m == "POST" and not token:
            return self.send(403, {"error": "staff session required"})
        if p == "/api/v1/agent/runs/":  # JSW-111: the calling session's own runs (wait --mine)
            if CONFIG.get("no_mine"):  # an app from before JSW-111
                return self.send(404, "<h1>Not Found</h1>", "text/html")
            if not token:
                return self.send(401, {"error": "agent/runs/ lists the calling agent session's own runs, and this call "
                                                "has no agent token (jsw login --request)"})
            if CONFIG.get("mine_late"):  # JSW-179: it breaks off, or answers after the caller has left
                if CONFIG["mine_late"] == "dropped":
                    return self.close_now()
                time.sleep(3)
                return None
            if CONFIG.get("mine_fail"):
                return self.send(500, "<h1>Server Error</h1>", "text/html")
            after = int(q.get("after", 0))
            with LOCK:
                since = {e["subject_id"] for e in EVENTS if e["subject_type"] == "Run" and e["id"] > after}
            rows = [{"id": i, "status": RUNS[i]["status"]} for i in CONFIG.get("mine", [])
                    if RUNS[i]["status"] in ("queued", "running") or i in since]
            with LOCK:
                lsince = {e["subject_id"] for e in EVENTS if e["subject_type"] == "Landing" and e["id"] > after}
            lrows = [{"id": i, "status": LANDINGS[i]["status"]} for i in CONFIG.get("mine_landings", [])
                     if LANDINGS[i]["status"] in ("queued", "running") or i in lsince]
            answer = {"session": {"id": 1, "label": "manager-1"}, "runs": rows, "pending": CONFIG.get("pending", [])}
            if not CONFIG.get("no_landings"):  # an app from before JSW-116 has no landings key
                answer["landings"] = lrows
            return self.send(200, answer)
        if re.fullmatch(r"/api/v1/landings/\d+/", p):  # JSW-116
            lid = int(p.split("/")[4])
            if lid not in LANDINGS:
                return self.send(404, {"error": f"no landing {lid}"})
            return self.send(200, LANDINGS[lid])
        if p == "/api/v1/active/":
            return self.send(200, {"live": True, "rows": [
                {"key": "JSW-1", "project": {"slug": "p"}, "live": "waiting"},
                {"key": "OTH-1", "project": {"slug": "o"}, "live": ""}], "playgrounds": [
                {"id": 40, "name": "tab-layout", "branch": "playground/tab-layout", "project": {"slug": "p", "name": "P"},
                 "state": "running", "urls": {"web": "http://i40.localhost/"}, "created": "2026-12-12T00:00:00Z",
                 "n": 40, "worktree_path": "/w/40", "last_op": None},
                {"id": 41, "name": "dark", "branch": "playground/dark", "project": {"slug": "o", "name": "O"},
                 "state": "stopped", "urls": {}, "created": "2026-12-11T00:00:00Z"}]})
        if p == "/api/v1/playgrounds/40/chat/":  # JSW-124: a playground's chat; a message is the run scope's
            turn = {"id": 60, "kind": "playground", "status": "done", "outcome": "", "message": "Move the tabs.",
                    "reply": "Moved them; committed abc123.", "error": "", "waiting": 0, "requested_by": "s",
                    "created": "2026-12-12T00:00:00Z", "finished": "2026-12-12T00:05:00Z", "cost_usd": 0.4,
                    "session_id": "s-60", "allowed_tools": [], "unfinished_subagents": [
                        {"id": "a1f0", "description": "Reader 1", "state": "limit", "parent": ""}]}
            if m == "GET":
                return self.send(200, {"playground": {"id": 40, "kind": "playground", "name": "tab-layout"},
                                       "session_id": "s-60", "live": None, "refusal": "", "count": 1, "turns": [turn]})
            if token != "tok-lead":
                return self.send(403, {"error": "manager-1 has no run scope"})
            if (body or {}).get("message") == "busy":
                return self.send(409, {"error": "turn 61 is running: wait for its reply, or stop it"})
            return self.send(201, {**turn, "id": 61, "status": "queued", "message": body["message"], "reply": "",
                                   "finished": None, "cost_usd": None})
        if p == "/api/v1/playgrounds/40/agents/" and m == "POST":  # a lead's subagent, linked to where it works
            if token != "tok-lead":
                return self.send(403, {"error": "manager-1 has no run scope"})
            if body["agent"] == "a-other" and "session" not in body:
                return self.send(409, {"error": "no subagent a-other in lead-1's conversation: name its session if another lead started it"})
            again = body["agent"] == "a-again"
            return self.send(200 if again else 201, {"linked": not again, "playground": 40, "agent": {
                "id": body["agent"], "session": body.get("session", "conv-A"), "description": "Sketch the page", "state": "working",
                "model": "claude-opus-5-6", "cost_usd": None, "effort": "high", "doing": {"tool": "Edit", "what": "a.ts"}}})
        if re.fullmatch(r"/api/v1/playgrounds/\d+/chat/", p):
            return self.send(404, {"error": "instance 9 isn't a playground, and has no chat"})
        if p == "/api/v1/issues/JSW-1/work/":
            return self.send(200, {"key": "JSW-1", "project": {"slug": "p"}, "shown": 5,
                                   "runs": {"executor": [{**RUNS[10], "room": CONFIG.get("room"), **CONFIG.get("run10", {})}], "reviewer": [RUNS[11]], "assigner": []},
                                   "landings": [LANDINGS[50]]})
        if p == "/api/v1/issues/JSW-2/work/":   # never run: no previous run, no choice to make
            return self.send(200, {"key": "JSW-2", "project": {"slug": "p"}, "shown": 6,
                                   "runs": {"executor": [], "reviewer": [], "assigner": []}})
        if re.fullmatch(r"/api/v1/issues/[^/]+/work/", p):
            return self.send(404, {"error": "nothing here names it"})
        if p == "/api/v1/profiles/":
            return self.send(200, {"profiles": [{"id": 3, "name": "opus", "retired": False},
                                                {"id": 4, "name": "old", "retired": True}]})
        if p == "/api/v1/teams/":   # JSW-61: acme is the default; beta leaves qa to the built-in
            prof = lambda i, n, m, e: {"id": i, "name": n, "model": m, "effort": e, "note": "", "retired": False}
            teams = [] if CONFIG.get("no_teams") else [
                {"id": 1, "name": "acme", "default": True, "created": "", "updated": "", "roles": {
                    "assigner": prof(3, "opus", "opus", "high"), "executor": prof(3, "opus", "opus", "high"),
                    "reviewer": prof(5, "sonnet-hi", "sonnet", "high"), "qa": prof(6, "sonnet", "sonnet", "")}},
                {"id": 2, "name": "beta", "default": False, "created": "", "updated": "", "roles": {
                    "assigner": prof(3, "opus", "opus", "high"), "executor": prof(7, "fable", "fable", "max"),
                    "reviewer": None, "qa": None}}]
            return self.send(200, {"teams": teams, "default": None if CONFIG.get("no_teams") else 1, "station": "pc1",
                                   "roles": ["assigner", "executor", "reviewer", "qa"],
                                   "builtin": {"assigner": {"model": "opus", "effort": "high"},
                                               "executor": {"model": "opus", "effort": "high"},
                                               "reviewer": {"model": "sonnet", "effort": "high"},
                                               "qa": {"model": "sonnet", "effort": ""}}})
        if p == "/api/v1/projects/p/backlog/requests/3/team/":
            return self.send(409, {"error": "request 3 is done: its team can't change"})
        if p == "/api/v1/prices/":
            return self.send(200, {"models": [], "window_k_usd": 0.5})
        if mm := re.fullmatch(r"/api/v1/projects/p/instances/(\d+)/runs/", p):
            return self.send(201, {"id": 20, "kind": body.get("kind"), "status": "queued", "note": body.get("note"),
                                   "instance": int(mm[1]), "profile": body.get("profile")})
        if p == "/api/v1/projects/p/runs/10/revise/":
            return self.send(201, {"id": 21, "kind": "executor", "status": "queued", "revises": 10, "note": body.get("note")})
        if p == "/api/v1/projects/p/runs/12/resume/" and m == "POST":  # JSW-65
            if body.get("now") is not True:
                return self.send(409, {"error": "run 12's resume (run 22) is already queued for the reset; --now resumes now"})
            return self.send(201, {"id": 22, "kind": "agent", "status": "queued", "revises": 12, "not_before": None,
                                   "limit_resume": True, "sent": body})
        if (mm := re.fullmatch(r"/api/v1/projects/p/runs/(15|16)/resume/", p)) and m == "POST":  # ended long ago
            return self.send(201, {**RUNS[int(mm[1])], "id": int(mm[1]) + 10, "status": "queued", "revises": int(mm[1])})
        if p == "/api/v1/projects/p/runs/13/resume/" and m == "POST":  # JSW-177
            return self.send(201, {"id": 23, "kind": "executor", "status": "queued", "revises": 13, "sent": body})
        if p == "/api/v1/projects/p/runs/10/resume/" and m == "POST":
            return self.send(400, {"error": "run 10 finished its work: say what to change"})
        if p == "/api/v1/projects/p/runs/11/cancel/" and m == "POST":
            return self.send(200, {**RUNS[11], "status": "cancelled", "error": "cancelled by manager-1 for admin", "finished": None})
        if p == "/api/v1/projects/p/runs/14/cancel/" and m == "POST":
            return self.send(403, {"error": "manager-1 can't run JSW-9: it isn't in its lane"})
        if p == "/api/v1/projects/p/runs/10/cancel/" and m == "POST":
            return self.send(400, {"error": "run 10 is done"})
        if p == "/api/v1/projects/p/runs/10/relink/" and m == "POST":  # JSW-128
            return self.send(200, {**RUNS[10], "issue_keys": [], "prs": [{"url": "https://github.com/o/r/pull/7"}],
                                   "pr_url": "https://github.com/o/r/pull/7", "relinked": {"prs": 1, "was": 0}})
        if p == "/api/v1/projects/p/runs/11/relink/" and m == "POST":
            return self.send(409, {"error": "run 11 is running: relink reads a finished run"})
        if mm := re.fullmatch(r"/api/v1/runs/(\d+)/", p):
            run = RUNS.get(int(mm[1]))
            return self.send(200, run) if run else self.send(404, {"error": f"no run {mm[1]}"})
        if p == "/api/v1/projects/p/runs/11/asks/7/answer/":
            return self.send(200, {**QUESTION, "status": "answered", "answers": body.get("answers")})
        if p == "/api/v1/projects/p/runs/11/asks/8/answer/":   # a permission card: the lead's under its away box
            if token != "tok-lead":
                return self.send(403, {"error": "manager-1 can't answer a permission card: that is the user's"})
            return self.send(200, {**PERMISSION, "status": "allowed" if body.get("allow") else "denied"})
        if p == "/api/v1/projects/p/issues/JSW-1/review/approve/":
            if token != "tok-lead":
                return self.send(403, {"error": "manager-1 can't approve an issue: that is the user's"})
            return self.send(201, {"key": "JSW-1", "approved": True})
        if p == "/api/v1/events/":
            if CONFIG.get("events_fail") and q.get("wait"):  # the API restarting under a long-poll
                return self.send(502, "<h1>Bad Gateway</h1>", "text/html")
            wait = int(q.get("wait", 0))
            deadline = time.monotonic() + wait
            while True:
                with LOCK:
                    found = [e for e in EVENTS if matches(e, q)]
                if found or time.monotonic() >= deadline:
                    break
                time.sleep(0.05)
            off, lim = int(q.get("offset", 0)), int(q.get("limit", 50))
            page = found[off:off + lim]
            return self.send(200, {"count": len(found), "next": "more" if off + lim < len(found) else None,
                                   "previous": None, "results": page})
        if p == "/api/v1/ideas/questions/":
            qs = [{"id": 1, "number": 1, "status": "open", "project": {"slug": "p", "name": "P"}},
                  {"id": 2, "number": 1, "status": "open", "project": {"slug": "o", "name": "O"}}]
            return self.send(200, {"questions": qs, "count": len(qs)})
        if re.fullmatch(r"/api/v1/projects/p/ideas/\d+/questions/\d+/answer/", p) and not (body or {}).get("relayed"):
            return self.send(400, {"error": "an agent records the user's own answer: send relayed: true"})
        if p == "/api/v1/projects/p/ideas/9/promote/":
            return self.send(409, {"error": "idea 9 is dropped"})
        if p.startswith("/api/v1/projects/p/backlog/") or p.startswith("/api/v1/projects/p/ideas/"):
            return self.send(201 if m == "POST" else 200, {"ok": True, "method": m, "path": p, "body": body})
        if re.fullmatch(r"/api/v1/issues/[^/]+/merge/", p):
            slow = CONFIG.get("merge_slow")  # JSW-179: no answer in time; "queued": it queues it before the caller leaves
            if slow:
                if slow == "queued":
                    with LOCK:
                        EVENTS.append({"id": (EVENTS[-1]["id"] if EVENTS else 0) + 1, "type": "landing.queued",
                                       "subject_type": "Landing", "subject_id": 51, "created": "",
                                       "payload": {"key": p.split("/")[4]}})
                if slow == "dropped":  # it breaks off: the connection closed with no answer
                    self.close_connection = True
                    return None
                time.sleep(3)
                return None
            if CONFIG.get("merge"):  # JSW-116: the app's answer is the landing it queued
                return self.send(201, {"id": 51, "issue_key": p.split("/")[4], "status": "queued", "after": []})
            return self.send(404, "<h1>Not Found</h1>", "text/html")
        if p.startswith("/api/v1/stories/JSW-9/"):  # JSW-73: a story and its steps
            if p.endswith("/edges/") and (body or {}).get("depends_on") == "JSW-10":
                return self.send(409, {"error": "JSW-11 → JSW-10 would close a cycle"})
            if m == "GET":
                return self.send(200, {"key": "JSW-9", "state": "collecting",
                                       "features": [{"key": "JSW-10", "state": "ready"}]})
            return self.send(201, {"ok": True, "method": m, "path": p, "body": body})
        if p.startswith("/api/v1/stories/"):
            return self.send(404, {"error": "JSW-1 isn't a story here"})
        if p == "/api/v1/projects/p/epics/":  # JSW-76: a project's epics
            if m == "GET":
                return self.send(200, {"epics": [{"key": "JSW-70", "total": {"done": 2, "left": 3, "unknown": 0}}],
                                       "count": 1})
            return self.send(201, {"key": "JSW-71", "read": True, "body": body})
        if p.startswith("/api/v1/epics/JSW-70/"):
            if p.endswith("/links/") and (body or {}).get("target") == "9":
                return self.send(409, {"error": "idea 9 is on JSW-70 already"})
            if m == "GET":
                return self.send(200, {"key": "JSW-70", "total": {"done": 2, "left": 3, "unknown": 0}})
            return self.send(201, {"ok": True, "method": m, "path": p, "body": body})
        if p.startswith("/api/v1/epics/"):
            return self.send(404, {"error": "JSW-1 isn't an Epic of this project"})
        if p == "/api/v1/recap/":   # JSW-56
            if q.get("session") == "nobody":
                return self.send(404, {"error": "no session nobody"})
            if q.get("as") == "markdown":
                return self.send(200, {"markdown": "# Recap: lead-1 for admin\n\n## Handover\n**Missing**: lead-1 ended without a handover.\n"})
            return self.send(200, {"window": {"session": q.get("session")}, "handover": {"state": "missing"}, "query": q})
        if p == "/api/v1/agent/lead/4/brief/":  # JSW-59: a lead's brief alone
            if q.get("version") == "9":
                return self.send(404, {"error": "lead-0 has no handover brief v9"})
            return self.send(200, {"lead": {"id": 4, "label": "lead-0"}, "version": int(q.get("version", 3)),
                                   "text": "The user wants 'blue'.\nNext: $HOME", "how": "lead", "query": q})
        if p.startswith("/api/v1/agent/lead/threads/"):  # backlog 992
            if m == "GET":
                n = CONFIG.get("threads_changed", 0)   # mark and seen/ are what listing used to mark them read with (JSW-169)
                return self.send(200, {"changed": [{"number": 10001 + i, "id": 3 + i, "change": "edited"} for i in range(n)],
                                       "threads": [{"id": 3, "text": "כחול או ירוק?", "waits_on": "user"}], "counts": {"open": 1, "closed": 0},
                                       "mark": 8 if token == "tok-lead" else None, "query": q})
            if token != "tok-lead":
                return self.send(403, {"error": "manager-1 is a manager: plan is the lead conversation's"})
            if p.endswith("/seen/"):
                CONFIG["threads_changed"] = 0
                return self.send(200, {"unread": 0})
            if p.endswith("/read/"):
                n = CONFIG.get("threads_changed", 0)
                if wrong := [x for x in body["changes"] if x not in range(10001, 10001 + n)]:
                    return self.send(409, {"error": f"no unread change of the user's has the number {wrong[0]}"})
                CONFIG["threads_changed"] = n - len(body["changes"])
                return self.send(200, {"read": body["changes"], "unread": CONFIG["threads_changed"]})
            if CONFIG.get("thread_refused"):
                return self.send(409, {"error": CONFIG["thread_refused"]})
            return self.send(201 if p.endswith("/threads/") else 200, {"id": 3, **(body or {})})
        if p == "/api/v1/agent/lead/7/brief/":
            return self.send(404, {"error": "lead-7 has no handover brief"})
        if p == "/api/v1/agent/lead/instructions/":
            return self.send(200, {"version": 3, "text": "- rule 'one'\n- $HOME stays", "by": "admin", "versions": []})
        if p == "/api/v1/agent/lead/handover/" and m == "PUT":
            if token != "tok-lead":
                return self.send(403, {"error": "manager-1 is a manager: a handover is the lead conversation's"})
            if len(body["text"].encode()) > 100000:
                return self.send(400, {"error": "the brief is too long for the next lead's start command: …"})
            return self.send(200, {"session": "lead-1", "handover": {"version": 1, "how": "lead", "text": body["text"]}})
        # JSW-62: a project's jobs. Job 5's state is CONFIG["job"] (planning until a test says otherwise); job 6 refuses.
        if p == "/api/v1/jobs/kinds/":  # JSW-63
            return self.send(200, {"kinds": [{"id": 1, "name": "architecture-review"}], "contract": {"key": "jsw-job"}})
        if p == "/api/v1/projects/p/jobs/":
            if m == "POST":
                return self.send(201, {"id": 5, "state": "planning", "sent": body})
            return self.send(200, {"jobs": [{"id": 5, "state": CONFIG.get("job", "planning")}]})
        jm = re.match(r"^/api/v1/jobs/(\d+)/(.*)$", p)
        if jm:
            jid, rest = int(jm.group(1)), jm.group(2)
            if jid == 6 and m == "POST":
                return self.send(409, {"error": "job 6 is planning: agents start in its run step"})
            if jid not in (5, 6):
                return self.send(404, {"error": "Not found."})
            if m == "GET" and rest == "":
                return self.send(200, {"id": jid, "state": CONFIG.get("job", "planning")})
            if rest == "agents/":
                return self.send(201, {"id": 41, "kind": "agent", "job": jid, "job_node": body["node"], "sent": body})
            return self.send(200, {"id": jid, "state": CONFIG.get("job", "planning"), "sent": body, "route": rest})
        # Jobs version 2: job 5's state is CONFIG["machine"] ({status, at, card}); job 6 refuses.
        shown = {"status": "running", "at": "planning", "card": None, **CONFIG.get("machine", {})}
        if p == "/api/v1/machines/":
            return self.send(200, {"machines": [{"name": "web-research", "error": "", "starts_as": {
                "topic": "t", "extraRounds": 1, "roles": {"writer": {"model": "opus", "tools": []}}}}]})
        if p in ("/api/v1/projects/p/machine-jobs/", "/api/v1/machine-jobs/"):
            if m == "POST":
                return self.send(201, {"id": 5, **shown, "sent": body})
            return self.send(200, {"jobs": [{"id": 5, "project": "p", **shown}, {"id": 7, "project": "q", **shown}]})
        jm = re.match(r"^/api/v1/machine-jobs/(cards/)?(\d+)/(.*)$", p)
        if jm:
            if m == "POST" and int(jm.group(2)) == 6:
                return self.send(409, {"error": "this card is answered already: approve, by admin"})
            return self.send(200, {"id": 5, **shown, "sent": body})
        return self.send(500, "<h1>stub: no route</h1>", "text/html")

    do_GET = do_POST = do_PATCH = do_PUT = do_DELETE = handle_any

srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
with open(sys.argv[1], "w") as f:
    f.write(str(srv.server_address[1]))
srv.serve_forever()
PY
python3 -I "$TMP/stub/stub.py" "$TMP/port" & STUB_PID=$!
for _ in $(seq 1 50); do [ -s "$TMP/port" ] && break; sleep 0.1; done
[ -s "$TMP/port" ] || { echo "test: the stub server didn't start" >&2; exit 1; }
BASE="http://127.0.0.1:$(cat "$TMP/port")"

export JSW_URL="$BASE" XDG_CONFIG_HOME="$TMP/config"
unset JSW_TOKEN JSW_PROJECT CLAUDE_CODE_SESSION_ID   # no conversation, until a test says which
J() { bash "$JSW_SH" "$@"; }
last() { curl -s "$BASE/stub/last" | jq -c "$@"; }
stub() { curl -s -X POST -H 'Content-Type: application/json' --data "$2" "$BASE/stub/$1" >/dev/null; }
OUT="$TMP/out"; ERR="$TMP/err"
run() { J "$@" >"$OUT" 2>"$ERR"; }

echo "== jsw.sh against a stub ($BASE) =="

# 1. usage, the handshake, an app that isn't there ---------------------------
run; rc "no command -> 2" 2 $?
run frobnicate; rc "unknown command -> 2" 2 $?
run wait; rc "wait without a run -> 2" 2 $?
run wait 11 --until never; rc "wait --until never -> 2" 2 $?
run wait 11 --timeout 1m30; rc "a duration like 1m30 -> 2" 2 $?
run version; rc "version -> 0" 0 $?
eq "version shows the app's" '{"api":1,"events":1}' "$(jq -c .app "$OUT")"
stub config '{"api": 2}'
run status; rc "an app with another API version -> 7" 7 $?
has "the mismatch is said" "speaks API 2" "$(cat "$ERR")"
stub config '{"api": 1, "events": 2}'
run status; rc "an app with another events version -> 7" 7 $?
stub config '{"api": null, "events": 1}'
run status; rc "an app without status/version -> 7" 7 $?
stub config '{"api": 1, "events": 1}'
JSW_URL=http://127.0.0.1:9 J status >/dev/null 2>"$ERR"; rc "no app at the URL -> 6" 6 $?
has "unreachable names the URL" "no app answers at http://127.0.0.1:9" "$(cat "$ERR")"
JSW_URL=ftp://x J status >/dev/null 2>&1; rc "a non-http URL -> 2" 2 $?

# 2. login, the token file, whoami, logout -----------------------------------
run login --code bad; rc "a bad start code -> 5" 5 $?
has "its reason is the app's" "isn't valid" "$(cat "$ERR")"
run login --code good; rc "login -> 0" 0 $?
TF=$(jq -r .token_file "$OUT")
eq "the session is printed" "manager-1" "$(jq -r .session.label "$OUT")"
case "$(cat "$OUT")" in *tok-1*) _c no "the token is never printed" ;; *) _c ok "the token is never printed" ;; esac
eq "the token file is 0600" "600" "$(stat -c %a "$TF")"
eq "its folder is 0700" "700" "$(stat -c %a "$(dirname "$TF")")"
KEY="http_127.0.0.1_$(cat "$TMP/port")"
eq "outside a conversation the file is the URL's no-conversation one" "$KEY.no-conversation.json" "$(basename "$TF")"
run whoami; rc "whoami -> 0" 0 $?
eq "whoami sends the stored token" '"Bearer tok-1"' "$(last .auth)"
eq "and no conversation outside one" '""' "$(last .conversation)"
JSW_TOKEN=nope J whoami >/dev/null 2>"$ERR"; rc "JSW_TOKEN wins, and a bad one -> 3" 3 $?
has "a 401 says how to get a new token" "jsw login --request" "$(cat "$ERR")"
run logout; rc "logout -> 0" 0 $?
[ -e "$TF" ] && _c no "logout removes the token file" || _c ok "logout removes the token file"
run whoami; eq "without a token the app sees nobody" "none" "$(jq -r .kind "$OUT")"
run run executor JSW-2 --fresh; rc "a write without a token -> 5" 5 $?
has "the refusal says to log in" "jsw login --request" "$(cat "$ERR")"
J login --code good >/dev/null

# 2b. a token per conversation, the id on every call (JSW-55) ----------------
run login --code lead; rc "a lead's code outside a conversation -> 5" 5 $?
has "the app says where it is exchanged" "from inside its Claude Code conversation" "$(cat "$ERR")"
CLAUDE_CODE_SESSION_ID="not an id" J whoami >/dev/null 2>"$ERR"; rc "a CLAUDE_CODE_SESSION_ID that isn't an id -> 2" 2 $?
export CLAUDE_CODE_SESSION_ID=conv-A
run whoami; eq "a conversation has no token until it logs in (the no-conversation file isn't its)" "none" "$(jq -r .kind "$OUT")"
eq "yet it says who it is on every call" '"conv-A"' "$(last .conversation)"
printf '{"url": "%s", "token": "tok-1"}\n' "$BASE" > "$TMP/config/jira-sdlc/jsw/$KEY.json"   # the layout before JSW-55
run whoami; eq "the old per-URL file is never read as this conversation's" "none" "$(jq -r .kind "$OUT")"
run login --code lead; rc "the lead's login from its conversation -> 0" 0 $?
LF=$(jq -r .token_file "$OUT")
eq "the exchange names the conversation" '"conv-A"' "$(last .conversation)"
eq "the file is keyed by the URL and the conversation" "$KEY.conv-A.json" "$(basename "$LF")"
eq "it is 0600" "600" "$(stat -c %a "$LF")"
eq "the login says which conversation it bound" "conv-A" "$(jq -r .conversation "$OUT")"
case "$(cat "$OUT")" in *tok-lead*) _c no "the lead's token is never printed" ;; *) _c ok "the lead's token is never printed" ;; esac
run whoami; rc "whoami as the lead -> 0" 0 $?
eq "the token and the conversation go on every call" '["Bearer tok-lead","conv-A"]' "$(last -c '[.auth, .conversation]')"
eq "whoami carries the away grant" '["merge"]' "$(jq -c .session.away.in_force "$OUT")"
run status; eq "a read says the conversation too" '"conv-A"' "$(last .conversation)"
CLAUDE_CODE_SESSION_ID=conv-B J whoami >"$OUT" 2>"$ERR"
eq "another conversation has no token: the app sees nobody" "none" "$(jq -r .kind "$OUT")"
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-B J whoami >/dev/null 2>"$ERR"; rc "the lead's token from another conversation -> 3" 3 $?
has "the app names the bound conversation" "lead-1 is bound to conversation conv-A" "$(cat "$ERR")"
has "and jsw says where a lead's code comes from" "Settings → Lead" "$(cat "$ERR")"
( unset CLAUDE_CODE_SESSION_ID; JSW_TOKEN=tok-lead J whoami >/dev/null 2>"$ERR" ); rc "the lead's token from no conversation -> 3" 3 $?
CLAUDE_CODE_SESSION_ID=conv-B J logout >/dev/null
[ -e "$LF" ] && _c ok "a logout elsewhere leaves this conversation's token" || _c no "a logout elsewhere leaves this conversation's token"
[ -e "$TF" ] && _c ok "and the no-conversation one" || _c no "and the no-conversation one"

# 2c. what the lead does under away mode's boxes, and relays -----------------
run ask answer 8 --allow --note "read only"; rc "the lead decides a permission card (its away box) -> 0" 0 $?
eq "allow and its note are sent" '{"allow":true,"note":"read only"}' "$(last -c .body)"
run ask answer 8 --deny; eq "a deny" '{"allow":false}' "$(last -c .body)"
run ask answer 7 --allow; rc "--allow on a question card -> 5" 5 $?
run ask answer 8 --allow --deny; rc "--allow and --deny -> 2" 2 $?
run ask answer 8 --allow --option Yes; rc "--allow with --option -> 2" 2 $?
run ask answer 7 --option yes --note x; rc "--note without a decision -> 2" 2 $?
run ask answer 7 --option yes --relayed; rc "ask answer --relayed -> 0" 0 $?
eq "the user's own answer is marked relayed" '{"answers":[{"id":"q1","pick":["Yes (Recommended)"]}],"relayed":true}' "$(last -c .body)"
run ask answer 7 --recommended --relayed; rc "--relayed names the user's option, never the recommended -> 2" 2 $?
run approve JSW-1; rc "approve (its away box) -> 0" 0 $?
eq "it approves on the issue's project" "POST /api/v1/projects/p/issues/JSW-1/review/approve/" "$(last -r '"\(.method) \(.path)"')"
run approve; rc "approve without a key -> 2" 2 $?
run logout; rc "the lead's logout -> 0" 0 $?
[ -e "$LF" ] && _c no "it removes this conversation's token" || _c ok "it removes this conversation's token"

# 2d. signing in by a link the user approves ----------------------------------
export JSW_LOGIN_RETRY_S=0.1
D="$TMP/config/jira-sdlc/jsw"; RF="$D/$KEY.conv-A.request"; TA="$D/$KEY.conv-A.json"
no_secret() { case "$(cat "$OUT" "$ERR")" in *sec-*|*tok-*) _c no "$1" ;; *) _c ok "$1" ;; esac; }
run login --request --label deploys --scopes read,run --lane JSW-1 --hours 6; rc "login --request -> 0" 0 $?
eq "it ends at once, with the link and the check code" '["http://127.0.0.1:8790/allow/abc1","KXT-479"]' "$(jq -c '[.link, .check]' "$OUT")"
eq "and says what comes next" "jsw login --wait" "$(jq -r .next "$OUT")"
eq "it asks for what was named" '{"label":"deploys","scopes":["read","run"],"lane":["JSW-1"],"hours":6}' "$(last -c .body)"
eq "for this conversation, with no token" '["conv-A",""]' "$(last -c '[.conversation, .auth]')"
no_secret "its secret is never printed"
eq "the secret is kept 0600" "600" "$(stat -c %a "$RF")"
eq "in the 0700 folder" "700" "$(stat -c %a "$D")"
stub config '{"login_state": "allowed"}'
run login --wait; rc "login --wait, allowed -> 0" 0 $?
eq "it answers as login --code does" '["deploys","conv-A","'"$TA"'"]' "$(jq -c '[.session.label, .conversation, .token_file]' "$OUT")"
no_secret "neither the secret nor the token is printed"
eq "the token is this conversation's file" "tok-1" "$(jq -r .token "$TA")"
eq "0600" "600" "$(stat -c %a "$TA")"
[ -e "$RF" ] && _c no "the request's file is gone" || _c ok "the request's file is gone"
run whoami; eq "the token is used from then on" '"Bearer tok-1"' "$(last .auth)"
run login --wait; rc "nothing waits -> 4" 4 $?

# asked again: what the conversation had, its end near or past
stub config '{"ends_in": 1200}'
run whoami; has "an answer near the session's end says so" "ends in 20 min" "$(cat "$ERR")"
has "and how to go on" "jsw login --request --again" "$(cat "$ERR")"
run runs cost 10 11; eq "once a command, however many calls" "1" "$(grep -c 'ends in' "$ERR")"
stub config '{"ends_in": 0}'
run whoami; eq "nothing otherwise" "" "$(cat "$ERR")"
JSW_TOKEN=nope J whoami >/dev/null 2>"$ERR"; has "a 401 where a session was says --again" "login --request --again" "$(cat "$ERR")"
run login --request --again; rc "login --request --again -> 0" 0 $?
eq "it asks for the label, scopes, lane and hours it had" '{"again":true,"label":"deploys","scopes":["read","run"],"lane":["JSW-1"],"hours":6}' "$(last -c .body)"
run login --request --again --hours 2; eq "an option given wins, and the request before is replaced" '[2,"sec-2"]' "$(last -c '[.body.hours, .body.replaces]')"
CLAUDE_CODE_SESSION_ID=conv-B J login --request --again >/dev/null 2>"$ERR"; rc "--again with no session before -> 4" 4 $?

# denied, ended, and what a wait lives through
stub config '{"login_state": "denied"}'
run login --wait; rc "denied -> 8" 8 $?
has "said plainly" "the user denied the sign-in" "$(cat "$ERR")"
[ -e "$TA" ] && _c ok "the token it had stays" || _c no "the token it had stays"
J login --request >/dev/null; stub config '{"login_state": "ended"}'
run login --wait; rc "ended unanswered -> 9" 9 $?
[ -e "$RF" ] && _c no "its file is gone" || _c ok "its file is gone"
J login --request >/dev/null; stub config '{"login_wait": 5, "login_drop": 2, "login_503": 2}'
J login --wait >"$OUT" 2>"$ERR" & W=$!
sleep 1.2; kill -0 "$W" 2>/dev/null && _c ok "a lost connection and a restarting app are waited out" || _c no "a lost connection and a restarting app are waited out"
stub config '{"login_state": "allowed"}'
wait "$W"; rc "and the answer still arrives -> 0" 0 $?
eq "said once" "1" "$(grep -c 'does not answer now' "$ERR")"
stub config '{"login_wait": 0}'; J login --request >/dev/null; stub config '{"login_wait": 5}'
J login --wait >"$OUT" 2>"$ERR" & W=$!
sleep 0.8; cp "$RF" "$TMP/older.request"; jq '.secret = "sec-newer"' "$TMP/older.request" > "$RF"   # asked again meanwhile
stub config '{"login_state": "ended"}'
wait "$W"; rc "a wait whose request a newer one replaced -> 9" 9 $?
eq "it leaves the newer request's secret" "sec-newer" "$(jq -r .secret "$RF" 2>/dev/null)"
has "and names the wait for it" "jsw login --wait waits for it" "$(cat "$ERR")"
rm -f "$RF"; stub config '{"login_wait": 0}'
J login --request >/dev/null; stub config '{"login_state": "allowed", "version_503": 2}'
run login --wait; rc "a wait started while the app restarts waits that out too -> 0" 0 $?
J login --request >/dev/null; stub config '{"events": 2}'
run login --wait; rc "but not a version it doesn't speak -> 7" 7 $?
stub config '{"events": 1}'
stub config '{"login_wait": 0, "collect_drop": 1}'
J login --request >/dev/null; stub config '{"login_state": "allowed"}'
run login --wait; rc "the token's own answer lost -> 5, never asked for twice" 5 $?
has "and says to ask again" "ask again, jsw login --request" "$(cat "$ERR")"
stub config '{"login_minutes": -3}'; J login --request >/dev/null; stub config '{"login_minutes": 10, "login_503": 99}'
run login --wait; rc "an app gone past the request's end -> 6" 6 $?
stub config '{"login_503": 0, "login_refuse": true}'
run login --request; rc "refused by the app -> 5" 5 $?
has "with its reason" "wait for the user already" "$(cat "$ERR")"
stub config '{"login_refuse": false}'
J login --request >/dev/null; stub config '{"login_n": 77}'
run login --wait; rc "a request the app doesn't know -> 4" 4 $?

# the address of the link: the user's browser may reach the app elsewhere (an SSH tunnel's end)
run login --request --web http://localhost:18790/; eq "--web is the link's address" "http://localhost:18790" "$(jq -r '.link | split("/allow/")[0]' "$OUT")"
CLAUDE_CODE_SESSION_ID=conv-B J login --request >"$OUT" 2>"$ERR"
eq "remembered for this app, in the next conversation too" "http://localhost:18790" "$(jq -r '.link | split("/allow/")[0]' "$OUT")"
JSW_WEB_URL=http://pc2:8790 J login --request >"$OUT" 2>"$ERR"; eq "JSW_WEB_URL names it too" "http://pc2:8790" "$(jq -r '.link | split("/allow/")[0]' "$OUT")"
run login --request --web app; eq "--web app: the app's own again" "http://127.0.0.1:8790" "$(jq -r '.link | split("/allow/")[0]' "$OUT")"
run login --request; eq "and it stays so" "http://127.0.0.1:8790" "$(jq -r '.link | split("/allow/")[0]' "$OUT")"
run login --request --web localhost:18790; rc "an address that isn't a URL -> 2" 2 $?

# one command for a terminal, and what doesn't go together
stub config '{"login_next": "allowed"}'
run login --request --wait; rc "login --request --wait -> 0" 0 $?
has "its link is said before it waits, on stderr" "/allow/" "$(cat "$ERR")"
has "with the check code" "KXT-479" "$(cat "$ERR")"
eq "and stdout is one document, the session's" "deploys" "$(jq -r .session.label "$OUT")"
stub config '{"login_next": "pending"}'
run login; rc "login alone -> 2" 2 $?
run login --code good --request; rc "--code with --request -> 2" 2 $?
run login --wait --hours 2; rc "--wait with an option of a request -> 2" 2 $?
run login --request --hours two; rc "--hours that isn't a number -> 2" 2 $?
J login --request >/dev/null; run logout
[ -e "$RF" ] || [ -e "$TA" ] && _c no "logout forgets the token and the waiting request" || _c ok "logout forgets the token and the waiting request"
J login --code lead >/dev/null; run login --request --again; rc "a lead asks for no manager's sign-in again -> 4" 4 $?
J logout >/dev/null
unset CLAUDE_CODE_SESSION_ID
run ask answer 8 --allow; rc "a manager's decision of a permission card -> 5" 5 $?
has "the app says it is the user's" "that is the user's" "$(cat "$ERR")"
run approve JSW-1; rc "a manager's approve -> 5" 5 $?

# 3. status, issue ------------------------------------------------------------
run status; rc "status -> 0" 0 $?
eq "status lists every row" 2 "$(jq '.rows | length' "$OUT")"
run status --project o
eq "status --project keeps its rows" '["OTH-1"]' "$(jq -c '[.rows[].key]' "$OUT")"
eq "and says whether they are live" false "$(jq .live "$OUT")"
run issue JSW-1; rc "issue -> 0" 0 $?
eq "issue is the work read" "/api/v1/issues/JSW-1/work/" "$(last -r .path)"
run issue JSW-404; rc "an issue nothing names -> 4" 4 $?

# 4. run: new, the choice, revise, profiles -----------------------------------
run run executor JSW-1; rc "a run whose last one has a session, no flag -> 5" 5 $?
eq "the choice is on stdout" '["revise","fresh"]' "$(jq -c .choose "$OUT")"
eq "with the warm cache" true "$(jq .warm "$OUT")"
eq "and a warm resume's first request" 0.06 "$(jq .revise_first_usd "$OUT")"
eq "and a fresh run's start" 0.86 "$(jq '.fresh_start_usd * 100 | round / 100' "$OUT")"
has "the reason names both flags" "--revise --note FILE" "$(cat "$ERR")"
printf 'fix the test\n' > "$TMP/note"
run run executor JSW-1 --fresh --note "$TMP/note"; rc "run --fresh -> 0" 0 $?
eq "it queues in the issue's instance" "/api/v1/projects/p/instances/5/runs/" "$(last -r .path)"
eq "with the kind and the note" '{"kind":"executor","note":"fix the test"}' "$(last .body)"
run run reviewer JSW-2 --profile opus; rc "a first run needs no flag; a profile by name -> 0" 0 $?
eq "the profile's id is sent" '{"kind":"reviewer","note":"","profile":3}' "$(last .body)"
run run reviewer JSW-2 --profile old; rc "a retired profile -> 4" 4 $?
run run executor JSW-1 --revise; rc "--revise without a note -> 2" 2 $?
run run executor JSW-1 --revise --profile opus --note "$TMP/note"; rc "--revise with a profile -> 2" 2 $?
run run executor JSW-1 --anyway; rc "--anyway without --revise -> 2" 2 $?
stub config '{"room": {"context": 820000, "limit": 900000, "state": "little"}}'
run run executor JSW-1; rc "a session with little room left -> 5" 5 $?
eq "the choice says how much" '[["revise","fresh"],820000,900000]' "$(jq -c '[.choose, .room.context, .room.limit]' "$OUT")"
has "and names --anyway" "820000 of its 900000 tokens" "$(cat "$ERR")"
has "the fresh run's note is the report" "with its report (jsw run show 10) as the note" "$(cat "$ERR")"
run run executor JSW-1 --revise --anyway --note "$TMP/note"; rc "--revise --anyway -> 0" 0 $?
eq "it is sent" true "$(last .body.anyway)"
stub config '{"room": {"context": 905000, "limit": 900000, "state": "none"}}'
run run executor JSW-1; rc "a session at its limit -> 5" 5 $?
eq "only a fresh run is a choice" '["fresh"]' "$(jq -c .choose "$OUT")"
stub config '{"room": null}'
run run executor JSW-1 --revise --fresh; rc "--revise and --fresh -> 2" 2 $?
printf 'and the docs\n' | J run executor JSW-1 --revise --note - >"$OUT" 2>"$ERR"; rc "--revise --note - (stdin) -> 0" 0 $?
eq "it revises the latest run" "/api/v1/projects/p/runs/10/revise/" "$(last -r .path)"
eq "with the note" '{"note":"and the docs"}' "$(last .body)"
run run reviewer JSW-1 --revise --note "$TMP/note"; rc "revising a running run -> 5" 5 $?
has "it says so" "reviewer run 11 of JSW-1 is running: it is under way" "$(cat "$ERR")"
# JSW-177: how the latest run goes on is the app's to say (go_on); one that was stopped goes on too.
stub config '{"run10": {"status": "cancelled", "go_on": {"from": 10, "how": "continue", "refused": ""}}}'
run run executor JSW-1; rc "a cancelled run, no flag -> 5" 5 $?
eq "its session is a choice" '["resume","revise","fresh"]' "$(jq -c .choose "$OUT")"
eq "with the rule's answer" '{"from":10,"how":"continue","refused":""}' "$(jq -c .go_on "$OUT")"
has "the reason names the way on" "stopped (cancelled) and its session can go on: jsw run resume 10 [--note FILE]" "$(cat "$ERR")"
run run executor JSW-1 --revise --note "$TMP/note"; rc "--revise on a cancelled run -> 0" 0 $?
eq "it is the latest run's" "/api/v1/projects/p/runs/10/revise/" "$(last -r .path)"
stub config '{"run10": {"status": "failed", "outcome": "limit_stopped", "go_on": {"from": 10, "how": "resume", "refused": ""}}}'
run run executor JSW-1; rc "one stopped on the usage limit, no flag -> 5" 5 $?
has "it says which stop" "stopped (on the usage limit)" "$(cat "$ERR")"
stub config '{"run10": {"go_on": {"from": 9, "how": "continue", "refused": ""}}}'
run run executor JSW-1; has "a change that never reached it" "stopped (what was asked after it never started)" "$(cat "$ERR")"
stub config '{"run10": {"go_on": {"from": 10, "how": "continue", "refused": "run 10 is still stopping: try again in a few seconds"}}}'
run run executor JSW-1; rc "one the app refuses, no flag -> 5" 5 $?
eq "the refusal is the app's" "jsw: run 10 is still stopping: try again in a few seconds" "$(cat "$ERR")"
run run executor JSW-1 --revise --note "$TMP/note"; rc "and with --revise -> 5" 5 $?
eq "the same words" "jsw: run 10 is still stopping: try again in a few seconds" "$(cat "$ERR")"
stub config '{"run10": {"go_on": {"from": 10, "how": "continue", "refused": "Claude Code has deleted the conversation of run 10 from the disk: start a fresh run"}}}'
run run executor JSW-1; rc "one whose conversation is deleted, no flag -> 5" 5 $?
eq "it names the flag that does it" "jsw: Claude Code has deleted the conversation of run 10 from the disk: start a fresh run (--fresh)" "$(cat "$ERR")"
run run executor JSW-1 --revise --note "$TMP/note"; rc "and with --revise -> 5" 5 $?
has "the flag too" "start a fresh run (--fresh)" "$(cat "$ERR")"
run run executor JSW-1 --fresh; rc "which does it -> 0" 0 $?
stub config '{"run10": {"status": "cancelled", "go_on": {"from": null, "how": "start", "refused": ""}}}'
run run executor JSW-1 --revise --note "$TMP/note"; rc "--revise with no conversation anywhere -> 5" 5 $?
has "it is run anew" "ended before it had a conversation, and none before it had one: run it without --revise" "$(cat "$ERR")"
run run executor JSW-1; rc "and without a flag it is -> 0" 0 $?
eq "as a new run" "/api/v1/projects/p/instances/5/runs/" "$(last -r .path)"
stub config '{"run10": {}}'
run run executor JSW-404 --fresh; rc "run on an unknown issue -> 4" 4 $?
timeout 10 bash "$JSW_SH" run executor JSW-2 --note >/dev/null 2>&1; rc "a flag without its value -> 2 (never a loop)" 2 $?
run run executor JSW-2 --note "$TMP/no-such-note"; rc "a note file that isn't there -> 2" 2 $?
eq "and it stops before any call but the handshake" "/status/version/" "$(last -r .path)"
run backlog add --project p --title t --what-file "$TMP/no-such"; rc "a what-file that isn't there -> 2" 2 $?

# 5. run show, runs cost ------------------------------------------------------
run run show 10; rc "run show -> 0" 0 $?
eq "run show is the run's detail" "done." "$(jq -r .report "$OUT")"
run run show 99; rc "run show of no run -> 4" 4 $?
# JSW-65: run resume RUN [--now], through the run's own project.
run run resume 12 --now; rc "run resume --now -> 0" 0 $?
eq "it resumes on the run's project, now" 'POST /api/v1/projects/p/runs/12/resume/ {"now":true}' \
  "$(last -r '.method + " " + .path + " " + (.body | tojson)')"
eq "the answer is the resume" 22 "$(jq .id "$OUT")"
run run resume 12; rc "run resume, its resume already queued -> 5" 5 $?
eq "without --now it waits for the reset" '{"now":false}' "$(last -c .body)"
has "the refusal says --now" "--now resumes now" "$(cat "$ERR")"
run run resume 99 --now; rc "run resume of no run -> 4" 4 $?
run run resume; rc "run resume without a run -> 2" 2 $?
run run resume 12 --later; rc "run resume with an unknown flag -> 2" 2 $?
run run resume x; rc "run resume of a run that isn't a number -> 2" 2 $?
# JSW-177: the way on for any run that stopped, with a note or without one.
run run resume 13; rc "run resume of a cancelled run -> 0" 0 $?
eq "with nothing said" 'POST /api/v1/projects/p/runs/13/resume/ {"now":false}' "$(last -r '.method + " " + .path + " " + (.body | tojson)')"
eq "the answer is the run that goes on" '[23,13]' "$(jq -c '[.id, .revises]' "$OUT")"
run run resume 13 --note "$TMP/note" --anyway; rc "with a note and --anyway -> 0" 0 $?
eq "both are sent" '{"now":false,"note":"fix the test","anyway":true}' "$(last -c .body)"
python3 -c 'print("ש" * 3000)' > "$TMP/hebrew"
run run resume 13 --note "$TMP/hebrew"; rc "a long note in Hebrew -> 0" 0 $?
eq "arrives whole" 3000 "$(last .body.note | jq -r 'length')"
eq "and undamaged" 0 "$(last -r .body.note | grep -c $'\xef\xbf\xbd')"
printf 'from stdin\n' | J run resume 13 --note - >"$OUT" 2>"$ERR"; rc "--note - (stdin) -> 0" 0 $?
eq "is the note" '"from stdin"' "$(last .body.note)"
run run resume 10; rc "of a run that finished -> 5" 5 $?
has "the refusal is the app's" "run 10 finished its work: say what to change" "$(cat "$ERR")"
eq "of a recent one nothing more is said" "" "$(run run resume 13; cat "$ERR")"
run run resume 15; rc "one that ended 40 days ago goes on, unasked -> 0" 0 $?
eq "and stderr says so" "jsw: it goes on with a conversation that ended 2026-11-20 09:30 UTC, 40 days ago; its issue JSW-1 is Done" "$(cat "$ERR")"
eq "the answer is as ever" 25 "$(jq .id "$OUT")"
run run resume 16; rc "a plan whose request had failed -> 0" 0 $?
eq "that too" "jsw: it goes on with a conversation that ended 2026-12-28 09:30 UTC, 1 day ago; its backlog request 12 had failed, and comes back with its items" "$(cat "$ERR")"
run run resume 13 --note; rc "--note without a file -> 2" 2 $?
run run resume 13 --note "$TMP/no-such-note"; rc "a note file that isn't there -> 2" 2 $?
# JSW-177: run cancel RUN, through the run's own project; the app says who may.
run run cancel 11; rc "run cancel -> 0" 0 $?
eq "it cancels on the run's project" 'POST /api/v1/projects/p/runs/11/cancel/ {}' "$(last -r '.method + " " + .path + " " + (.body | tojson)')"
eq "the answer is the run, still stopping" '["cancelled","cancelled by manager-1 for admin",null]' "$(jq -c '[.status, .error, .finished]' "$OUT")"
run run cancel 14; rc "another issue's run -> 5" 5 $?
has "the refusal is the app's" "it isn't in its lane" "$(cat "$ERR")"
run run cancel 10; rc "a run that ended -> 5" 5 $?
has "it says what it is now" "run 10 is done" "$(cat "$ERR")"
run run cancel 99; rc "run cancel of no run -> 4" 4 $?
run run cancel; rc "run cancel without a run -> 2" 2 $?
run run cancel 10 11; rc "run cancel of two runs -> 2" 2 $?
run run cancel x; rc "run cancel of a run that isn't a number -> 2" 2 $?
# JSW-128: run relink RUN, through the run's own project.
run run relink 10; rc "run relink -> 0" 0 $?
eq "it relinks on the run's project" 'POST /api/v1/projects/p/runs/10/relink/ {}' \
  "$(last -r '.method + " " + .path + " " + (.body | tojson)')"
eq "the answer is the run, its PRs read again" "https://github.com/o/r/pull/7" "$(jq -r .pr_url "$OUT")"
run run relink 11; rc "run relink of a live run -> 5" 5 $?
has "the refusal is the app's" "relink reads a finished run" "$(cat "$ERR")"
run run relink 99; rc "run relink of no run -> 4" 4 $?
run run relink; rc "run relink without a run -> 2" 2 $?
run run relink 10 11; rc "run relink of two runs -> 2" 2 $?
run run relink x; rc "run relink of a run that isn't a number -> 2" 2 $?
run runs cost 10 11; rc "runs cost -> 0" 0 $?
eq "own cost and its window share (K = 0.5)" '[2.5,5]' "$(jq -c '[.runs[0].own_cost_usd, .runs[0].window_share_pct]' "$OUT")"
eq "an unmeasured run is null, not zero" '[null,null]' "$(jq -c '[.runs[1].own_cost_usd, .runs[1].window_share_pct]' "$OUT")"
eq "the total is the measured runs', the rest named" '[2.5,[11]]' "$(jq -c '[.own_cost_usd, .unmeasured]' "$OUT")"

# 6. wait ----------------------------------------------------------------------
run wait 10 --until end; rc "wait --until end on an ended run -> 0" 0 $?
eq "it wakes at once" "end" "$(jq -r .woke "$OUT")"
SECONDS=0
run wait 11 --timeout 2; rc "wait on a run with a pending ask -> 0" 0 $?
eq "a pending ask doesn't wake it (W1): timeout" "timeout" "$(jq -r .woke "$OUT")"
[ "$SECONDS" -ge 2 ] && _c ok "it waited the timeout" || _c no "it waited the timeout ($SECONDS s)"
CUR=$(jq -r .after "$OUT")
( sleep 1; stub emit '{"type": "run.started", "subject_type": "Run", "subject_id": 99, "payload": {}}'
  stub emit '{"type": "ask.answered", "subject_type": "RunAsk", "subject_id": 8, "payload": {"run": 11}}'
  stub emit '{"type": "ask.created", "subject_type": "RunAsk", "subject_id": 7, "payload": {"run": 11}}' ) & EMIT=$!
run wait 11 --until ask --timeout 20; rc "wait --until ask -> 0" 0 $?
wait "$EMIT"
eq "another run's event and an answer don't wake an ask wait" "ask" "$(jq -r .woke "$OUT")"
eq "it gives the ask" 7 "$(jq -r .ask.id "$OUT")"
eq "and the run" 11 "$(jq -r .run.id "$OUT")"
NEXT=$(jq -r .after "$OUT")
eq "its cursor is the waking event's" "$(jq -r .event.id "$OUT")" "$NEXT"
run wait 11 --after "$CUR" --timeout 5
eq "a wait from an older cursor sees the answer first" "ask.answered" "$(jq -r .event.type "$OUT")"
( sleep 1; stub emit '{"type": "run.finished", "subject_type": "Run", "subject_id": 11, "payload": {"status": "done"}}' ) & EMIT=$!
run wait 11 --until end --after "$NEXT" --timeout 20; rc "wait --until end -> 0" 0 $?
wait "$EMIT"
eq "the run's end wakes it" "end" "$(jq -r .woke "$OUT")"
run wait 404 --timeout 1; rc "wait on no run -> 4" 4 $?

# 7. ask answer ---------------------------------------------------------------
run ask answer 7 --recommended; rc "ask answer --recommended -> 0" 0 $?
eq "it picks the recommended option" '[{"id":"q1","pick":["Yes (Recommended)"]}]' "$(last -c .body.answers)"
eq "on the ask's run, in its project" "/api/v1/projects/p/runs/11/asks/7/answer/" "$(last -r .path)"
run ask answer 7 --option no; rc "ask answer --option -> 0" 0 $?
eq "an option by its label, any case" '["No"]' "$(last -c '.body.answers[0].pick')"
run ask answer 7 --option yes
eq "a recommended option without its tag" '["Yes (Recommended)"]' "$(last -c '.body.answers[0].pick')"
eq "an answer as the agent isn't marked relayed" '["answers"]' "$(last -c '.body | keys')"
run ask answer 7 --option maybe; rc "an option it doesn't have -> 5" 5 $?
has "the refusal lists the options" "Yes (Recommended) | No" "$(cat "$ERR")"
run ask answer 7 --option No --option Yes; rc "more options than questions -> 2" 2 $?
run ask answer 7; rc "neither --option nor --recommended -> 2" 2 $?
run ask answer 8 --recommended; rc "a permission card answered as a question -> 5" 5 $?
has "it says how one is decided, and whose it is" "--allow or --deny, by the user" "$(cat "$ERR")"
run ask answer 9 --recommended; rc "an ask that doesn't exist -> 4" 4 $?

# 8. backlog --------------------------------------------------------------------
run backlog list; rc "backlog without a project -> 2" 2 $?
run backlog list --project p --status new,triaged; rc "backlog list -> 0" 0 $?
eq "the filters are sent" '{"status":"new,triaged"}' "$(last -c .query)"
printf 'what it is\n' > "$TMP/what"
JSW_PROJECT=p J backlog add --title "A finding" --what-file "$TMP/what" --urgency soon --ref JSW-1 --ref x.md --run 10 >"$OUT"
eq "backlog add (JSW_PROJECT)" '{"title":"A finding","what":"what it is","urgency":"soon","run":10,"refs":["JSW-1","x.md"]}' "$(last -c .body)"
run backlog add --project p --what x; rc "backlog add without a title -> 2" 2 $?
run backlog triage 4 --project p
eq "backlog triage" "POST /api/v1/projects/p/backlog/items/4/triage/" "$(last -r '"\(.method) \(.path)"')"
run backlog show 4 --project p
eq "backlog show" "GET /api/v1/projects/p/backlog/items/4/" "$(last -r '"\(.method) \(.path)"')"
# JSW-127: the item's other writes.
run backlog edit 4 --project p --title T2 --what-file "$TMP/what" --urgency now --ref JSW-2 --ref y.md; rc "backlog edit -> 0" 0 $?
eq "backlog edit is a PATCH" "PATCH /api/v1/projects/p/backlog/items/4/" "$(last -r '"\(.method) \(.path)"')"
eq "of what was given, --ref as add_refs" '{"title":"T2","what":"what it is","urgency":"now","add_refs":["JSW-2","y.md"]}' "$(last -c .body)"
run backlog edit 4 --project p --ref JSW-3 --no-refs
eq "--no-refs clears first, whatever the order" '{"refs":[],"add_refs":["JSW-3"]}' "$(last -c .body)"
run backlog edit 4 --project p --no-refs
eq "--no-refs alone clears" '{"refs":[]}' "$(last -c .body)"
run backlog edit 4 --project p; rc "backlog edit with nothing -> 2" 2 $?
run backlog edit 4 --project p --what a --what-file "$TMP/what"; rc "backlog edit with --what and --what-file -> 2" 2 $?
run backlog edit 4 --project p --source lead; rc "backlog edit --source (not edit's) -> 2" 2 $?
run backlog edit x --project p --title T; rc "backlog edit of a non-number -> 2" 2 $?
# Backlog 1020: tags.
run backlog add --project p --title T --tag chat --tag "flaky test"
eq "backlog add --tag" '{"title":"T","tags":["chat","flaky test"]}' "$(last -c .body)"
run backlog edit 4 --project p --tag chat --no-tag runs --tag docs; rc "backlog edit --tag --no-tag -> 0" 0 $?
eq "--tag adds, --no-tag takes off" '{"add_tags":["chat","docs"],"remove_tags":["runs"]}' "$(last -c .body)"
run backlog edit 4 --project p --no-tag; rc "backlog edit --no-tag without a tag -> 2" 2 $?
run backlog list --project p --tag chat --tag runs --status new; rc "backlog list --tag -> 0" 0 $?
has "each --tag is sent" "/items/?tag=chat&tag=runs&status=new" "$(last -r .url)"
run backlog tags --project p; rc "backlog tags -> 0" 0 $?
eq "backlog tags" "GET /api/v1/projects/p/backlog/tags/" "$(last -r '"\(.method) \(.path)"')"
run backlog tags add chat "flaky test" --project p; rc "backlog tags add -> 0" 0 $?
eq "backlog tags add, one call a tag" '"POST /api/v1/projects/p/backlog/tags/ {\"name\":\"flaky test\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog tags rename chat "live chat" --project p
eq "backlog tags rename" '"PATCH /api/v1/projects/p/backlog/tags/chat/ {\"name\":\"live chat\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog tags merge pg --into playground --project p
eq "backlog tags merge" '"POST /api/v1/projects/p/backlog/tags/pg/merge/ {\"into\":\"playground\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog tags remove בדיקה --project p; rc "backlog tags remove -> 0" 0 $?
eq "backlog tags remove, its name encoded" "DELETE /api/v1/projects/p/backlog/tags/%D7%91%D7%93%D7%99%D7%A7%D7%94/" "$(last -r '"\(.method) \(.path)"')"
run backlog tags add --project p; rc "backlog tags add without a name -> 2" 2 $?
run backlog tags rename chat --project p; rc "backlog tags rename without the new name -> 2" 2 $?
run backlog tags merge pg --project p; rc "backlog tags merge without --into -> 2" 2 $?
run backlog tags drop pg --project p; rc "an unknown tags verb -> 2" 2 $?
run backlog tags; rc "backlog tags without a project -> 2" 2 $?
run backlog merge 4 --into 07 --project p; rc "backlog merge -> 0" 0 $?
eq "backlog merge" '"POST /api/v1/projects/p/backlog/items/4/merge/ {\"into\":7}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog merge 4 --project p; rc "backlog merge without --into -> 2" 2 $?
run backlog merge 4 --into x --project p; rc "backlog merge --into a non-number -> 2" 2 $?
run backlog reject 4 --reason "not ours" --project p; rc "backlog reject -> 0" 0 $?
eq "backlog reject" '"POST /api/v1/projects/p/backlog/items/4/reject/ {\"reason\":\"not ours\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog reject 4 --project p; rc "backlog reject without --reason -> 2" 2 $?
run backlog reject 4 --reason "" --project p; rc "backlog reject with an empty reason -> 2" 2 $?
run backlog reopen 4 --project p
eq "backlog reopen" '"POST /api/v1/projects/p/backlog/items/4/reopen/ {}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog done 4 --issue JSW-127 --project p; rc "backlog done -> 0" 0 $?
eq "backlog done" '"POST /api/v1/projects/p/backlog/items/4/done/ {\"issue\":\"JSW-127\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog done 4 --project p; rc "backlog done without --issue -> 2" 2 $?
run backlog done 4 --issue JSW-1; rc "backlog done without a project -> 2" 2 $?
run help; has "help lists the item's writes" "backlog list|add|show|edit|triage|merge|reject|reopen|done" "$(cat "$ERR")"
has "and says --ref adds" "--ref ADDS" "$(cat "$ERR")"
has "and done's form" "done ID --issue KEY" "$(cat "$ERR")"
run backlog request make 4 5 --title "Two" --project p
eq "request make" '{"items":[4,5],"title":"Two"}' "$(last -c .body)"
printf 'the full text\n' > "$TMP/text"
run backlog request edit 2 --title T2 --text-file "$TMP/text" --items 4,6 --project p
eq "request edit is a PATCH" "PATCH /api/v1/projects/p/backlog/requests/2/" "$(last -r '"\(.method) \(.path)"')"
eq "of what was given" '{"title":"T2","text":"the full text","items":[4,6]}' "$(last -c .body)"
run backlog request edit 2 --project p; rc "request edit with nothing -> 2" 2 $?
run backlog request plan 2 --profile opus --project p
eq "request plan, with a profile" '"/api/v1/projects/p/backlog/requests/2/plan/ {\"profile\":3}"' "$(last -c '"\(.path) \(.body | tojson)"')"
run backlog request discard 2 --project p
eq "request discard" "/api/v1/projects/p/backlog/requests/2/discard/" "$(last -r .path)"

# 8a. teams (JSW-61) -------------------------------------------------------------
run teams; rc "teams -> 0" 0 $?
eq "teams reads GET teams/" "GET /api/v1/teams/" "$(last -r '"\(.method) \(.path)"')"
eq "the teams, the default by name, the station" '[["acme","beta"],"acme","pc1"]' "$(jq -c '[[.teams[].name], .default, .station]' "$OUT")"
eq "each role's profile, model and effort" '{"profile":"sonnet-hi","model":"sonnet","effort":"high"}' "$(jq -c '.teams[0].roles.reviewer' "$OUT")"
eq "a role with no profile is the built-in's" '{"profile":null,"model":"sonnet","effort":"high"}' "$(jq -c '.teams[1].roles.reviewer' "$OUT")"
eq "the default is marked on its team" '[true,false]' "$(jq -c '[.teams[].default]' "$OUT")"
eq "and the built-in default is there" '{"model":"opus","effort":"high"}' "$(jq -c '.builtin.executor' "$OUT")"
run teams acme; rc "teams takes no argument -> 2" 2 $?
run backlog request plan 2 --team beta --project p; rc "request plan --team -> 0" 0 $?
eq "the team's name is sent as its id" '"/api/v1/projects/p/backlog/requests/2/plan/ {\"team\":2}"' "$(last -c '"\(.path) \(.body | tojson)"')"
run backlog request plan 2 --team beta --profile opus --project p
eq "--team and --profile together" '{"team":2,"profile":3}' "$(last -c .body)"
run backlog request plan 2 --project p
eq "without --team no team is sent (the app presets the default)" '{}' "$(last -c .body)"
run backlog request plan 2 --team gamma --project p; rc "an unknown team -> 4" 4 $?
has "the refusal lists the teams" "no team 'gamma': the teams are acme, beta" "$(cat "$ERR")"
eq "and nothing is planned" "/api/v1/teams/" "$(last -r .path)"
stub config '{"no_teams": true}'
run backlog request plan 2 --team acme --project p; rc "a team on a station with none -> 4" 4 $?
has "it says the built-in applies" "none (the built-in default applies)" "$(cat "$ERR")"
run teams; eq "no teams: no default" '[[],null]' "$(jq -c '[.teams, .default]' "$OUT")"
stub config '{"no_teams": false}'
run backlog request team 2 acme --project p; rc "request team -> 0" 0 $?
eq "request team" '"POST /api/v1/projects/p/backlog/requests/2/team/ {\"team\":1}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog request team 2 gamma --project p; rc "request team, an unknown team -> 4" 4 $?
run backlog request team 2 --project p; rc "request team without a name -> 2" 2 $?
run backlog request team x acme --project p; rc "request team of a non-number -> 2" 2 $?
run backlog request team 3 acme --project p; rc "request team on a request past planned (409) -> 5" 5 $?
has "its reason is the app's" "its team can't change" "$(cat "$ERR")"
run backlog request team 2 acme; rc "request team without a project -> 2" 2 $?
run help; has "help lists teams" "  teams " "$(cat "$ERR")"
has "and request plan's --team" "request plan ID [--team NAME] [--profile NAME]" "$(cat "$ERR")"
has "and request team" "request team ID NAME" "$(cat "$ERR")"

# 8b. backlog idea (JSW-54) ----------------------------------------------------
mp() { last -r '"\(.method) \(.path)"'; }
run help; has "help lists the idea verbs" "backlog idea list|add|show|edit|status|promote" "$(cat "$ERR")"
has "and the question verbs" "idea question answer ID N (--answer A | --answer-file F) [--relayed]" "$(cat "$ERR")"
run backlog idea list; rc "idea list without a project -> 2" 2 $?
run backlog idea list --project p --status seed,exploring --q 'teams idea'; rc "idea list -> 0" 0 $?
eq "idea list is GET ideas/" "GET /api/v1/projects/p/ideas/" "$(mp)"
eq "with its filters" '{"status":"seed,exploring","q":"teams idea"}' "$(last -c .query)"
printf 'what if teams had leads\n' > "$TMP/words"
printf '# Design\n\nthe body\n' > "$TMP/body"
JSW_PROJECT=p J backlog idea add --title Teams --words-file "$TMP/words" --body-file "$TMP/body" --source hub \
  --ref JSW-1 --ref x.md --conversation 12 --moment 2026-11-29T10:00:00Z >"$OUT" 2>"$ERR"; rc "idea add (JSW_PROJECT) -> 0" 0 $?
eq "idea add is POST ideas/" "POST /api/v1/projects/p/ideas/" "$(mp)"
eq "with every field" '{"title":"Teams","words":"what if teams had leads","body":"# Design\n\nthe body","source":"hub","conversation":12,"moment":"2026-11-29T10:00:00Z","refs":["JSW-1","x.md"]}' "$(last -c .body)"
printf 'from stdin\n' | J backlog idea add --project p --title T --words-file - --conversation sess-abc >"$OUT" 2>"$ERR"
eq "words from stdin; a session_id is a string" '{"title":"T","words":"from stdin","conversation":"sess-abc"}' "$(last -c .body)"
run backlog idea add --project p --words x; rc "idea add without a title -> 2" 2 $?
run backlog idea add --project p --title T --words a --words-file "$TMP/words"; rc "idea add with --words and --words-file -> 2" 2 $?
has "it says the field was given twice" "words given twice" "$(cat "$ERR")"
run backlog idea add --project p --title T --depends-on 3; rc "idea add with a link (edit's) -> 2" 2 $?
run backlog idea show 4 --project p
eq "idea show" "GET /api/v1/projects/p/ideas/4/" "$(mp)"
run backlog idea show x --project p; rc "idea show of a non-number -> 2" 2 $?
run backlog idea edit 4 --project p --title T2 --words W --depends-on 2,3 --depends-on 5 --part-of '' --no-refs; rc "idea edit -> 0" 0 $?
eq "idea edit is a PATCH" "PATCH /api/v1/projects/p/ideas/4/" "$(mp)"
eq "of what was given; '' empties a link kind" '{"title":"T2","words":"W","refs":[],"links":{"depends_on":[2,3,5],"part_of":[]}}' "$(last -c .body)"
run backlog idea edit 4 --project p --alternative-to 2 --ref a.md
eq "a link kind and refs" '{"refs":["a.md"],"links":{"alternative_to":[2]}}' "$(last -c .body)"
run backlog idea edit 4 --project p; rc "idea edit with nothing -> 2" 2 $?
run backlog idea edit 4 --project p --ref a --no-refs; rc "idea edit --ref and --no-refs -> 2" 2 $?
run backlog idea edit 4 --project p --depends-on 2,x; rc "idea edit with a bad id -> 2" 2 $?
run backlog idea status 4 dropped --reason 'not ours' --project p; rc "idea status -> 0" 0 $?
eq "idea status" '"POST /api/v1/projects/p/ideas/4/status/ {\"status\":\"dropped\",\"reason\":\"not ours\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog idea status 4 --project p; rc "idea status without a status -> 2" 2 $?
printf '[{"title":"A","what":"w","urgency":"soon"}]' > "$TMP/items"
run backlog idea promote 4 --item-file "$TMP/items" --item B --project p; rc "idea promote -> 0" 0 $?
eq "idea promote is POST promote/" "POST /api/v1/projects/p/ideas/4/promote/" "$(mp)"
eq "the file's items, then each --item" '{"items":[{"title":"A","what":"w","urgency":"soon"},{"title":"B"}]}' "$(last -c .body)"
run backlog idea promote 4 --project p; rc "idea promote without an item -> 2" 2 $?
printf '{"title":"A"}' > "$TMP/notalist"
run backlog idea promote 4 --item-file "$TMP/notalist" --project p; rc "an item-file that isn't a list -> 2" 2 $?
run backlog idea promote 9 --item A --project p; rc "promoting a dropped idea (409) -> 5" 5 $?
has "its reason is the app's" "idea 9 is dropped" "$(cat "$ERR")"
printf 'Use the hub.\n' > "$TMP/sugg"
run backlog idea question add 4 --text 'Which station?' --suggestion-file "$TMP/sugg" --project p; rc "idea question add -> 0" 0 $?
eq "idea question add" '"POST /api/v1/projects/p/ideas/4/questions/ {\"text\":\"Which station?\",\"suggestion\":\"Use the hub.\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog idea question add 4 --project p; rc "idea question add without --text -> 2" 2 $?
printf 'the hub, as said\n' > "$TMP/answer"
run backlog idea question answer 4 2 --answer-file "$TMP/answer" --relayed --project p; rc "idea question answer --relayed -> 0" 0 $?
eq "it sends relayed: true" '"POST /api/v1/projects/p/ideas/4/questions/2/answer/ {\"answer\":\"the hub, as said\",\"relayed\":true}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog idea question answer 4 2 --answer 'the hub' --project p; rc "an agent's answer without --relayed (400) -> 5" 5 $?
eq "without the flag, no relayed key" '{"answer":"the hub"}' "$(last -c .body)"
has "the refusal says to send relayed" "send relayed: true" "$(cat "$ERR")"
run backlog idea question answer 4 2 --relayed --project p; rc "idea question answer without an answer -> 2" 2 $?
run backlog idea question answer 4 --answer x --project p; rc "idea question answer without N -> 2" 2 $?
run backlog idea question withdraw 4 2 --reason 'settled' --project p; rc "idea question withdraw -> 0" 0 $?
eq "idea question withdraw" '"POST /api/v1/projects/p/ideas/4/questions/2/withdraw/ {\"reason\":\"settled\"}"' "$(last -c '"\(.method) \(.path) \(.body | tojson)"')"
run backlog idea question withdraw 4 2 --relayed --project p; rc "withdraw --relayed (answer's) -> 2" 2 $?
run backlog idea question list --status open; rc "idea question list, no project -> 0" 0 $?
eq "it reads every project's" "GET /api/v1/ideas/questions/" "$(mp)"
eq "with the status" '{"status":"open"}' "$(last -c .query)"
eq "all of them" 2 "$(jq .count "$OUT")"
run backlog idea question list --project o
eq "--project keeps one's" '[["o"],1]' "$(jq -c '[[.questions[].project.slug], .count]' "$OUT")"

# 9. events -------------------------------------------------------------------
run events --after 101 --types 'run.*'; rc "events --after -> 0" 0 $?
eq "after the cursor, of the types" '[["run.started","run.finished"],false]' "$(jq -c '[[.events[].type], .more]' "$OUT")"
eq "and the next cursor" "$(jq -r '.events[-1].id' "$OUT")" "$(jq -r .after "$OUT")"
run events --limit 2
eq "no cursor: the newest" 2 "$(jq '.events | length' "$OUT")"
( sleep 1; stub emit '{"type": "instance.state", "subject_type": "Instance", "subject_id": 5, "payload": {}}' ) & EMIT=$!
J events --follow --types 'instance.*' --timeout 3 >"$OUT" 2>"$ERR"; rc "events --follow --timeout -> 0" 0 $?
wait "$EMIT"
eq "it prints each new event on a line" "instance.state" "$(jq -r .type "$OUT")"
# JSW-116: a follow that stops. --first: the first event the filters match, then exit 0 (long before the timeout).
( sleep 1; stub emit '{"type": "instance.state", "subject_type": "Instance", "subject_id": 5, "payload": {"n": 1}}'
  sleep 1; stub emit '{"type": "instance.state", "subject_type": "Instance", "subject_id": 5, "payload": {"n": 2}}' ) & EMIT=$!
SECONDS=0
J events --follow --first --types 'instance.*' --timeout 20 >"$OUT" 2>"$ERR"; rc "events --follow --first -> 0" 0 $?
[ "$SECONDS" -lt 10 ] && _c ok "--first exits on its event, not at the timeout" || _c no "--first exits on its event ($SECONDS s)"
eq "it printed that event alone" "1:1" "$(wc -l <"$OUT" | tr -d ' '):$(jq -r .payload.n "$OUT")"
wait "$EMIT"
# --until-type T: every event as it comes, then the first of type T, then exit 0.
( sleep 1; stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 51, "payload": {"step": "merge"}}'
  stub emit '{"type": "landing.finished", "subject_type": "Landing", "subject_id": 51, "payload": {"status": "done"}}'
  stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 52, "payload": {"step": "merge"}}' ) & EMIT=$!
SECONDS=0
J events --follow --types 'landing.*' --until-type landing.finished --timeout 20 >"$OUT" 2>"$ERR"
rc "events --follow --until-type -> 0" 0 $?
wait "$EMIT"
[ "$SECONDS" -lt 10 ] && _c ok "--until-type exits on its type, not at the timeout" || _c no "--until-type exits on its type ($SECONDS s)"
eq "it printed each event up to the first of the type" "landing.step,landing.finished" "$(jq -rs 'map(.type) | join(",")' "$OUT")"
J events --follow --types 'landing.*' --until-type landing.cancelled --timeout 2 >"$OUT" 2>"$ERR"
rc "--until-type that never comes: the timeout -> 0" 0 $?
has "and stderr says it never came" "none before the timeout" "$(cat "$ERR")"
J events --follow --types 'landing.*' --until-type 'landing.*' --after "$(jq -r .after <<<"$(J events --types 'landing.*' --limit 3)")" --timeout 2 >"$OUT" 2>"$ERR"
eq "nothing new: no line" "0" "$(wc -l <"$OUT" | tr -d ' ')"
run events --first; rc "--first without --follow -> 2" 2 $?
run events --follow --first --until-type x; rc "--first and --until-type -> 2" 2 $?
run events --follow --until-type; rc "--until-type without a type -> 2" 2 $?

# 10. merge (JSW-44) ----------------------------------------------------------
run merge JSW-1; rc "merge before JSW-44 -> 5" 5 $?
has "it says merge by policy isn't here yet" "JSW-44" "$(cat "$ERR")"
stub config '{"merge": true}'
JSW_TOKEN=tok-1 J merge JSW-3 >"$OUT" 2>"$ERR"; rc "merge -> 0" 0 $?
eq "it prints the landing it queued: its id is wait --landing's (JSW-116)" "51:queued" "$(jq -r '"\(.id):\(.status)"' "$OUT")"
stub config '{"merge": false}'

# 10a. merge, the app not answering in time (JSW-179, item 1249): what is known, and nothing else
export JSW_MERGE_MAX_S=1
stub emit '{"type": "landing.queued", "subject_type": "Landing", "subject_id": 50, "payload": {"key": "JSW-3"}}' >/dev/null
stub config '{"merge_slow": "silent"}'
JSW_TOKEN=tok-1 J merge JSW-3 >"$OUT" 2>"$ERR"; rc "merge, no answer in time and no landing since the question -> 10" 10 $?
stub_newest() { curl -s "$BASE/api/v1/events/?types=$1&limit=500" | jq -r '[.results[].id] | max'; }
has "it says asked, not confirmed yet, and where to look" "asked, not confirmed yet: the app may still queue it. Look at issue JSW-3" "$(cat "$ERR")"
has "…with the command that shows it, and only one queued since the question" "jsw wait --landing JSW-3 --queued-after $(stub_newest landing.queued)" "$(cat "$ERR")"
eq "…never that no app answers, never queued, nothing on stdout" "0:0:" "$(grep -c 'no app answers' "$ERR"):$(sed 's/--queued-after [0-9]*//' "$ERR" | grep -c 'queued'):$(cat "$OUT")"
# Item 1309: that very command, while JSW-3's landing from before is there (50, ended): never answered with it
ASKED=$(sed -n 's/.*jsw wait \(--landing JSW-3 --queued-after [0-9]*\).*/\1/p' "$ERR")
JSW_TOKEN=tok-1 J wait $ASKED --until end --timeout 1 >"$OUT" 2>"$ERR"; rc "that command, with none queued since -> 0" 0 $?
eq "it doesn't show the landing from before: a timeout" "timeout:null" "$(jq -r '"\(.woke):\(.landing)"' "$OUT")"
has "it says that none was queued since the question" "no landing of JSW-3 has been queued since you asked" "$(cat "$ERR")"
stub emit '{"type": "landing.queued", "subject_type": "Landing", "subject_id": 52, "payload": {"key": "JSW-4"}}'
JSW_TOKEN=tok-1 J wait $ASKED --until end --timeout 1 >"$OUT" 2>"$ERR"
eq "another issue's landing, queued since and alone, isn't taken for it" "timeout:null" "$(jq -r '"\(.woke):\(.landing)"' "$OUT")"
( sleep 1; stub emit '{"type": "landing.queued", "subject_type": "Landing", "subject_id": 51, "payload": {"key": "JSW-3"}}'
  stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 51, "payload": {"step": "merge"}}' ) & EMIT=$!
JSW_TOKEN=tok-1 J wait $ASKED --timeout 20 >"$OUT" 2>"$ERR"; rc "that command, the app queues it a moment later -> 0" 0 $?
wait "$EMIT"
eq "it waits for that one, no other issue's, and says it is queued" "change:landing.queued:51" "$(jq -r '"\(.woke):\(.event.type):\(.landing.id)"' "$OUT")"
stub landing '{"id": 51, "status": "failed"}'
JSW_TOKEN=tok-1 J wait $ASKED --until end --timeout 20 >"$OUT" 2>"$ERR"
eq "…and answers its end, once it has ended" "end:51" "$(jq -r '"\(.woke):\(.landing.id)"' "$OUT")"
stub landing '{"id": 51, "status": "running"}'
run wait --landing 51 --queued-after 1; rc "--queued-after with a landing's ID -> 2" 2 $?
run wait 11 --queued-after 1; rc "--queued-after without --landing -> 2" 2 $?
stub config '{"merge_slow": "queued"}'
JSW_TOKEN=tok-1 J merge JSW-3 >"$OUT" 2>"$ERR"; rc "merge, no answer in time, its landing queued meanwhile -> 0" 0 $?
eq "it prints that landing, not the one from before the question" 51 "$(jq -r .id "$OUT")"
JSW_TOKEN=tok-1 J merge JSW-4 >"$OUT" 2>"$ERR"; rc "…a landing of another key queued before it isn't taken for it -> 0 with its own" 0 $?
stub config '{"merge_slow": "dropped"}'
JSW_TOKEN=tok-1 J merge JSW-3 >"$OUT" 2>"$ERR"; rc "merge, the connection broken off -> 10" 10 $?
unset JSW_MERGE_MAX_S
JSW_TOKEN=tok-1 JSW_URL=http://127.0.0.1:1 J merge JSW-3 >"$OUT" 2>"$ERR"; rc "merge, no app there -> 6" 6 $?
has "…which alone says that no app answers" "no app answers at http://127.0.0.1:1" "$(cat "$ERR")"
stub config '{"merge": false}'

# 10b. a story (JSW-73) ---------------------------------------------------------
run story JSW-9; rc "story KEY -> 0" 0 $?
eq "it reads GET stories/KEY/" '"GET /api/v1/stories/JSW-9/"' "$(last -c '"\(.method) \(.path)"')"
eq "and prints the story" "ready" "$(jq -r '.features[0].state' "$OUT")"
run story JSW-9 read; rc "story read -> 0" 0 $?
eq "read queues a plan read" '"POST /api/v1/stories/JSW-9/read/"' "$(last -c '"\(.method) \(.path)"')"
run story JSW-9 start JSW-10; rc "story start -> 0" 0 $?
eq "start names the feature" '"POST /api/v1/stories/JSW-9/features/JSW-10/start/"' "$(last -c '"\(.method) \(.path)"')"
run story JSW-9 depends JSW-11 JSW-12; rc "story depends -> 0" 0 $?
eq "depends adds the edge" '{"feature":"JSW-11","depends_on":"JSW-12","op":"add"}' "$(last -c .body)"
run story JSW-9 depends JSW-11 JSW-12 --remove; rc "story depends --remove -> 0" 0 $?
eq "--remove removes it" '"remove"' "$(last -c .body.op)"
run story JSW-9 depends JSW-11 JSW-10; rc "a refused edge -> 5" 5 $?
has "it says why" "cycle" "$(cat "$ERR")"
run story JSW-1; rc "not a story -> 4" 4 $?
run story JSW-9 depends JSW-11; rc "depends without ON -> 2" 2 $?
run story JSW-9 depends JSW-11 JSW-12 --everything; rc "an unknown option -> 2" 2 $?
run story JSW-9 frobnicate; rc "an unknown story verb -> 2" 2 $?
run story; rc "story without KEY -> 2" 2 $?

# 10c. epics (JSW-76) -----------------------------------------------------------
run epic list --project p; rc "epic list -> 0" 0 $?
eq "it reads the project's epics" '"GET /api/v1/projects/p/epics/"' "$(last -c '"\(.method) \(.path)"')"
eq "and prints them" "3" "$(jq -r '.epics[0].total.left' "$OUT")"
run epic show JSW-70; rc "epic show -> 0" 0 $?
eq "show reads the epic's page" '"GET /api/v1/epics/JSW-70/"' "$(last -c '"\(.method) \(.path)"')"
printf '# Teams\nThe topic.\n' > "$TMP/epic.md"
run epic add --project p --summary Teams --description-file "$TMP/epic.md"; rc "epic add -> 0" 0 $?
eq "add sends the summary and the description" '{"summary":"Teams","description":"# Teams\nThe topic."}' "$(last -c .body)"
run epic link JSW-70 idea 4; rc "epic link -> 0" 0 $?
eq "link adds a typed link" '{"kind":"idea","target":"4","op":"add"}' "$(last -c .body)"
run epic link JSW-70 ref https://example.com/design; rc "a ref's link -> 0" 0 $?
eq "a ref's target is its text" '"https://example.com/design"' "$(last -c .body.target)"
run epic unlink JSW-70 job 3; rc "epic unlink -> 0" 0 $?
eq "unlink removes it" '{"kind":"job","target":"3","op":"remove"}' "$(last -c .body)"
run epic link JSW-70 idea 9; rc "a refused link -> 5" 5 $?
has "it says why" "on JSW-70 already" "$(cat "$ERR")"
run epic show JSW-1; rc "not an epic -> 4" 4 $?
run epic link JSW-70 doc x; rc "an unknown kind -> 2" 2 $?
run epic link JSW-70 item one; rc "a thing's target is its id -> 2" 2 $?
run epic add --project p; rc "add without --summary -> 2" 2 $?
run epic link JSW-70 idea; rc "link without TARGET -> 2" 2 $?
run epic frobnicate; rc "an unknown epic verb -> 2" 2 $?

# 11. the recap and the lead's start (JSW-56) --------------------------------
export CLAUDE_CODE_SESSION_ID=conv-A   # the lead's conversation (2b), logged in again
J login --code lead >/dev/null
run recap --session lead-1 --since 2026-11-29T10:00Z --issue JSW-1; rc "recap -> 0" 0 $?
eq "recap reads GET recap/ with each filter" '"GET /api/v1/recap/"' "$(last -c '"\(.method) \(.path)"')"
eq "the filters are sent as given" '{"session":"lead-1","since":"2026-11-29T10:00Z","issue":"JSW-1"}' "$(last -c .query)"
eq "it prints the JSON" "missing" "$(jq -r .handover.state "$OUT")"
run recap --conversation c-1 --project p --until 2026-11-30 --markdown; rc "recap --markdown -> 0" 0 $?
eq "--markdown asks for it" '"markdown"' "$(last -c .query.as)"
has "and prints the Markdown itself" "## Handover" "$(cat "$OUT")"
eq "not as JSON" "# Recap: lead-1 for admin" "$(head -1 "$OUT")"
run recap --session nobody; rc "an unknown session -> 4" 4 $?
run recap --since; rc "a filter without its value -> 2" 2 $?
run recap --everything; rc "an unknown filter -> 2" 2 $?
run lead instructions; rc "lead instructions -> 0" 0 $?
eq "they are the app's" 3 "$(jq -r .version "$OUT")"
run lead instructions --text; eq "--text prints the text alone" "- rule 'one'
- \$HOME stays" "$(cat "$OUT")"
printf 'The user wants blue.\nNext: the header, "quoted" and $HOME.\n' > "$TMP/brief.md"
run lead handover --body-file "$TMP/brief.md"; rc "lead handover as the lead -> 0" 0 $?
eq "it PUTs the brief, byte for byte" '{"text":"The user wants blue.\nNext: the header, \"quoted\" and $HOME."}' "$(last -c .body)"
eq "with the lead's token and conversation" '["PUT","Bearer tok-lead","conv-A"]' "$(last -c '[.method, .auth, .conversation]')"
printf 'from stdin' | J lead handover --body-file - >"$OUT" 2>"$ERR"; rc "the brief from stdin -> 0" 0 $?
eq "stdin's brief" '"from stdin"' "$(last -c .body.text)"
# Backlog 992: no size to fit here; a brief longer than one argument can carry (131,072 bytes) still reaches the app,
# whole, which says why it can't be stored.
{ printf 'it'\''s "quoted" é\n'; head -c 140000 /dev/zero | tr '\0' b; } > "$TMP/long.md"
run lead handover --body-file "$TMP/long.md"; rc "a 140,000-byte brief reaches the app -> 5, the app's refusal" 5 $?
eq "whole" 140016 "$(last -r '.body.text | length')"
has "the app's reason is relayed" "too long for the next lead's start command" "$(cat "$ERR")"
# JSW-168: jq 1.6 reads raw input in pieces of 4,095 bytes of a line, and damaged a letter that fell across the edge.
{ head -c 4094 /dev/zero | tr '\0' a; printf 'é'; } > "$TMP/edge.md"
run lead handover --body-file "$TMP/edge.md"; rc "a two-byte letter across byte 4,095 of a line -> 0" 0 $?
eq "it is stored as it was" same "$([ "$(last -r .body.text)" = "$(cat "$TMP/edge.md")" ] && echo same || echo changed)"
printf 'המשתמש רוצה כחול %.0s' $(seq 215) > "$TMP/hebrew.md"   # one line: 3,010 letters, 6,665 bytes
run lead handover --body-file "$TMP/hebrew.md"; rc "a Hebrew paragraph of 3,010 letters -> 0" 0 $?
eq "it is stored as it was" same "$([ "$(last -r .body.text)" = "$(cat "$TMP/hebrew.md")" ] && echo same || echo changed)"
run lead handover --text "x" --body-file "$TMP/brief.md"; rc "two briefs -> 2" 2 $?
run lead handover --text "   "; rc "an empty brief -> 2" 2 $?
run lead handover; rc "no brief -> 2" 2 $?
run lead frobnicate; rc "an unknown lead verb -> 2" 2 $?
# lead brief (JSW-59): the brief alone, by default the one whoami says this lead started after.
run lead brief; rc "lead brief -> 0" 0 $?
eq "whoami's brief.of names the lead" 'GET /api/v1/agent/lead/4/brief/' "$(last -r '.method + " " + .path')"
eq "its latest version" 3 "$(jq -r .version "$OUT")"
run lead brief --text; eq "--text prints the text alone" "The user wants 'blue'.
Next: \$HOME" "$(cat "$OUT")"
run lead brief --of 4 --version 2; eq "--version asks for that one" 2 "$(jq -r .version "$OUT")"
run lead brief --of 4 --version 9; rc "no such version -> 4" 4 $?
has "the app's reason is relayed" "has no handover brief v9" "$(cat "$ERR")"
run lead brief --of 7; rc "a lead with no brief -> 4" 4 $?
run lead brief --of lead-0; rc "--of is an id -> 2" 2 $?
( unset CLAUDE_CODE_SESSION_ID; J lead brief >/dev/null 2>"$ERR" ); rc "a session that started after no lead -> 4" 4 $?
has "it says to name one" "name one with --of ID" "$(cat "$ERR")"
( unset CLAUDE_CODE_SESSION_ID; J lead handover --text "x" >/dev/null 2>"$ERR" ); rc "a manager's handover is refused -> 5" 5 $?
has "the app's reason is relayed" "the lead conversation's" "$(cat "$ERR")"

# lead thread (backlog 992): the open threads the app keeps.
run lead thread list; rc "lead thread list -> 0" 0 $?
eq "it reads the list, and with nothing changed says nothing back" 'GET /api/v1/agent/lead/threads/ {}' "$(last -r '"\(.method) \(.path) \(.query)"')"
eq "it prints the app's answer" "כחול או ירוק?" "$(jq -r '.threads[0].text' "$OUT")"
run lead thread list --status closed; eq "--status is sent as given" '{"status":"closed"}' "$(last -c .query)"
stub config '{"threads_changed": 1}'
run status; rc "another command while the user's change is unread -> 0" 0 $?
has "it says so on stderr" "the user changed the open threads (1 not confirmed read): jsw lead thread list shows them under changed" "$(cat "$ERR")"
( unset CLAUDE_CODE_SESSION_ID; J lead thread list >"$OUT" 2>"$ERR" ); rc "a manager lists them too -> 0" 0 $?
# Listing marks nothing read, however little of it reaches the lead (JSW-169).
stub config '{"threads_changed": 2}'
still_told() {   # LABEL: the last request was the list, and the next command still tells both changes
  eq "$1: only the list was asked for" 'GET /api/v1/agent/lead/threads/' "$(last -r '"\(.method) \(.path)"')"
  run status; has "$1: both changes are still told" "open threads (2 not confirmed read)" "$(cat "$ERR")"
  stub config '{"threads_changed": 2}'   # each case starts with both unread
}
run lead thread list; rc "the lead lists them -> 0" 0 $?
eq "the changes come first, each with its number" '["changed",10001,10002]' "$(jq -c '[keys_unsorted[0], .changed[].number]' "$OUT")"
still_told "a list read whole"
J lead thread list 2>/dev/null | jq -c '[.threads[] | {id, text}]' >/dev/null; still_told "a list cut by jq"
J lead thread list 2>/dev/null | head -n 1 >/dev/null; still_told "a list cut by head"
J lead thread list >/dev/null 2>&1; still_told "a list sent to /dev/null"
run lead thread read 10001 3; rc "a number that isn't an unread change -> 5" 5 $?
has "the app's reason is relayed" "no unread change of the user's has the number 3" "$(cat "$ERR")"
has "and both are still told" "(2 not confirmed read)" "$(cat "$ERR")"
run lead thread read; rc "read without a number -> 2" 2 $?
run lead thread read all; rc "read all -> 2" 2 $?
run lead thread read 10001 10002; rc "lead thread read -> 0" 0 $?
eq "it sends the numbers" '["POST","/api/v1/agent/lead/threads/read/",{"changes":[10001,10002]}]' "$(last -c '[.method, .path, .body]')"
eq "what was confirmed is on stdout" '[[10001,10002],0]' "$(jq -c '[.read, .unread]' "$OUT")"
eq "and no longer told" "" "$(cat "$ERR")"
# A write refused over the user's change shows its words whole: a thousand Hebrew letters are 2,000 bytes.
jq -nc '{thread_refused: ("the user changed it: " + ("ש" * 999) + "ף. Go by it")}' > "$TMP/refused.json"
stub config "$(cat "$TMP/refused.json")"
run lead thread close 3 --ending "Printed."; rc "a write over a change not confirmed -> 5" 5 $?
has "the user's words are whole" "שף. Go by it" "$(cat "$ERR")"
stub config '{"thread_refused": ""}'
run lead thread add --text "Say which 'blue' \$HOME gets." --waits-on user --ref idea:19; rc "lead thread add -> 0" 0 $?
eq "it sends the three" '["POST","/api/v1/agent/lead/threads/",{"text":"Say which '"'blue'"' $HOME gets.","waits_on":"user","ref":"idea:19"}]' "$(last -c '[.method, .path, .body]')"
run lead thread add --text-file "$TMP/hebrew.md" --waits-on "תשובת הדפוס"; rc "a Hebrew thread from a file -> 0" 0 $?
eq "its words arrive whole" same "$([ "$(last -r .body.text)" = "$(cat "$TMP/hebrew.md")" ] && echo same || echo changed)"
eq "and what it waits on" "תשובת הדפוס" "$(last -r .body.waits_on)"
run lead thread add --text-file "$TMP/edge.md" --waits-on lead; eq "a letter across byte 4,095 arrives whole" same "$([ "$(last -r .body.text)" = "$(cat "$TMP/edge.md")" ] && echo same || echo changed)"
run lead thread add --text x; rc "without --waits-on -> 2" 2 $?
run lead thread add --waits-on user; rc "without its text -> 2" 2 $?
run lead thread add --text x --text-file "$TMP/edge.md" --waits-on user; rc "two texts -> 2" 2 $?
run lead thread add --text x --waits-on user --no-ref; rc "--no-ref is edit's -> 2" 2 $?
run lead thread edit 3 --text "Pick the blue." --no-ref; rc "lead thread edit -> 0" 0 $?
eq "it sends only what changes" '["PATCH","/api/v1/agent/lead/threads/3/",{"text":"Pick the blue.","ref":""}]' "$(last -c '[.method, .path, .body]')"
run lead thread edit 3; rc "an edit of nothing -> 2" 2 $?
run lead thread edit three --text x; rc "an id is a number -> 2" 2 $?
run lead thread close 3 --ending "הכחול הכהה."; rc "lead thread close -> 0" 0 $?
eq "it says how it ended" '["POST","/api/v1/agent/lead/threads/3/close/",{"ending":"הכחול הכהה."}]' "$(last -c '[.method, .path, .body]')"
run lead thread close 3; rc "a close without how it ended -> 2" 2 $?
run lead thread reopen 3; rc "lead thread reopen -> 0" 0 $?
eq "it reopens it" 'POST /api/v1/agent/lead/threads/3/reopen/' "$(last -r '"\(.method) \(.path)"')"
run lead thread frobnicate; rc "an unknown thread verb -> 2" 2 $?
( unset CLAUDE_CODE_SESSION_ID; J lead thread close 3 --ending x >/dev/null 2>"$ERR" ); rc "a manager's close is refused -> 5" 5 $?
has "the app's reason is relayed" "the lead conversation's" "$(cat "$ERR")"

# 12. jobs (JSW-62) --------------------------------------------------------------
( unset CLAUDE_CODE_SESSION_ID
  J job start --project p --kind architecture-review --args "--since 2026-11-01" --team nope >/dev/null 2>"$ERR" )
rc "job start with an unknown team -> 4, before any write" 4 $?
run job start --kind x; rc "job start without a project -> 2" 2 $?
run job start --project p; rc "job start without --kind or --prompt-file -> 2" 2 $?
run job start --project p --kind x --prompt-file "$TMP/nope"; rc "job start with both -> 2" 2 $?
run job start --project p --skill architecture-review; rc "--skill went (JSW-63) -> 2" 2 $?
grep -q "add the skill as a kind" "$ERR"; rc "--skill says what replaced it" 0 $?
run job start --project p --kind x --drive sideways; rc "a bad --drive -> 2" 2 $?
run job kinds; rc "job kinds -> 0" 0 $?
eq "job kinds reads the kinds" "GET /api/v1/jobs/kinds/" "$(last -r '.method + " " + .path')"
run job start --project p --kind architecture-review --args "--since 2026-11-01" --title "Review 02"
rc "job start --kind -> 0" 0 $?
eq "it POSTs the kind and only what was given" '{"kind":"architecture-review","args":"--since 2026-11-01","title":"Review 02"}' "$(last -c .body)"
run job start --project p --kind architecture-review
eq "a kind alone leaves its defaults to the app" '{"kind":"architecture-review"}' "$(last -c .body)"
run job start --project p --kind architecture-review --args ""
eq "an empty --args is sent: the caller's, not the kind's" '{"kind":"architecture-review","args":""}' "$(last -c .body)"
printf 'Find why the sync stalls.\nRead the logs.\n' >"$TMP/prompt.md"
run job start --project p --prompt-file "$TMP/prompt.md" --drive continue; rc "job start --prompt-file -> 0" 0 $?
eq "it POSTs the prompt as written" '{"prompt":"Find why the sync stalls.\nRead the logs.\n","drive":"continue"}' "$(last -c .body)"
(J job start --project p --prompt-file - <"$TMP/prompt.md" >"$OUT" 2>"$ERR"); rc "a prompt from stdin -> 0" 0 $?
run job start --project p --prompt-file "$TMP/prompt.md" --args x; rc "a prompt takes no --args -> 2" 2 $?
run job start --project p --prompt-file "$TMP/nope.md"; rc "a prompt file that isn't there -> 2" 2 $?
run job start --project p --kind x --environment instance --tools shell,write; rc "job start --environment --tools -> 0" 0 $?
eq "it sends the environment and the boxes (JSW-101)" '{"kind":"x","environment":"instance","tools":["shell","write"]}' "$(last -c .body)"
run job start --project p --kind x --environment laptop; rc "a bad --environment -> 2" 2 $?
run job start --project p --kind x --tools shell,sudo; rc "a bad --tools -> 2" 2 $?
(cd "$TMP" && J job start --project p --kind x --drive terminal >"$OUT" 2>"$ERR"); rc "a terminal job -> 0" 0 $?
eq "a terminal job sends where its conversation runs" "\"$(cd "$TMP" && pwd)\"" "$(last -c .body.cwd)"
run job list --project p; rc "job list -> 0" 0 $?
eq "job list reads the project's jobs" "GET /api/v1/projects/p/jobs/" "$(last -r '.method + " " + .path')"
run job show; rc "job show without a job -> 2" 2 $?
JSW_JOB=5 J job show >"$OUT" 2>"$ERR"; rc "job show, JSW_JOB -> 0" 0 $?
eq "JSW_JOB names the job" "GET /api/v1/jobs/5/" "$(last -r '.method + " " + .path')"
run job show 99; rc "an unknown job -> 4" 4 $?
printf '[{"id": "backend", "title": "Backend", "size": 10, "brief": "core/"}]' > "$TMP/plan.json"
run job plan 5 --propose "$TMP/plan.json"; rc "job plan --propose -> 0" 0 $?
eq "it POSTs the nodes" '{"nodes":[{"id":"backend","title":"Backend","size":10,"brief":"core/"}]}' "$(last -c .body)"
printf 'not json' > "$TMP/bad.json"
run job plan 5 --propose "$TMP/bad.json"; rc "a plan that isn't JSON -> 2" 2 $?
run job plan 5 --run; rc "job plan --run -> 0" 0 $?
eq "Run without edits" '{"edits":[]}' "$(last -c .body)"
printf '[{"op": "drop", "node": "backend"}]' > "$TMP/edits.json"
run job plan 5 --run --edits "$TMP/edits.json"; eq "Run with the edits" '{"edits":[{"op":"drop","node":"backend"}]}' "$(last -c .body)"
run job plan 5 --revise; rc "a revise without a note -> 2" 2 $?
run job plan 5 --revise --note "three reviewers"; eq "a revise sends the note" '"three reviewers"' "$(last -c .body.note)"
run job plan 5 --run --propose "$TMP/plan.json"; rc "two modes -> 2" 2 $?
run job agent start 5; rc "an agent without --node -> 2" 2 $?
printf 'Review only views/.' > "$TMP/brief.txt"
run job agent start 5 --node backend --brief-file "$TMP/brief.txt"; rc "job agent start -> 0" 0 $?
eq "it POSTs the node and its brief" '{"node":"backend","brief":"Review only views/."}' "$(last -c .body)"
run job agent start 6 --node backend; rc "an agent outside the run step -> 5" 5 $?
has "the app's reason is relayed" "agents start in its run step" "$(cat "$ERR")"
mkdir -p "$TMP/notes/backlog"; printf '# Review\n"quoted" $HOME\n' > "$TMP/notes/backlog/r.md"
(cd "$TMP/notes" && J job report 5 backlog/r.md >"$OUT" 2>"$ERR"); rc "job report -> 0" 0 $?
eq "it sends the file's absolute path and its text, byte for byte" "[\"$(cd "$TMP/notes/backlog" && pwd -P)/r.md\",\"# Review\\n\\\"quoted\\\" \$HOME\\n\"]" "$(last -c '[.body.path, .body.text]')"
run job report 5 "$TMP/nope.md"; rc "a report that isn't there -> 2" 2 $?
printf "# Review\n'quoted' \$HOME\n" > "$TMP/report.md"
(J job report 5 - <"$TMP/report.md" >"$OUT" 2>"$ERR"); rc "job report - (stdin) -> 0" 0 $?
eq "it sends the text alone, byte for byte (JSW-101)" "$(python3 -c 'import json, sys; print(json.dumps({"text": open(sys.argv[1]).read()}, separators=(",", ":")))' "$TMP/report.md")" "$(last -c .body)"
(J job plan 5 --propose - <"$TMP/plan.json" >"$OUT" 2>"$ERR"); rc "a plan from stdin -> 0" 0 $?
# Backlog 1088: a person's text arrives byte for byte (_jst_text.sh; jira.sh's are check-person-text.sh's): a two-byte and
# a three-byte letter across byte 4,095 of a line, where jq's raw input damaged it, and a text no argument could carry.
arrives() { last -j "$1" | cmp -s - "$TMP/person.txt" && echo whole || echo damaged; }
person_text() {   # <what is in $TMP/person.txt>: each way it is sent
  run job start --project p --prompt-file "$TMP/person.txt"; eq "a job's prompt arrives whole: $1" whole "$(arrives .body.prompt)"
  J job start --project p --prompt-file - <"$TMP/person.txt" >"$OUT" 2>"$ERR"; eq "a job's prompt from stdin: $1" whole "$(arrives .body.prompt)"
  J job report 5 - <"$TMP/person.txt" >"$OUT" 2>"$ERR"; eq "a job's report from stdin: $1" whole "$(arrives .body.text)"
}
for c in "1 ש" "1 —" "2 —"; do
  { head -c $((4095 - ${c% *})) /dev/zero | tr '\0' a; printf '%s, and\n\nשורה שנייה — end\n' "${c#* }"; } > "$TMP/person.txt"
  person_text "'${c#* }', ${c% *} byte(s) before the edge"
  printf '%s' "$(cat "$TMP/person.txt")" > "$TMP/person.txt"   # a brief loses its last line's end
  run lead handover --body-file "$TMP/person.txt"; eq "  the lead's brief" whole "$(arrives .body.text)"
  run ask answer 7 --option "$(cat "$TMP/person.txt")"; rc "  an answer that is no option -> 5" 5 $?
  has "  is said as it was given" "\"$(cat "$TMP/person.txt")\"; its options" "$(cat "$ERR")"
done
{ head -c 150000 /dev/zero | tr '\0' b; printf ' ש—\n'; } > "$TMP/person.txt"
person_text "150,000 bytes"
run job cancel 5; eq "job cancel" "POST /api/v1/jobs/5/cancel/" "$(last -r '.method + " " + .path')"
run job wipe 5; eq "job wipe (JSW-101)" "POST /api/v1/jobs/5/environment/wipe/" "$(last -r '.method + " " + .path')"
run job resume 5; rc "job resume -> 0" 0 $?
eq "job resume is now" 'POST /api/v1/jobs/5/resume/ {"now":true}' "$(last -r '.method + " " + .path + " " + (.body | tojson)')"
JSW_JOB=5 J job resume >"$OUT" 2>"$ERR"; rc "job resume, JSW_JOB -> 0" 0 $?
run job resume 6; rc "job resume refused -> 5" 5 $?
run job resume 5 6; rc "job resume of two jobs -> 2" 2 $?
run job retry 5; eq "job retry" "POST /api/v1/jobs/5/retry/" "$(last -r '.method + " " + .path')"
# A job's manager run: its own token (JSW_TOKEN), from its own session only.
( export JSW_TOKEN=tok-job CLAUDE_CODE_SESSION_ID=sess-job JSW_JOB=5; J job plan --propose "$TMP/plan.json" >"$OUT" 2>"$ERR" )
rc "the manager run's token from its session -> 0" 0 $?
eq "with its token and its session" '["Bearer tok-job","sess-job"]' "$(last -c '[.auth, .conversation]')"
( export JSW_TOKEN=tok-job CLAUDE_CODE_SESSION_ID=sess-other; J job show 5 >/dev/null 2>"$ERR" )
rc "the job token from another session -> 3" 3 $?
# JSW-101: the job token goes to the app the run was given (JSW_URL), never to a host --url names: refused before any
# request (2, not 6: nothing is sent to 127.0.0.1:9).
for u in "--url http://127.0.0.1:9" "--url=http://127.0.0.1:9" "--url https://evil.example"; do
  ( export JSW_TOKEN=tok-job CLAUDE_CODE_SESSION_ID=sess-job; J $u job show 5 >/dev/null 2>"$ERR" )
  rc "JSW_TOKEN with $u -> 2" 2 $?
done
has "it says why" "JSW_TOKEN goes only to JSW_URL" "$(cat "$ERR")"
( export JSW_TOKEN=tok-job CLAUDE_CODE_SESSION_ID=sess-job; J --url "$BASE/" job show 5 >/dev/null 2>"$ERR" )
rc "JSW_TOKEN with --url naming JSW_URL itself -> 0" 0 $?
# job wait: at once when the job is where --until asks, else on its own events.
stub config '{"job": "plan_ready"}'
run job wait 5 --until plan; rc "job wait --until plan, already proposed -> 0" 0 $?
eq "it wakes at once" "plan" "$(jq -r .woke "$OUT")"
stub config '{"job": "stopped"}'
run job wait 5 --until agents; eq "a stopped job ends every wait" "end" "$(jq -r .woke "$OUT")"
stub config '{"job": "done"}'
run job wait 5 --until change --timeout 3; eq "--until change on a job that already ended answers at once, not at its timeout" "end" "$(jq -r .woke "$OUT")"
stub config '{"job": "running"}'
run job wait 5 --until sideways; rc "a bad --until -> 2" 2 $?
( sleep 1; stub emit '{"type": "job.plan_run", "subject_type": "Job", "subject_id": 6, "payload": {"state": "running"}}'
  stub emit '{"type": "run.queued", "subject_type": "Run", "subject_id": 44, "payload": {"job": 5}}'
  stub emit '{"type": "job.reporting", "subject_type": "Job", "subject_id": 5, "payload": {"state": "reporting"}}' ) & EMIT=$!
run job wait 5 --until agents --timeout 20; rc "job wait --until agents -> 0" 0 $?
wait "$EMIT"
eq "it wakes on its job's reporting, not another job's event" "agents:job.reporting:5" "$(jq -r '"\(.woke):\(.event.type):\(.event.subject_id)"' "$OUT")"
run job wait 5 --until end --timeout 1 --after 100000; eq "a wait that times out says so" "timeout" "$(jq -r .woke "$OUT")"
stub config '{"job": "planning"}'

# 12b. machine (jobs version 2) ---------------------------------------------------
run machine list; rc "machine list -> 0" 0 $?
run machine start; rc "machine start without a machine -> 2" 2 $?
run machine start web-research; rc "machine start without a project -> 2" 2 $?
run machine start nope --project p; rc "a machine that isn't there -> 4" 4 $?
run machine start web-research --project p --set topic="Tea = leaves" --set roles.writer.tools='["project"]' --set extraRounds=0
rc "machine start -> 0" 0 $?
eq "its input: what it starts as, with what was set" '{"machine":"web-research","input":{"topic":"Tea = leaves","extraRounds":0,"roles":{"writer":{"model":"opus","tools":["project"]}}}}' "$(last -c .body)"
printf '{"topic": "Coffee", "roles": {"writer": {"model": "haiku"}}}' >"$TMP/input.json"
run machine start web-research --project p --input-file "$TMP/input.json" --set topic=Tea
eq "a file's fields over them, then --set" '{"topic":"Tea","extraRounds":1,"roles":{"writer":{"model":"haiku","tools":[]}}}' "$(last -c .body.input)"
run machine start web-research --project p --set topic=false --set extraRounds=null
eq "false and null are values, not texts" '[false,null]' "$(last -c '[.body.input.topic, .body.input.extraRounds]')"
run machine start web-research --project p --set topic; rc "a --set with no value -> 2" 2 $?
run machine start web-research --project p --set topic.x=1; rc "a --set of a path that isn't one -> 2" 2 $?
printf '[]' >"$TMP/list.json"
run machine start web-research --project p --input-file "$TMP/list.json"; rc "an input that isn't an object -> 2" 2 $?
run machine jobs; eq "machine jobs: every project's" "5 7" "$(jq -r '[.jobs[].id] | join(" ")' "$OUT")"
run machine jobs --project p; eq "one project's" "GET /api/v1/projects/p/machine-jobs/" "$(last -r '.method + " " + .path')"
run machine jobs --waiting --project p; eq "the waiting ones, of one project" "5" "$(jq -r '[.jobs[].id] | join(" ")' "$OUT")"
run machine show 5; eq "machine show" "GET /api/v1/machine-jobs/5/" "$(last -r '.method + " " + .path')"
run machine show x; rc "a job that isn't a number -> 2" 2 $?
printf '[{"id": "q1", "text": "Who?"}]' >"$TMP/data.json"
run machine answer 9 approve --data-file "$TMP/data.json" --relayed; rc "machine answer -> 0" 0 $?
eq "the answer, what was edited, relayed" 'POST /api/v1/machine-jobs/cards/9/answer/ {"answer":"approve","data":[{"id":"q1","text":"Who?"}],"relayed":true}' "$(last -r '.method + " " + .path + " " + (.body | tojson)')"
run machine answer 9 change --note "Shorter"; eq "a note" '{"answer":"change","note":"Shorter"}' "$(last -c .body)"
run machine answer 9; rc "an answer that isn't said -> 2" 2 $?
run machine answer 6 approve; rc "a card answered already -> 5" 5 $?
run machine cancel 5; eq "machine cancel" "POST /api/v1/machine-jobs/5/cancel/" "$(last -r '.method + " " + .path')"
run machine retry 5; eq "machine retry" "POST /api/v1/machine-jobs/5/retry/" "$(last -r '.method + " " + .path')"
stub config '{"machine": {"card": {"id": 9, "answers": ["approve"]}}}'
run machine wait 5; eq "machine wait: a card is there already" "card:9" "$(jq -r '"\(.woke):\(.job.card.id)"' "$OUT")"
stub config '{"machine": {"status": "stuck"}}'
run machine wait 5 --until end; eq "a stuck job ends every wait" "stuck" "$(jq -r .woke "$OUT")"
stub config '{"machine": {}}'
run machine wait 5 --until sideways; rc "a bad --until -> 2" 2 $?
( sleep 1; stub emit '{"type": "machine_job.moved", "subject_type": "MachineJob", "subject_id": 6, "payload": {}}'
  stub emit '{"type": "machine_job.moved", "subject_type": "MachineJob", "subject_id": 5, "payload": {"to": "searching"}}' ) & EMIT=$!
run machine wait 5 --until change --timeout 20
wait "$EMIT"
eq "it wakes on its own job's step" "change:searching" "$(jq -r '"\(.woke):\(.event.payload.to)"' "$OUT")"
run machine wait 5 --timeout 1 --after 100000; eq "a wait that times out says so" "timeout" "$(jq -r .woke "$OUT")"

# 13. wait --mine (JSW-111) -------------------------------------------------
# Every live run of the calling session's, the set read again as it goes. Last: its events would move the cursors
# the events tests above read.
run wait --mine 11; rc "wait --mine with a RUN -> 2" 2 $?
has "they are exclusive" "--mine" "$(cat "$ERR")"
run wait 11 --mine; rc "wait RUN --mine -> 2" 2 $?
( export XDG_CONFIG_HOME="$TMP/no-token"; J wait --mine --timeout 1 >"$OUT" 2>"$ERR" ); rc "wait --mine with no token -> 3" 3 $?
has "it says how to sign in" "jsw login --request" "$(cat "$ERR")"
JSW_TOKEN=nope J wait --mine --timeout 1 >"$OUT" 2>"$ERR"; rc "wait --mine with a token the app refuses (401) -> 3" 3 $?
export JSW_TOKEN=tok-1
stub config '{"mine": []}'
SECONDS=0
run wait --mine --timeout 20; rc "wait --mine with no live run of its own -> 0" 0 $?
eq "it answers idle at once" "idle:[]" "$(jq -r '"\(.woke):\(.runs | tojson)"' "$OUT")"
[ "$SECONDS" -lt 5 ] && _c ok "idle doesn't wait" || _c no "idle doesn't wait ($SECONDS s)"
eq "it asks for the live runs and the ones changed since its cursor" "1:$(jq -r .after "$OUT")" "$(last -r '"\(.query.live):\(.query.after)"')"
stub config '{"mine": [30]}'
# A run the session queues itself during the wait joins it, and its own run.queued doesn't wake it: its start does.
( sleep 1; stub config '{"mine": [30, 31]}'
  stub emit '{"type": "run.queued", "subject_type": "Run", "subject_id": 31, "payload": {"agent_session": 1, "by_agent_session": 1}}'
  sleep 1
  stub emit '{"type": "run.started", "subject_type": "Run", "subject_id": 31, "payload": {}}' ) & EMIT=$!
run wait --mine --timeout 20; rc "wait --mine -> 0" 0 $?
wait "$EMIT"
eq "a run queued after the wait started is watched: its start wakes it" "change:run.started:31" "$(jq -r '"\(.woke):\(.event.type):\(.run.id)"' "$OUT")"
eq "the answer names the runs watched" "[30,31]" "$(jq -c .runs "$OUT")"
MINE_AFTER=$(jq -r .after "$OUT")
# One queued on its behalf (the user's resume of its run) wakes it.
( sleep 1; stub config '{"mine": [30, 31, 33]}'
  stub emit '{"type": "run.queued", "subject_type": "Run", "subject_id": 33, "payload": {"agent_session": 1, "by_agent_session": null}}' ) & EMIT=$!
run wait --mine --after "$MINE_AFTER" --timeout 20
wait "$EMIT"
eq "a run queued on its behalf wakes it" "change:run.queued:33" "$(jq -r '"\(.woke):\(.event.type):\(.run.id)"' "$OUT")"
# An event of a run that joined before the wait read the set again is still seen.
( sleep 1; stub config '{"mine": [30, 31, 33, 32]}'
  stub emit '{"type": "run.started", "subject_type": "Run", "subject_id": 32, "payload": {}}' ) & EMIT=$!
run wait --mine --after "$(jq -r .after "$OUT")" --timeout 20
wait "$EMIT"
eq "a new run's first event wakes it, read before the set was" "change:32" "$(jq -r '"\(.woke):\(.run.id)"' "$OUT")"
# Another session's run never wakes it.
( sleep 1; stub emit '{"type": "run.started", "subject_type": "Run", "subject_id": 99, "payload": {}}' ) & EMIT=$!
run wait --mine --after "$(jq -r .after "$OUT")" --timeout 3
wait "$EMIT"
eq "another session's run doesn't wake it" "timeout" "$(jq -r .woke "$OUT")"
# A run of its own that ended between two waits is in the next one, which reads its end (--after).
LAST=$(jq -r .after "$OUT")
stub emit '{"type": "run.finished", "subject_type": "Run", "subject_id": 34, "payload": {"status": "done"}}'
stub config '{"mine": [34]}'
run wait --mine --after "$LAST" --until end --timeout 5
eq "an end between two waits isn't missed" "end:34" "$(jq -r '"\(.woke):\(.run.id)"' "$OUT")"
stub config '{"no_mine": true}'
run wait --mine --timeout 1; rc "an app without agent/runs/ -> 4" 4 $?
has "it says the app is older" "older" "$(cat "$ERR")"
stub config '{"no_mine": false, "mine": []}'

# --until end|ask: a run that ended is answered once; the answer's after moves past it, so the next wait reports the
# run still going (round 2: it answered the same end again and again, its after unchanged).
E=$(curl -s -X POST -H 'Content-Type: application/json' "$BASE/stub/emit" \
  --data '{"type": "run.finished", "subject_type": "Run", "subject_id": 34, "payload": {"status": "done"}}' | jq -r .id)
FROM=$((E - 1))
stub config '{"mine": [34, 30]}'
run wait --mine --after "$FROM" --until end --timeout 5
eq "the ended run is reported" "end:34" "$(jq -r '"\(.woke):\(.run.id)"' "$OUT")"
NEXT=$(jq -r .after "$OUT")
[ "$NEXT" -gt "$FROM" ] && _c ok "its after moves past the end it reported" || _c no "its after moves past the end it reported ($FROM -> $NEXT)"
( sleep 1; curl -s -X POST -H 'Content-Type: application/json' --data '{"id": 30, "status": "done"}' "$BASE/stub/run" >/dev/null
  stub emit '{"type": "run.finished", "subject_type": "Run", "subject_id": 30, "payload": {"status": "done"}}' ) & EMIT=$!
run wait --mine --after "$NEXT" --until end --timeout 20
wait "$EMIT"
eq "re-armed with it, the run still going is reported next" "end:30" "$(jq -r '"\(.woke):\(.run.id)"' "$OUT")"
curl -s -X POST -H 'Content-Type: application/json' --data '{"id": 30, "status": "running"}' "$BASE/stub/run" >/dev/null

# A failed wait still says the after it had, so a re-arm misses nothing that happened meanwhile.
stub config '{"mine": [30], "mine_fail": true}'
run wait --mine --after 105 --timeout 5; rc "a failed list read -> 1" 1 $?
eq "it says the after it had" "error:105" "$(jq -r '"\(.woke):\(.after)"' "$OUT")"
stub config '{"mine_fail": false, "events_fail": true}'
run wait --mine --after 106 --timeout 5; rc "the API gone under the long-poll -> 1" 1 $?
eq "it says the after it had, there too" "error:106" "$(jq -r '"\(.woke):\(.after)"' "$OUT")"
stub config '{"events_fail": false}'

# JSW-179: the app doesn't answer the list in time, or breaks off: the wait fails with its reason, never without a word
stub config '{"mine_late": "dropped"}'
run wait --mine --after 107 --timeout 5; rc "the list's connection broken off -> 10" 10 $?
has "it says so" "broke off without an answer" "$(cat "$ERR")"
eq "it says the after it had, there too" "error:107" "$(jq -r '"\(.woke):\(.after)"' "$OUT")"
stub config '{"mine_late": ""}'

# Pending (a story's Start, an executor's QA not read yet): not idle; the run it queues joins the wait.
stub config '{"mine": [], "pending": [{"kind": "qa", "id": 10, "issue_key": "JSW-1"}]}'
run wait --mine --timeout 2
eq "a run about to be queued isn't idle" "timeout" "$(jq -r .woke "$OUT")"
( sleep 1; stub config '{"mine": [35], "pending": []}'
  stub emit '{"type": "run.queued", "subject_type": "Run", "subject_id": 35, "payload": {"agent_session": 1, "by_agent_session": 1}}'
  sleep 1; stub emit '{"type": "run.started", "subject_type": "Run", "subject_id": 35, "payload": {}}' ) & EMIT=$!
run wait --mine --after "$(jq -r .after "$OUT")" --timeout 20
wait "$EMIT"
eq "the pending run, once queued, is watched" "change:run.started:35" "$(jq -r '"\(.woke):\(.event.type):\(.run.id)"' "$OUT")"

# A notice wakes every form, once: the next wait goes on from its cursor.
run events --types 'run.*' --limit 200; FROM=$(jq -r .after "$OUT")
for t in run.over_time run.context_high setup_run.context_limit; do
  for u in ask end change; do
    stub emit "{\"type\": \"$t\", \"subject_type\": \"Run\", \"subject_id\": 11, \"payload\": {\"limit_min\": 120}}"
    run wait 11 --until "$u" --after "$FROM" --timeout 20
    eq "$t wakes --until $u" "notice $t" "$(jq -r '.woke + " " + .event.type' "$OUT")"
    FROM=$(jq -r .after "$OUT")
  done
done
stub emit '{"type": "run.over_time", "subject_type": "Run", "subject_id": 99, "payload": {}}'
run wait 11 --until end --after "$FROM" --timeout 2; eq "another run's notice doesn't" "timeout" "$(jq -r .woke "$OUT")"

# The lead skill's watch (lead/SKILL.md, "The watch"), run as it is written.
awk '/^\*\*The watch\*\*/{f=1} f&&/^```bash$/{g=1; next} g&&/^```$/{exit} g' "$HERE/../../../lead/SKILL.md" > "$TMP/watch.sh"
[ -s "$TMP/watch.sh" ] && _c ok "the lead skill has the watch" || _c no "the lead skill has the watch"
watch() { CLAUDE_PLUGIN_ROOT="$HERE/../../../.." bash "$TMP/watch.sh" >"$OUT" 2>"$ERR"; }
# What it prints: the wait's JSON, whose `after` the next one starts from, then its exit.
watched() { printf '%s %s %s' "$(sed '$d' "$OUT" | jq -r .woke)" "$(sed '$d' "$OUT" | jq -r '.after | type')" "$(tail -1 "$OUT")"; }
stub config '{"mine": [], "pending": []}'
watch; eq "nothing in flight: the watch ends idle, and says its after and its exit" "idle number exit=0" "$(watched)"
stub config '{"mine": [30], "mine_fail": true}'
watch; eq "a failed wait: the watch ends with the after to re-arm from" "error number exit=1" "$(watched)"
A=$(sed '$d' "$OUT" | jq -r .after)
stub config '{"mine_fail": false, "mine": []}'
sed "s/; echo/ --after $A; echo/" "$TMP/watch.sh" > "$TMP/watch2.sh" && mv "$TMP/watch2.sh" "$TMP/watch.sh"   # as the text says: --after N before the ;
watch; eq "armed again from it, it runs" "idle number exit=0" "$(watched)"

# 14. landings (JSW-116) ------------------------------------------------------
# wait --landing KEY|ID: at once when it has ended (whatever --until says), else on its end; --until change on each step.
run wait --landing 50 --until end --timeout 20; rc "wait --landing on an ended landing -> 0" 0 $?
eq "it answers end at once, with its status and error" "end:failed:the gate read conflict" "$(jq -r '"\(.woke):\(.landing.status):\(.landing.error)"' "$OUT")"
eq "it read GET landings/<id>/" "/api/v1/landings/50/" "$(last -r .path)"
T0=$(date +%s); run wait --landing 50 --timeout 20; rc "wait --landing (the default --until change) on an ended landing -> 0" 0 $?
eq "it answers end at once too, not at its timeout (review run 582)" "end:null:yes" \
  "$(jq -r --argjson d "$(( $(date +%s) - T0 ))" '"\(.woke):\(.event):\(if $d < 10 then "yes" else "no" end)"' "$OUT")"
run wait --landing 50 --until change --timeout 20; rc "wait --landing --until change on an ended landing -> 0" 0 $?
eq "and so does an explicit --until change" "end:failed" "$(jq -r '"\(.woke):\(.landing.status)"' "$OUT")"
run wait --landing JSW-1 --until end --timeout 20; rc "wait --landing KEY -> 0" 0 $?
eq "a KEY is the issue's latest landing" "end:50" "$(jq -r '"\(.woke):\(.landing.id)"' "$OUT")"
has "it says which one that is, and when it was asked for" "JSW-1's latest landing is 50, asked for at 2026-12-01T08:00:00Z" "$(cat "$ERR")"
run wait --landing JSW-2 --timeout 1; rc "a KEY with no landing -> 4" 4 $?
has "it says how to queue one" "jsw merge JSW-2" "$(cat "$ERR")"
run wait --landing 404 --timeout 1; rc "no such landing -> 4" 4 $?
eq "and still says its after" "error" "$(jq -r .woke "$OUT")"
run wait --landing 51 --until ask; rc "a landing never asks: --until ask -> 2" 2 $?
run wait --landing 51 11; rc "--landing and RUN -> 2" 2 $?
run wait --landing 51 --mine; rc "--landing and --mine -> 2" 2 $?
( sleep 1; stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 52, "payload": {"step": "merge"}}'
  stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 51, "payload": {"step": "merge", "ok": true}}' ) & EMIT=$!
run wait --landing 51 --until change --timeout 20; rc "wait --landing --until change -> 0" 0 $?
wait "$EMIT"
eq "its step wakes it, another landing's doesn't" "change:landing.step:51" "$(jq -r '"\(.woke):\(.event.type):\(.event.subject_id)"' "$OUT")"
L_AFTER=$(jq -r .after "$OUT")
( sleep 1; stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 51, "payload": {"step": "gate"}}'
  stub landing '{"id": 51, "status": "done"}'
  stub emit '{"type": "landing.finished", "subject_type": "Landing", "subject_id": 51, "payload": {"status": "done", "error": ""}}' ) & EMIT=$!
run wait --landing 51 --until end --after "$L_AFTER" --timeout 20; rc "wait --landing --until end -> 0" 0 $?
wait "$EMIT"
eq "a step doesn't wake an end wait; landing.finished does, with its status" "end:landing.finished:done" "$(jq -r '"\(.woke):\(.event.type):\(.landing.status)"' "$OUT")"
eq "its after is the end's" "$(jq -r .event.id "$OUT")" "$(jq -r .after "$OUT")"
run wait --landing 51 --until end --timeout 20
eq "a second wait on it answers end at once" "end:null" "$(jq -r '"\(.woke):\(.event)"' "$OUT")"
stub landing '{"id": 51, "status": "running"}'
run wait --landing 51 --until end --timeout 1
eq "a landing that doesn't end: timeout" "timeout:[51]" "$(jq -c -r '"\(.woke):\(.landings | tojson)"' "$OUT")"

# wait --mine: its landings (the ones it asked for, the user's on its issues) are in the set, its runs' rules.
export JSW_TOKEN=tok-1
stub config '{"mine": [], "pending": [], "mine_landings": [51]}'
run wait --mine --timeout 2
eq "a live landing of its own: not idle" "timeout:[51]" "$(jq -r '"\(.woke):\(.landings | tojson)"' "$OUT")"
M_AFTER=$(jq -r .after "$OUT")
( sleep 1; stub emit '{"type": "landing.step", "subject_type": "Landing", "subject_id": 51, "payload": {"step": "merge"}}'
  stub landing '{"id": 51, "status": "done"}'
  stub emit '{"type": "landing.finished", "subject_type": "Landing", "subject_id": 51, "payload": {"status": "done"}}' ) & EMIT=$!
run wait --mine --after "$M_AFTER" --until end --timeout 20; rc "wait --mine on a landing -> 0" 0 $?
wait "$EMIT"
eq "its landing's end wakes it: the landing, no run" "end:landing.finished:51:done:null" "$(jq -r '"\(.woke):\(.event.type):\(.landing.id):\(.landing.status):\(.run)"' "$OUT")"
M_AFTER=$(jq -r .after "$OUT")
run wait --mine --after "$M_AFTER" --timeout 2
eq "answered once: ended, and nothing after it, the set is empty again" "idle" "$(jq -r .woke "$OUT")"
# The user's Merge on an issue it watches joins during the wait; its own landing.queued never wakes it.
stub landing '{"id": 51, "status": "queued"}'
( sleep 1; stub config '{"mine": [30], "mine_landings": [51]}'
  stub emit '{"type": "landing.queued", "subject_type": "Landing", "subject_id": 51, "payload": {"by": "manager-1 for admin", "by_agent_session": 1}}'
  sleep 1; stub emit '{"type": "landing.started", "subject_type": "Landing", "subject_id": 51, "payload": {}}' ) & EMIT=$!
stub config '{"mine": [30], "mine_landings": []}'
run wait --mine --timeout 20
wait "$EMIT"
eq "its own landing.queued doesn't wake it; the landing joins and its start does" "change:landing.started:51" "$(jq -r '"\(.woke):\(.event.type):\(.landing.id)"' "$OUT")"
( sleep 1; stub emit '{"type": "landing.queued", "subject_type": "Landing", "subject_id": 50, "payload": {"by": "admin", "by_agent_session": null}}' ) & EMIT=$!
stub config '{"mine": [30], "mine_landings": [51, 50]}'
run wait --mine --after "$(jq -r .after "$OUT")" --timeout 20
wait "$EMIT"
eq "the user's landing on its issue wakes it" "change:landing.queued:50" "$(jq -r '"\(.woke):\(.event.type):\(.landing.id)"' "$OUT")"
( sleep 1; stub emit '{"type": "landing.finished", "subject_type": "Landing", "subject_id": 52, "payload": {"status": "done"}}' ) & EMIT=$!
run wait --mine --after "$(jq -r .after "$OUT")" --until end --timeout 3
wait "$EMIT"
eq "another landing never wakes it" "timeout" "$(jq -r .woke "$OUT")"
stub config '{"mine": [], "mine_landings": [], "no_landings": true}'
run wait --mine --timeout 2
eq "an app from before JSW-116 (no landings key): idle as before" "idle" "$(jq -r .woke "$OUT")"
stub config '{"no_landings": false}'
stub landing '{"id": 51, "status": "running"}'
unset JSW_TOKEN

# JSW-92: entry check sends the entry's secret, never a token (even with JSW_TOKEN set), and says the answer.
JSW_TOKEN=tok-lead JSW_ENTRY_SECRET=s7 CLAUDE_CODE_SESSION_ID= J entry check 7 --key JSW-5 --command dismiss >"$OUT" 2>"$ERR"
rc "entry check, the entry's job -> 0" 0 $?
eq "it asks the confirm route with the key and the command" '["/api/v1/entries/7/confirm/","JSW-5","dismiss"]' "$(last -c '[.path, .query.key, .query.command]')"
eq "with the secret and no token" '["s7",""]' "$(last -c '[.secret, .auth]')"
eq "the answer is printed" "user dismiss" "$(jq -r '"\(.started) \(.command)"' "$OUT")"
JSW_ENTRY_SECRET=s7 CLAUDE_CODE_SESSION_ID=conv-A J entry check 7 --key JSW-5 --command merge >"$OUT" 2>"$ERR"
rc "from a conversation: refused by the app -> 5" 5 $?
JSW_ENTRY_SECRET=s7 CLAUDE_CODE_SESSION_ID= J entry check 8 --key JSW-5 --command merge >"$OUT" 2>"$ERR"; rc "no such entry -> 4" 4 $?
J entry check x --key JSW-5 --command merge >"$OUT" 2>"$ERR"; rc "an id that isn't one -> 2" 2 $?
J entry check 7 --key JSW-5 >"$OUT" 2>"$ERR"; rc "no --command -> 2" 2 $?
unset JSW_TOKEN

# JSW-124: a playground's chat — list, read it, send a message (the run scope's).
run playground list; rc "playground list -> 0" 0 $?
eq "every project's live playgrounds" '[[40,"tab-layout","p"],[41,"dark","o"]]' "$(jq -c '[.playgrounds[] | [.id, .name, .project]]' "$OUT")"
run playground list --project o; eq "--project keeps one's" '[41]' "$(jq -c '[.playgrounds[].id]' "$OUT")"
run playground chat 40; rc "playground chat -> 0" 0 $?
eq "it reads the chat's route" '["GET","/api/v1/playgrounds/40/chat/"]' "$(last -c '[.method, .path]')"
eq "each turn's message and reply" '[60,"Move the tabs.","Moved them; committed abc123."]' "$(jq -c '.turns[0] | [.id, .message, .reply]' "$OUT")"
eq "and the subagents it went on without" '[["a1f0","limit"]]' "$(jq -c '[.turns[0].unfinished_subagents[] | [.id, .state]]' "$OUT")"
eq "trimmed: no run payload beyond the turn's" 'null' "$(jq -c '.turns[0].allowed_tools' "$OUT")"
eq "and why a message can or can't be sent" '""' "$(jq -c .refusal "$OUT")"
run playground chat 40 --full; eq "--full: each turn as the app gives it" '[]' "$(jq -c '.turns[0].allowed_tools' "$OUT")"
run playground chat 9; rc "no chat there -> 4" 4 $?
run playground chat x; rc "an id that isn't one -> 2" 2 $?
printf 'Make the tabs blue.\n' > "$TMP/msg"
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground say 40 --note-file "$TMP/msg" >"$OUT" 2>"$ERR"
rc "playground say, the lead -> 0" 0 $?
eq "it posts the message to the chat" '["POST","/api/v1/playgrounds/40/chat/","Make the tabs blue."]' "$(last -c '[.method, .path, .body.message]')"
eq "and prints the turn it queued: wait's RUN" '[61,"queued"]' "$(jq -c '[.id, .status]' "$OUT")"
echo 'From stdin.' | JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground say 40 --note-file - >"$OUT" 2>"$ERR"
eq "--note-file - reads stdin" '"From stdin."' "$(last -c .body.message)"
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground say 40 --text busy >"$OUT" 2>"$ERR"
rc "a turn under way: refused -> 5" 5 $?
has "with the app's reason" "turn 61 is running" "$(cat "$ERR")"
JSW_TOKEN=tok-1 J playground say 40 --text "Again." >"$OUT" 2>"$ERR"
rc "a session without the run scope -> 5" 5 $?
has "the app says which scope" "no run scope" "$(cat "$ERR")"
run playground say 40 --text "   "; rc "an empty message -> 2" 2 $?
run playground say 40; rc "no message -> 2" 2 $?
run playground say 40 --text a --note-file "$TMP/msg"; rc "both a text and a file -> 2" 2 $?
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground say 40 --text "Now." --anyway >"$OUT" 2>"$ERR"
eq "--anyway: beside a subagent at work" '{"message":"Now.","anyway":true}' "$(last -c .body)"
# A lead's subagent linked to the playground it works in.
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground agent 40 a473ad4c5632a2660 >"$OUT" 2>"$ERR"; rc "playground agent -> 0" 0 $?
eq "it posts the id alone: the session is the caller's" '["POST","/api/v1/playgrounds/40/agents/",{"agent":"a473ad4c5632a2660"}]' "$(last -c '[.method, .path, .body]')"
eq "from this conversation" '"conv-A"' "$(last -c .conversation)"
eq "and prints what it linked" '{"linked":true,"playground":40,"agent":{"id":"a473ad4c5632a2660","session":"conv-A","description":"Sketch the page","state":"working","model":"claude-opus-5-6","cost_usd":null}}' "$(jq -c . "$OUT")"
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground agent 40 a-again >"$OUT" 2>"$ERR"; rc "linked already -> 0" 0 $?
eq "and says it was" 'false' "$(jq -c .linked "$OUT")"
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground agent 40 a-other >"$OUT" 2>"$ERR"; rc "another session's -> 5" 5 $?
has "with the app's reason" "name its session" "$(cat "$ERR")"
JSW_TOKEN=tok-lead CLAUDE_CODE_SESSION_ID=conv-A J playground agent 40 a-other --session conv-old >"$OUT" 2>"$ERR"; rc "its session named -> 0" 0 $?
eq "it is sent" '{"agent":"a-other","session":"conv-old"}' "$(last -c .body)"
run playground agent 40; rc "no agent id -> 2" 2 $?
run playground agent 40 ../x; rc "an agent id that isn't one -> 2" 2 $?
run playground agent x a1; rc "a playground that isn't one -> 2" 2 $?
run playground agent 40 a1 --session; rc "--session with none -> 2" 2 $?
run playground nope; rc "an unknown playground verb -> 2" 2 $?

echo "== $PASS passed, $FAIL failed =="
[ "$FAIL" -eq 0 ]
