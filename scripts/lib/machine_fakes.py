#!/usr/bin/env python3
"""Stateful fakes of GitHub and Jira for scripts/check-machine.sh (JSW-86): the story machine's scenario harness.

Three entry points, one state directory ($FAKE_STATE):

  machine_fakes.py gh <gh arguments…>     what `gh` answers: `api graphql -f query=…` (the machine's one query per
                                          repo, and one commit's record with its creator: `object(oid:)`), `api
                                          repos/<slug>/commits/<sha>/status` (GitHub's combined status: no creator,
                                          as GitHub answers it), `api repos/<slug>/commits/<sha>/pulls` (the
                                          commit-to-PR index: [] while the repo's `index_lag` switch is on, as GitHub
                                          answers right after a merge), `api repos/<slug>/pulls/<n>` (one PR by
                                          number, consistent at once), `api repos/<slug>/actions/runs?head_sha=…` (CI: the
                                          filtered list) and `…/actions/runs?per_page=100` (the plain one, every
                                          head's, newest first), as contracts/gh.txt says the two are read; the
                                          repo's switches `runs_count` (the filtered list answers this count and no
                                          run, as on 25 December), `runs_extra` (its count is this much above its
                                          runs), `runs_fail` (filtered or plain: that read fails;
                                          garbled: both answer a page that is no JSON), `api -X POST
                                          repos/<slug>/statuses/<sha> -f …` (record review's post: the status as
                                          GitHub answers it, kept hidden from reads while the repo's `stale`
                                          switch is on, as GitHub can answer the old one right after a write);
                                          anything else is an error, so an unexpected call shows.
  machine_fakes.py curl <curl arguments…> what Jira's REST API answers through jira.sh's curl: /search/jql (paged
                                          by nextPageToken to isLast), /issue/<K>/comment (paged by startAt),
                                          POST /issue (a create, its labels, description and assignee kept: issue
                                          view shows the description, JSW-90, and the assignee, JSW-117), GET
                                          /user/search (an account per email, none under the `no_accounts`
                                          switch), PUT /issue/<K>/assignee, POST /issue/<K>/comment (its
                                          text kept, one line per paragraph, under an id of its own).
  machine_fakes.py ctl <command> …        the harness's hands: open, merge and close PRs (a merge is a real git
                                          merge in the bare repo), post commit statuses, CI runs, issues,
                                          links and comments, and the switches that make a read partial.

Git is real: refs and merge commits come from the bare repos the fake's state names, so the machine's fetch and its
GraphQL answer agree exactly as GitHub and git do. Every call is logged in calls.log (`gh <slug> graphql`, `gh <slug>
runs`, `jira <METHOD> <path>`), which is how the harness counts reads.
"""

import json
import os
import re
import subprocess
import sys
import tempfile
import urllib.parse

STATE = os.environ.get("FAKE_STATE", "")


def api_fault(what):
    """The failure sweep (JSW-89, beside JSW-104's FAKE_GIT_NTH): FAKE_API_NTH=<n> makes the nth call to GitHub or Jira
    fail as a server error would, counted in $FAKE_GIT_DIR/api-n (each call traced to api-trace, and api-failed written
    when one was failed). 0 counts and fails none."""
    nth, d = os.environ.get("FAKE_API_NTH"), os.environ.get("FAKE_GIT_DIR")
    if not nth or not d:
        return False
    path = os.path.join(d, "api-n")
    n = (int(open(path).read() or 0) if os.path.exists(path) else 0) + 1
    with open(path, "w") as f:
        f.write(str(n))
    with open(os.path.join(d, "api-trace"), "a") as f:
        f.write(f"{n} {what}\n")
    if str(n) != nth:
        return False
    with open(os.path.join(d, "api-failed"), "w") as f:
        f.write(f"{n} {what}\n")
    return True


def load(name, default):
    path = os.path.join(STATE, name)
    if not os.path.exists(path):
        return default
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def save(name, data):
    with open(os.path.join(STATE, name), "w", encoding="utf-8") as f:
        json.dump(data, f, indent=1, sort_keys=True)


def log(line):
    with open(os.path.join(STATE, "calls.log"), "a", encoding="utf-8") as f:
        f.write(line + "\n")


def git(bare, *args):
    out = subprocess.run(["git", "--git-dir", bare, *args], capture_output=True, text=True)
    return out.stdout.strip() if out.returncode == 0 else ""


# --- GitHub ------------------------------------------------------------------------------------------------------

def gh_state():
    return load("gh.json", {"viewer": "bot", "repos": {}, "statuses": {}, "runs": {}})


def status_of(st, sha, context):
    """The newest status per (commit, context), as GitHub answers `status { context(name:) }`."""
    if not sha:
        return None
    rows = [s for s in st["statuses"].get(sha, []) if s["context"] == context and not s.get("hidden")]
    if not rows:
        return None
    s = rows[-1]
    return {"state": s["state"].upper(), "description": s["description"], "createdAt": s.get("created", "2026-12-02T00:00:00Z"),
            "creator": {"login": s.get("creator", st["viewer"])}}


def pr_node(st, repo, pr):
    head = pr.get("head_oid") or (git(repo["git"], "rev-parse", f"refs/heads/{pr['head']}") if pr["state"] == "OPEN" else "")
    last = pr.get("last_oid") or head
    return {"number": pr["number"], "state": pr["state"], "baseRefName": pr["base"], "headRefName": pr["head"],
            "headRefOid": head, "isCrossRepository": pr.get("cross", False),
            "mergeCommit": {"oid": pr["merge_oid"]} if pr.get("merge_oid") else None,
            "commits": {"nodes": [{"commit": {"oid": last, "status": {"context": status_of(st, last, "jsw/review")}}}]}}


def gh_graphql(query):
    st = gh_state()
    m = re.search(r'repository\(owner: "([^"]+)", name: "([^"]+)"\)', query)
    slug = f"{m.group(1)}/{m.group(2)}" if m else "?"
    obj = re.search(r'object\(oid: "([0-9a-f]{40})"\) \{ \.\.\. on Commit \{ status \{ context\(name: "([^"]+)"\)', query)
    # One commit's record with its creator (land --check's jsw/land, the review under a lander chain: JSW-98), logged
    # apart from the machine's one query per repo, whose reads the harness counts.
    log(f"gh {slug} object {obj.group(2)}" if obj else f"gh {slug} graphql")
    repo = st["repos"].get(slug)
    if repo is None:
        return 1, {"data": {"viewer": {"login": st["viewer"]}, "repository": None},
                   "errors": [{"message": f"Could not resolve to a Repository with the name '{slug}'."}]}
    if obj:
        sha = git(repo["git"], "rev-parse", "-q", "--verify", f"{obj.group(1)}^{{commit}}")
        return 0, {"data": {"viewer": {"login": st["viewer"]}, "repository": {
            "object": {"status": {"context": status_of(st, sha, obj.group(2))}} if sha else None}}}
    if "fragment C" in query and "pullRequests(" not in query:
        return 1, {"errors": [{"message": "Fragment C was defined, but not used"}]}
    data = {}
    for alias, name in re.findall(r'(r\d+): ref\(qualifiedName: "refs/heads/([^"]+)"\)', query):
        sha = git(repo["git"], "rev-parse", "-q", "--verify", f"refs/heads/{name}^{{commit}}")
        if repo.get("moved_ref") == name and sha:
            sha = "f" * 40   # the query sees another tip than the fetch did: the base moved between the reads
        data[alias] = {"target": {"oid": sha, "status": {"context": status_of(st, sha, "jsw/qa")}}} if sha else None
    for alias, field, name, first in re.findall(r'([hs]\d+): pullRequests\((headRefName|baseRefName): "([^"]+)", first: (\d+)\)', query):
        key = "head" if field == "headRefName" else "base"
        prs = [p for p in repo["prs"] if p[key] == name]
        prs.sort(key=lambda p: p["number"])
        nodes = [pr_node(st, repo, p) for p in prs[: int(first)]]
        total = len(prs) + (1 if repo.get("total_extra") else 0)
        data[alias] = {"totalCount": total, "pageInfo": {"hasNextPage": len(prs) > int(first) or bool(repo.get("has_next"))},
                       "nodes": nodes}
    answer = {"data": {"viewer": {"login": st["viewer"]}, "repository": data}}
    if repo.get("errors"):
        answer["errors"] = [{"message": repo["errors"]}]
        return 1, answer
    return 0, answer


def gh_main(args):
    if api_fault("gh " + " ".join(args)[:200]):
        print("gh: HTTP 502: Bad Gateway (injected)", file=sys.stderr)
        return 1
    if os.environ.get("GH_TOKEN", "") != "fake-token":
        print("fake gh: GH_TOKEN is not the project's PAT", file=sys.stderr)
        return 4
    if os.environ.get("JSW_ENTRY_SECRET") and STATE:  # JSW-92: the entry's secret never reaches a call after the confirm
        with open(os.path.join(STATE, "secret-seen"), "a") as seen:
            seen.write(" ".join(args)[:120] + "\n")
    if args[:2] == ["api", "graphql"]:
        query = ""
        i = 2
        while i < len(args):
            if args[i] in ("-f", "-F", "--raw-field", "--field") and args[i + 1].startswith("query="):
                query = args[i + 1][len("query="):]
                i += 2
            else:
                i += 1
        rc, answer = gh_graphql(query)
        print(json.dumps(answer))
        if rc:
            print(f"gh: {answer['errors'][0]['message']}", file=sys.stderr)
        return rc
    if args[:3] == ["api", "-X", "POST"] and re.fullmatch(r"repos/[^/]+/[^/]+/statuses/[0-9a-f]{40}", args[3] if len(args) > 3 else ""):
        parts = args[3].split("/")
        slug, sha = f"{parts[1]}/{parts[2]}", parts[4]
        fields = dict(a.split("=", 1) for a in args[4:] if "=" in a)
        log(f"gh {slug} status {fields.get('context', '?')}")
        st = gh_state()
        repo = st["repos"].get(slug)
        if repo is None or not git(repo["git"], "rev-parse", "-q", "--verify", f"{sha}^{{commit}}"):
            print('{"message":"No commit found for SHA: %s","status":"422"}' % sha)
            print(f"gh: No commit found for SHA: {sha} (HTTP 422)", file=sys.stderr)
            return 1
        st["posted"] = st.get("posted", 0) + 1
        row = {"context": fields["context"], "state": fields["state"], "description": fields["description"],
               "creator": st["viewer"], "created": "2026-12-02T00:01:%02dZ" % st["posted"], "id": 9000 + st["posted"],
               "hidden": bool(repo.get("stale"))}
        st["statuses"].setdefault(sha, []).append(row)
        save("gh.json", st)
        print(json.dumps({"id": row["id"], "state": row["state"], "context": row["context"], "description": row["description"],
                          "created_at": row["created"], "creator": {"login": row["creator"]}}))
        return 0
    m = re.fullmatch(r"repos/([^/]+/[^/]+)/commits/([0-9a-f]{40})/statuses\?per_page=100", args[1] if len(args) > 1 and args[0] == "api" else "")
    if m:   # every status of a commit, newest first, with its creator (record review's look at what is there, JSW-179)
        slug, sha = m.groups()
        log(f"gh {slug} statuses")
        print(json.dumps([{"id": s.get("id", 0), "context": s["context"], "state": s["state"], "description": s["description"],
                           "created_at": s.get("created", ""), "creator": {"login": s.get("creator", "bot")}}
                          for s in reversed(gh_state()["statuses"].get(sha, [])) if not s.get("hidden")]))
        return 0
    m = re.fullmatch(r"repos/([^/]+/[^/]+)/commits/([0-9a-f]{40})/(status|pulls)", args[1] if len(args) > 1 and args[0] == "api" else "")
    if m:   # a commit's combined status (no machine read uses it), or the PRs it is the merge commit of (land --check)
        slug, sha, what = m.groups()
        log(f"gh {slug} {what}")
        st = gh_state()
        repo = st["repos"].get(slug)
        if repo is None:
            print('{"message":"Not Found","status":"404"}')
            print("gh: Not Found (HTTP 404)", file=sys.stderr)
            return 1
        if what == "status":   # as GitHub answers it: no creator, so a record read here could never be told valid
            newest = {}
            for s in st["statuses"].get(sha, []):
                if not s.get("hidden"):
                    newest[s["context"]] = s
            print(json.dumps({"sha": sha, "statuses": [
                {"context": s["context"], "state": s["state"], "description": s["description"],
                 "created_at": s.get("created", ""), "updated_at": s.get("created", ""), "id": s.get("id", 0)}
                for s in reversed(list(newest.values()))]}))
        elif repo.get("index_lag"):   # GitHub fills its commit-to-PR index asynchronously: [] right after a merge (JSW-102)
            print("[]")
        else:
            print(json.dumps([{"number": p["number"], "merge_commit_sha": p.get("merge_oid"), "merged_at": "2026-12-02T00:00:00Z",
                               "head": {"ref": p["head"]}, "base": {"ref": p["base"]}}
                              for p in repo["prs"] if p.get("merge_oid") == sha and p["state"] == "MERGED"]))
        return 0
    m = re.fullmatch(r"repos/([^/]+/[^/]+)/pulls/(\d+)", args[1] if len(args) > 1 and args[0] == "api" else "")
    if m:   # one PR by number (land --check, JSW-102): its own record, consistent the moment it merges
        slug, n = m.group(1), int(m.group(2))
        log(f"gh {slug} pull")
        repo = gh_state()["repos"].get(slug)
        p = next((p for p in (repo or {}).get("prs", []) if p["number"] == n), None)
        if p is None:
            print('{"message":"Not Found","status":"404"}')
            print("gh: Not Found (HTTP 404)", file=sys.stderr)
            return 1
        merged = p["state"] == "MERGED"
        print(json.dumps({"number": n, "state": "open" if p["state"] == "OPEN" else "closed",
                          "merged_at": "2026-12-02T00:00:00Z" if merged else None,
                          "merge_commit_sha": p.get("merge_oid") if merged else "e" * 40,   # an open PR's: a test merge
                          "head": {"ref": p["head"], "sha": p.get("head_oid") or git(repo["git"], "rev-parse", f"refs/heads/{p['head']}")},
                          "merged_by": {"login": p.get("merged_by", "ada")} if merged else None,
                          "base": {"ref": p["base"]}}))
        return 0
    if args[:2] == ["pr", "create"]:   # pr create -R <slug> --base <b> --head <h> --title <t> --body-file <f>
        opt = {args[i]: args[i + 1] for i in range(2, len(args) - 1) if args[i].startswith("-")}
        slug = opt.get("-R", "")
        log(f"gh {slug} pr create")
        st = gh_state()
        repo = st["repos"].get(slug)
        if repo is None or not git(repo["git"], "rev-parse", "-q", "--verify", f"refs/heads/{opt.get('--head', '')}"):
            print(f"gh: pull request create failed: no branch {opt.get('--head')}", file=sys.stderr)
            return 1
        n = 1 + max([p["number"] for r in st["repos"].values() for p in r["prs"]] + [100])
        repo["prs"].append({"number": n, "state": "OPEN", "head": opt["--head"], "base": opt["--base"], "title": opt.get("--title", "")})
        save("gh.json", st)
        print(f"https://github.com/{slug}/pull/{n}")
        return 0
    if args[:2] == ["pr", "merge"]:   # pr merge <n> -R <slug> --merge --match-head-commit <sha> (user.sh merge, JSW-91)
        n = int(args[2])
        opt = {args[i]: args[i + 1] for i in range(3, len(args) - 1) if args[i] in ("-R", "--match-head-commit")}
        slug = opt.get("-R", "")
        log(f"gh {slug} pr merge")
        if "--merge" not in args:
            print("fake gh: only merge commits here", file=sys.stderr)
            return 1
        st = gh_state()
        repo = st["repos"].get(slug)
        p = next((p for p in (repo or {}).get("prs", []) if p["number"] == n), None)
        if p is not None and p["state"] == "MERGED":   # as the real gh (2.101.0): well, whatever commit was asked for, and no merge sent
            print(f"! Pull request {slug}#{n} was already merged", file=sys.stderr)
            return 0
        if p is None or p["state"] != "OPEN":
            print(f"gh: Pull request #{n} is not open", file=sys.stderr)
            return 1
        head = p.get("head_oid") or git(repo["git"], "rev-parse", f"refs/heads/{p['head']}")
        if opt.get("--match-head-commit") and opt["--match-head-commit"] != head:
            print("GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)", file=sys.stderr)
            return 1
        p["head_oid"] = head
        p["merge_oid"] = merge_in_bare(repo["git"], p["head"], p["base"], f"Merge pull request #{n}")
        p["state"], p["merged_by"] = "MERGED", st["viewer"]
        st.setdefault("merges", []).append(f"{slug}#{n}")
        save("gh.json", st)
        return 0
    if len(args) >= 2 and args[0] == "api" and "/actions/runs?" in args[1]:
        path, _, q = args[1].partition("?")
        slug = "/".join(path.split("/")[1:3])
        sha = urllib.parse.parse_qs(q).get("head_sha", [""])[0]
        which = "filtered" if sha else "plain"
        log(f"gh {slug} runs" if sha else f"gh {slug} all-runs")
        st = gh_state()
        repo = st["repos"].get(slug) or {}
        if repo.get("runs_fail") == "garbled":   # an answer that is no JSON, and no error
            print("<html>Unicorn!</html>")
            return 0
        if repo.get("runs_fail") == which:
            print("gh: Bad Gateway (HTTP 502)", file=sys.stderr)
            return 1
        if not sha:
            runs = [r for k, rows in st["runs"].items() if k.startswith(f"{slug}@") for r in rows]
            runs.sort(key=lambda r: r["id"], reverse=True)
            print(json.dumps({"total_count": len(runs), "workflow_runs": runs[:100]}))
            return 0
        runs = st["runs"].get(f"{slug}@{sha}", [])
        if repo.get("runs_count"):
            print(json.dumps({"total_count": int(repo["runs_count"]), "workflow_runs": []}))
            return 0
        print(json.dumps({"total_count": len(runs) + int(repo.get("runs_extra") or 0), "workflow_runs": runs[:100]}))
        return 0
    print(f"fake gh: unexpected: {' '.join(args)}", file=sys.stderr)
    log("gh unexpected " + " ".join(args))
    return 1


# --- Jira --------------------------------------------------------------------------------------------------------

def jira_state():
    return load("jira.json", {"issues": {}, "comments": {}, "next_id": 10000, "page": 100, "comment_page": 100})


def adf(text):
    return {"type": "doc", "version": 1, "content": [{"type": "paragraph", "content": [{"type": "text", "text": t}]}
                                                      for t in text.split("\n") if t]}


# A team-managed project's workflow: every status reachable from every other (JSW-91: advance's reconcile moves In
# Progress and In Review; nothing moves an issue to Done but the user).
STATUSES = {"11": "To Do", "21": "In Progress", "31": "In Review", "41": "Done"}


def category(status):
    return {"To Do": "new", "Done": "done"}.get(status, "indeterminate")


def link_id(issue, blocker):
    """A "Blocks" link's id: the blocked issue's id and the blocker's number, unique across the project."""
    return f"{issue['id']}{int(blocker.split('-')[1]):04d}"


def issue_json(st, key):
    i = st["issues"][key]
    fields = {"summary": i["summary"], "issuetype": {"name": i["type"], "subtask": i["type"] == "Subtask"},
              "status": {"name": i.get("status", "To Do"), "statusCategory": {"key": category(i.get("status", "To Do"))}},
              "issuelinks": [{"id": link_id(i, b), "type": {"name": "Blocks"}, "inwardIssue": {"key": b}}
                             for b in i.get("blocked_by", [])],
              "labels": i.get("labels", []),
              # the account it is assigned to (JSW-117: every feature the machine creates is the executor's), else null
              "assignee": {"accountId": i["assignee"]} if i.get("assignee") else None}
    if i.get("parent"):
        p = st["issues"].get(i["parent"], {"type": "Epic"})
        fields["parent"] = {"key": i["parent"], "fields": {"issuetype": {"name": p["type"]}}}
    return {"id": str(i["id"]), "key": key, "fields": fields}


def jql_match(st, jql):
    """The two shapes the plugin asks: `key = K OR parent = K`, and `labels = "L" ORDER BY created ASC`."""
    m = re.fullmatch(r"key = (\S+) OR parent = (\S+)", jql)
    if m:
        k = m.group(1)
        if k not in st["issues"]:
            return None
        return [k] + sorted((x for x, i in st["issues"].items() if i.get("parent") == k), key=lambda x: int(x.split("-")[1]))
    m = re.fullmatch(r'labels = "([^"]+)" ORDER BY created ASC', jql)
    if m:
        return sorted((x for x, i in st["issues"].items() if m.group(1) in i.get("labels", [])), key=lambda x: st["issues"][x]["id"])
    return []


APP_URL = "http://app.invalid"   # the web app, as jsw.sh calls it (JSW_URL): its entry confirm route only (JSW-92)


def app_answer(method, url, headers):
    """The app's ``GET entries/<id>/confirm/?key=&command=`` as core/entries.py's ``confirm`` answers it
    (contracts/jsw-api.txt entry-confirm, contracts/user-entry.txt), on ``app.json``'s entries (ctl entry): an entry
    confirmed once is used; and the version handshake."""
    path, _, q = url[len(APP_URL):].partition("?")
    if path == "/status/version/":
        return 200, {"api": 1, "events": 1}
    m = re.fullmatch(r"/api/v1/entries/(\d+)/confirm/", path)
    if method != "GET" or not m:
        return 404, {"error": f"fake app: no route {method} {path}"}
    log(f"app {method} {path}?{q}")
    qs = urllib.parse.parse_qs(q)
    key, command = qs.get("key", [""])[0], qs.get("command", [""])[0]
    app = load("app.json", {"entries": {}})
    row = app.setdefault("entries", {}).get(m.group(1))
    if row is None:
        return 404, {"error": f"no entry {m.group(1)}"}
    if headers.get("authorization") or headers.get("x-jsw-conversation"):
        return 409, {"error": "a session's, a run's or a conversation's call can't confirm an entry: only its own job can"}
    if headers.get("x-jsw-entry-secret", "") != row["secret"]:
        return 409, {"error": f"entry {m.group(1)}'s secret doesn't match"}
    if row.get("used"):
        return 409, {"error": f"entry {m.group(1)} was used"}
    if row["key"] != key:
        return 409, {"error": f"entry {m.group(1)} is {row['key']}'s, not {key}'s"}
    if row["command"] != command:
        return 409, {"error": f"entry {m.group(1)} is {row['command']}, not {command}"}
    row["used"] = True
    save("app.json", app)
    return 200, {"confirmed": True, "entry": int(m.group(1)), "key": key, "command": command,
                 "started": row["started"], "by": "admin"}


def curl_main(args):
    out, method, url, body, cfg = "/dev/null", "GET", "", "", ""
    headers = {}
    i = 0
    while i < len(args):
        a = args[i]
        if a == "-H":
            h = args[i + 1]
            lines = open(h[1:], encoding="utf-8").read().splitlines() if h.startswith("@") else [h]
            for line in lines:
                k, _, v = line.partition(":")
                if v.strip():
                    headers[k.strip().lower()] = v.strip()
            i += 2
        elif a == "-o":
            out = args[i + 1]; i += 2
        elif a == "-X":
            method = args[i + 1]; i += 2
        elif a == "-K":
            cfg = sys.stdin.read() if args[i + 1] == "-" else ""; i += 2
        elif a == "--data":
            body = args[i + 1]; i += 2
        elif a in ("-H", "-w", "--max-time", "-F"):
            i += 2
        elif a.startswith("-"):
            i += 1
        else:
            url = a; i += 1

    def say(code, data):
        with open(out, "w", encoding="utf-8") as f:
            f.write("" if data is None else json.dumps(data))
        sys.stdout.write(str(code))
        return 0

    if url.startswith(APP_URL):
        return say(*app_answer(method, url, headers))
    if api_fault(f"jira {method} {url.partition('/rest/api/3')[2][:150]}"):
        return say(503, {"errorMessages": ["fake Jira: unavailable (injected)"]})
    if 'user = "' not in cfg:
        return say(401, {"message": "fake curl: no credential on stdin"})
    path, _, q = url.partition("/rest/api/3")[2].partition("?")
    query = urllib.parse.parse_qs(q)
    log(f"jira {method} {path}")
    st = jira_state()
    if method == "GET" and path == "/search/jql":
        if st.get("search_fails"):
            return say(500, {"errorMessages": ["fake Jira: the search failed"]})
        keys = jql_match(st, query.get("jql", [""])[0])
        if keys is None:
            return say(400, {"errorMessages": [f"An issue with key '{query['jql'][0].split()[2]}' does not exist for field 'key'."]})
        start = int(query.get("nextPageToken", ["0"])[0])
        page = keys[start:start + st.get("page", 100)]
        last = start + len(page) >= len(keys)
        ans = {"issues": [issue_json(st, k) for k in page]}
        for a in ans["issues"]:   # a search that hasn't caught up with a write yet (Jira's is eventually consistent)
            old = st.get("stale_status", {}).get(a["key"])
            if old:
                a["fields"]["status"] = {"name": old, "statusCategory": {"key": category(old)}}
        if not (last and st.get("search_no_islast")):
            ans["isLast"] = last
        if not last:
            ans["nextPageToken"] = str(start + len(page))
        return say(200, ans)
    m = re.fullmatch(r"/issue/([A-Z]+-\d+)", path)
    if method == "GET" and m and m.group(1) in st["issues"]:   # issue view (the old plan and cut read it)
        ans = issue_json(st, m.group(1))
        ans["fields"]["subtasks"] = [{"key": k} for k, i in sorted(st["issues"].items()) if i.get("parent") == m.group(1) and i["type"] == "Subtask"]
        ans["fields"]["comment"] = {"comments": [], "total": 0}
        ans["fields"]["description"] = adf(st["issues"][m.group(1)].get("description", "")) if st["issues"][m.group(1)].get("description") else None
        return say(200, ans)
    m = re.fullmatch(r"/issue/([A-Z]+-\d+)/comment", path)
    if method == "GET" and m:
        if m.group(1) not in st["issues"]:
            return say(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        cs = st["comments"].get(m.group(1), [])
        start = int(query.get("startAt", ["0"])[0])
        size = min(int(query.get("maxResults", ["100"])[0]), st.get("comment_page", 100))
        page = cs[start:start + size]
        total = len(cs) + (1 if st.get("comments_total_extra") else 0)
        return say(200, {"startAt": start, "maxResults": size, "total": total,
                         "comments": [{"id": c["id"], "created": c.get("created", ""), "body": adf(c["text"])} for c in page]})
    m = re.fullmatch(r"/issue/([A-Z]+-\d+)/comment", path)
    if method == "POST" and m:                 # comment add (JSW-90: findings, dismissals, the QA override's reason)
        if m.group(1) not in st["issues"]:
            return say(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        doc = json.loads(body)["body"]
        text = "\n".join("".join(t.get("text", "") for t in p.get("content", [])) for p in doc.get("content", []))
        st["next_comment"] = st.get("next_comment", 20000) + 1
        st["comments"].setdefault(m.group(1), []).append({"id": str(st["next_comment"]), "text": text})
        save("jira.json", st)
        return say(201, {"id": str(st["next_comment"])})
    m = re.fullmatch(r"/issue/([A-Z]+-\d+)/transitions", path)
    if m:                                      # transitions (JSW-91): the ones out of its status; a POST moves it
        if m.group(1) not in st["issues"]:
            return say(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        i = st["issues"][m.group(1)]
        if method == "GET":
            return say(200, {"transitions": [{"id": t, "name": n, "to": {"name": n}} for t, n in STATUSES.items()
                                             if n != i.get("status", "To Do")]})
        if method == "POST":
            t = json.loads(body)["transition"]["id"]
            if t not in STATUSES or STATUSES[t] == i.get("status", "To Do"):
                return say(400, {"errorMessages": [f"Transition id '{t}' is not valid for this issue."]})
            i["status"] = STATUSES[t]
            st.setdefault("moves", []).append(f"{m.group(1)} {STATUSES[t]}")
            save("jira.json", st)
            return say(204, None)
    if method == "POST" and path == "/issueLink":   # issue link add (JSW-91: user.sh relink): "<inward> blocks <outward>"
        b = json.loads(body)
        blocker, blocked = b["inwardIssue"]["key"], b["outwardIssue"]["key"]
        if blocker not in st["issues"] or blocked not in st["issues"]:
            return say(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        lst = st["issues"][blocked].setdefault("blocked_by", [])
        if blocker not in lst:
            lst.append(blocker)
        save("jira.json", st)
        return say(201, None)
    m = re.fullmatch(r"/issueLink/(\d+)", path)
    if method == "DELETE" and m:
        for i in st["issues"].values():
            for b in list(i.get("blocked_by", [])):
                if link_id(i, b) == m.group(1):
                    i["blocked_by"].remove(b)
                    save("jira.json", st)
                    return say(204, None)
        return say(404, {"errorMessages": ["No issue link with id " + m.group(1)]})
    if method == "GET" and path == "/user/search":   # jira.sh's account lookup by email (--assignee, issue assign)
        if st.get("no_accounts"):
            return say(200, [])
        return say(200, [{"accountId": "acct:" + query.get("query", [""])[0]}])
    m = re.fullmatch(r"/issue/([A-Z]+-\d+)/assignee", path)
    if method == "PUT" and m:                  # issue assign (JSW-117: a keyed create found unassigned)
        if m.group(1) not in st["issues"]:
            return say(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})
        st["issues"][m.group(1)]["assignee"] = json.loads(body)["accountId"]
        save("jira.json", st)
        return say(204, None)
    if method == "POST" and path == "/issue":
        f = json.loads(body)["fields"]
        project = f["project"]["key"]
        n = 1 + max([int(k.split("-")[1]) for k in st["issues"] if k.startswith(project + "-")] + [0])
        key = f"{project}-{n}"
        st["next_id"] = st.get("next_id", 10000) + 1
        doc = f.get("description") or {}
        st["issues"][key] = {"id": st["next_id"], "summary": f["summary"], "type": f["issuetype"]["name"],
                             "parent": (f.get("parent") or {}).get("key"), "labels": f.get("labels", []), "status": "To Do",
                             "assignee": (f.get("assignee") or {}).get("accountId"),
                             # its description as plain text, one line per paragraph (JSW-90: a fixes feature's list)
                             "description": "\n".join("".join(t.get("text", "") for t in p.get("content", [])) for p in doc.get("content", []))}
        save("jira.json", st)
        return say(201, {"id": str(st["next_id"]), "key": key})
    return say(404, {"errorMessages": ["Issue does not exist or you do not have permission to see it."]})


# --- the harness's hands ------------------------------------------------------------------------------------------

def merge_in_bare(bare, head, base, message):
    """A real merge of <head> into <base> in the bare repo, through a scratch clone: the merge commit's sha."""
    # GitHub's own git: never one of the machine's calls a sweep fails (FAKE_GIT_NTH, FAKE_GIT_FAIL), nor counted as one
    env = {k: v for k, v in os.environ.items() if k not in ("FAKE_GIT_NTH", "FAKE_GIT_FAIL")}
    env["FAKE_OWN"] = "1"  # nor one that answers late (JSW-179)
    with tempfile.TemporaryDirectory() as d:
        run = lambda *a: subprocess.run(a, cwd=d, env=env, capture_output=True, text=True, check=True)
        run("git", "clone", "-q", "-b", base, bare, ".")
        run("git", "-c", "user.email=t@t", "-c", "user.name=t", "merge", "-q", "--no-ff", "-m", message, f"origin/{head}")
        run("git", "push", "-q", "origin", base)
        return run("git", "rev-parse", "HEAD").stdout.strip()


def ctl(args):
    cmd, a = args[0], args[1:]
    if cmd in ("repo", "pr", "prset", "merge", "close", "status", "run", "set", "viewer", "reveal"):
        st = gh_state()
        if cmd == "repo":                      # repo <slug> <bare>
            st["repos"].setdefault(a[0], {"prs": []})["git"] = a[1]
        elif cmd == "viewer":
            st["viewer"] = a[0]
        elif cmd == "pr":                      # pr <slug> <number> <head> <base> [head_oid]
            repo = st["repos"][a[0]]
            repo["prs"] = [p for p in repo["prs"] if p["number"] != int(a[1])]
            p = {"number": int(a[1]), "state": "OPEN", "head": a[2], "base": a[3]}
            if len(a) > 4 and a[4]:
                p["head_oid"] = a[4]
            repo["prs"].append(p)
        elif cmd == "merge":                   # merge <slug> <number> [who, else ada]: a real merge in the bare repo, by hand
            repo = st["repos"][a[0]]
            p = next(p for p in repo["prs"] if p["number"] == int(a[1]))
            p["head_oid"] = p.get("head_oid") or git(repo["git"], "rev-parse", f"refs/heads/{p['head']}")
            p["merge_oid"] = merge_in_bare(repo["git"], p["head"], p["base"], f"Merge pull request #{a[1]}")
            p["state"], p["merged_by"] = "MERGED", a[2] if len(a) > 2 else "ada"
            print(p["merge_oid"])
        elif cmd == "prset":                   # prset <slug> <number> <field> <value|"">: last_oid, merge_oid, head_oid
            p = next(p for p in st["repos"][a[0]]["prs"] if p["number"] == int(a[1]))
            if a[3]:
                p[a[2]] = a[3]
            else:
                p.pop(a[2], None)
        elif cmd == "close":
            p = next(p for p in st["repos"][a[0]]["prs"] if p["number"] == int(a[1]))
            p["state"] = "CLOSED"
        elif cmd == "status":                  # status <sha> <context> <state> <description> [creator]
            st["posted"] = st.get("posted", 0) + 1   # one clock for every status: a later one reads newer
            st["statuses"].setdefault(a[0], []).append({"context": a[1], "state": a[2], "description": a[3],
                                                        "creator": a[4] if len(a) > 4 else st["viewer"],
                                                        "created": "2026-12-02T00:01:%02dZ" % st["posted"]})
        elif cmd == "run":                     # run <slug> <sha> <workflow file> <status> [conclusion]
            st["run_ids"] = st.get("run_ids", 500) + 1   # a later run of a workflow is a newer one: its number too
            st["runs"].setdefault(f"{a[0]}@{a[1]}", []).append(
                {"id": st["run_ids"], "name": a[2].replace(".yml", ""), "path": f".github/workflows/{a[2]}",
                 "event": "pull_request", "head_sha": a[1], "status": a[3], "conclusion": a[4] if len(a) > 4 else None,
                 "run_number": st["run_ids"], "run_attempt": 1, "created_at": "2026-12-02T00:00:00Z",
                 "updated_at": "2026-12-02T00:00:00Z"})
        elif cmd == "reveal":                  # reveal: every posted status reads now (GitHub caught up)
            for rows in st["statuses"].values():
                for r in rows:
                    r.pop("hidden", None)
        elif cmd == "set":                     # set <slug> <switch> <value|"">: errors, has_next, total_extra, moved_ref, stale, index_lag, runs_count, runs_extra, runs_fail
            if a[2]:
                st["repos"][a[0]][a[1]] = a[2]
            else:
                st["repos"][a[0]].pop(a[1], None)
        save("gh.json", st)
        return 0
    st = jira_state()
    if cmd == "issue":                         # issue <key> <type> <summary> [parent]
        st["next_id"] = st.get("next_id", 10000) + 1
        old = st["issues"].get(a[0], {})
        st["issues"][a[0]] = {"id": old.get("id", st["next_id"]), "type": a[1], "summary": a[2],
                              "parent": a[3] if len(a) > 3 and a[3] else None, "status": old.get("status", "To Do"),
                              "blocked_by": old.get("blocked_by", []), "labels": old.get("labels", [])}
    elif cmd == "links":                       # links <key> <blocker…>: its "Blocks" links, replaced
        st["issues"][a[0]]["blocked_by"] = a[1:]
    elif cmd == "unassign":                    # unassign <key>: nobody's (JSW-117: an issue created before the rule)
        st["issues"][a[0]]["assignee"] = None
    elif cmd == "jstatus":                     # jstatus <key> <status>
        st["issues"][a[0]]["status"] = a[1]
    elif cmd == "drop":                        # drop <key>: deleted from Jira
        st["issues"].pop(a[0], None)
    elif cmd == "comment":                     # comment <key> <id> <text>
        st["comments"].setdefault(a[0], []).append({"id": a[1], "text": a[2]})
    elif cmd == "jset":                        # jset <switch> <json value>: page, comment_page, search_no_islast, stale_status, …
        st[a[0]] = json.loads(a[1])
    elif cmd == "entry":                       # entry <id> <key> <command> <started> <secret>: the app's entry row, unused
        app = load("app.json", {"entries": {}})
        app.setdefault("entries", {})[a[0]] = {"key": a[1], "command": a[2], "started": a[3], "secret": a[4]}
        save("app.json", app)
        return 0
    elif cmd == "entry-used":                  # entry-used <id>: the app's entry, confirmed once already
        app = load("app.json", {"entries": {}})
        app["entries"][a[0]]["used"] = True
        save("app.json", app)
        return 0
    else:
        print(f"machine_fakes ctl: unknown command {cmd}", file=sys.stderr)
        return 2
    save("jira.json", st)
    return 0


if __name__ == "__main__":
    mode, rest = sys.argv[1], sys.argv[2:]
    sys.exit({"gh": gh_main, "curl": curl_main, "ctl": ctl}[mode](rest))
