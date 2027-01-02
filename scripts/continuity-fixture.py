"""Loopback-only, in-memory server for GaiaUITests.testContinuityAcrossChats."""
import argparse
import json
import time
from datetime import datetime, timezone, timedelta
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.parse import parse_qs, unquote, urlsplit

now = datetime.now(timezone.utc)


def stamp(minutes):
    return (now - timedelta(minutes=minutes)).isoformat(timespec="milliseconds").replace("+00:00", "Z")


def chat(key, title, count, age, pinned=False):
    return {
        "id": key, "title": title, "model": "GAIA", "userId": "fixture", "fresh": False,
        "summaryVersion": 1, "lastActivityAt": stamp(age), "createdAt": stamp(age+2000),
        "hasUnread": key == "android", "latestMessageSequence": count,
        "lastReadMessageSequence": count-3 if key == "android" else count,
        "pinRevision": int(pinned), "pinnedAt": stamp(15) if pinned else None, "messagePagingSupported": True,
    }


chats = {
    c["id"]: c for c in [
        chat("answer", "Release follow-up", 4, 4),
        chat("itinerary", "Autumn hiking itinerary", 18, 35),
        chat("web", "Framework release", 100000, 62),
        chat("android", "Android release", 50000, 1482, True),
        chat("kitchen", "Weeknight recipes", 17, 5490),
    ]
}


def message(key, i):
    result = {
        "id": f"{key}-{i}", "sequence": i, "conversationId": key, "timestamp": stamp(1482),
        "role": "user" if i % 2 else "assistant", "content": f"Release note {i}",
    }
    if key == "calendar":
        result["content"] = [
            "Why does the calendar skip the first event of the day?",
            "The date filter may be excluding events that start exactly at midnight. A boundary test would catch that.",
            "Can you hand that fix off to GAIA Code?",
            [{
                "type": "tool_invocation", "toolId": "gaiaCodeDelegation", "status": "completed",
                "toolInvocationId": "calendar-check", "functionName": "prepare_code_task",
                "displayResult": {"value": {"status": "draft", "task": code_prompt, "id": "a" * 64}},
            }, {"type": "text", "text": "I drafted the task. Review the instructions and choose a repository to start."}],
        ][i-1]
    if key == "answer":
        result["content"] = [
            "Where did we leave yesterday’s release?",
            "Do you mean the Android app or the Framework?",
            "The Android one.",
            "We agreed to finish accessibility testing before expanding the rollout. I haven’t checked the current rollout status.",
        ][i-1]
        if i == 4:
            result["conversationSources"] = [{
                "conversationId": "android", "messageId": "android-2317",
                "title": "Android release", "timestamp": stamp(1482),
            }]
    if key == "android":
        result["content"] = {
            2313: "Are the release notes ready?",
            2314: "Yes. The final checklist still has two open items.",
            2315: "What needs to happen before expanding the rollout?",
            2316: "The remaining checks cover large text and screen reader navigation.",
            2317: "Let’s finish accessibility testing before we expand the rollout.",
            2318: "Agreed. We’ll check both text scaling and TalkBack first.",
            2319: "Can you summarize the test cases?",
            2320: "For large text, check the composer and settings. For TalkBack, verify the actions on each chat.",
        }.get(i, f"Release note {i}")
    return result


def team_inspection(directory):
    """Replay only sanitized, disposable integration fixtures on loopback."""
    def read(name):
        return json.loads((directory / f"live-{name}.json").read_text(encoding="utf-8"))

    page, lead, child = read("conversation"), read("run"), read("child")
    conversation = page["conversationId"]
    chats[conversation] = chat(conversation, "Team inspection", 2, 1)
    return {
        ("runs", "experience", "config"): {
            "sampleRate": 0, "inspectionEnabled": True, "conversationInspectionEnabled": True,
        },
        ("runs", "conversations", conversation, "inspection"): page,
        ("runs", lead["runId"], "inspection"): lead,
        ("runs", child["runId"], "inspection"): child,
        ("runs", lead["runId"], "inspection", "sample"): read("sample"),
    }


code_prompt = "Include midnight events in the calendar filter and add a regression test."
code_host = "Managed Docker"
code_pro = "Code Pro"
session_id = "cb685082-aec5-4c28-b811-284cf74dabfc"


def code_list(server, task, origin):
    sessions = [] if server.started is None else [{**task, "origin": "calendar", "draftId": "a" * 64}]
    if origin:
        # A scoped request must still reject unrelated rows from an overbroad response.
        sessions.insert(0, {**task, "id": "unrelated", "title": "Other private chat", "origin": "other"})
    else:
        sessions.extend([
            {**task, "id": "preview", "title": "Update calendar previews", "state": "running"},
            {**task, "id": "docs", "title": "Refresh setup guide", "state": "blocked", "targetId": "docs",
             "repository": "Atlas Docs", "branch": "guide"},
        ])
    return {"sessions": sessions}


def update_archive(handler):
    server = handler.server
    try:
        body = json.loads(handler.rfile.read(int(handler.headers.get("Content-Length", "0"))))
    except ValueError:
        return 400
    if not isinstance(body, dict) or body.get("sessionId") not in ("docs", "review"):
        return 422
    key = body["sessionId"]
    expected = {
        "action": "archive", "version": server.project_version, "sessionId": key,
        "sessionVersion": server.filter_sessions[key]["version"], "archived": key not in server.archived,
    }
    if body != expected or any(type(body[k]) is not type(value) for k, value in expected.items()):
        return 409
    if body["archived"]:
        server.archived.add(key)
        if key == "docs":
            server.fail_archive_read = True
    else:
        server.archived.remove(key)
    server.project_version += 1
    return None


def filter_projects(handler):
    """Archive only the displayed version of an inactive session, without changing its status."""
    server = handler.server
    if handler.command == "POST":
        problem = update_archive(handler)
        if problem:
            return handler.send({}, problem)
    elif handler.command != "GET":
        return handler.send({}, 405)
    elif server.fail_archive_read:
        # The first cold launch after archiving must wait for a successful retry.
        server.fail_archive_read = False
        return handler.send({}, 503)
    return handler.send({
        "version": server.project_version, "projects": [],
        "items": [{"sessionId": key, "archivedVersion": server.filter_sessions[key]["version"], "pinned": False}
                  for key in sorted(server.archived)],
    })


def filter_routes(handler, path, query):
    server = handler.server
    if path == ["projects"]:
        return filter_projects(handler)
    if handler.command == "GET" and path == ["sessions"]:
        return handler.send({"sessions": [] if query.get("origin") else list(server.filter_sessions.values())})
    if handler.command == "GET" and len(path) == 2 and path[0] == "sessions" and path[1] in server.filter_sessions:
        return handler.send(server.filter_sessions[path[1]])
    return handler.send({}, 404)


def code_fixture(handler, path, query):
    server = handler.server
    if path == ["capabilities"]:
        return handler.send({
            "enabled": True, "version": 1, "canCreate": True, "canReview": True,
            **({"projects": True, "archive": True} if server.code_filters else {}),
            "chatDelegation": True, "chatTasks": True, "chatTaskPolicy": "confirm", "repositoryOptional": True,
            "routines": True, "managedRepositories": True, "canPair": True,
            "model": "Code", "models": ["Code", code_pro], "turnModels": True,
            "reasoningEfforts": {"Code": ["low", "high"], code_pro: ["medium", "high"]},
            "targets": [
                {"id": "calendar", "branch": "main", "host": code_host,
                 "name": "Atlas Calendar", "relatedTargetIds": ["docs"]},
                {"id": "docs", "branch": "main", "host": code_host, "name": "Atlas Docs"},
            ],
        })
    if server.code_filters:
        return filter_routes(handler, path, query)
    if path == ["sessions"] and handler.command == "POST":
        body = json.loads(handler.rfile.read(int(handler.headers["Content-Length"])))
        expected = {
            "origin": "calendar", "targetId": "calendar", "model": "Code", "prompt": code_prompt,
            "requestId": "draft-" + "a" * 64, "additionalTargetIds": [],
        }
        if body != expected or server.started is not None:
            return handler.send({}, 422)
        server.started = time.monotonic()
        print("Confirmed one reviewed, single-repository task", flush=True)
    return code_session(handler, path, query)


def follow_up(handler, action):
    """Only the scripted requests advance this test session."""
    server = handler.server
    request = json.loads(handler.rfile.read(int(handler.headers["Content-Length"])))
    if not request.pop("requestId", None):
        return False
    if action == "turns" and server.follow_up == 2:
        expected = {"version": 2, "prompt": "Check the edge cases.\nRun tests.", "model": code_pro,
                    "reasoningEffort": "high"}
    elif action == "queue" and server.follow_up == 3:
        expected = {"version": 3, "attempt": "test-run", "prompt": "Review the test names.",
                    "reasoningEffort": "high"}
    elif action == "stop" and server.follow_up == 4:
        expected = {"version": 4, "attempt": "test-run"}
    else:
        return False
    if request != expected:
        return False
    server.follow_up += 1
    print("Accepted", action, "version", server.follow_up, flush=True)
    return True


def code_task(server, ready):
    task = {
        "id": session_id, "title": "Fix midnight events", "targetId": "calendar",
        "repository": "Atlas Calendar", "branch": "main", "host": code_host, "model": "Code",
        "state": "review" if ready else "running", "version": 2 if ready else 1, "updatedAt": stamp(0),
    }
    if server.follow_up > 2:
        task.update(version=server.follow_up, model=code_pro, reasoningEffort="high", attempt="test-run",
                    state="stopped" if server.follow_up == 5 else "running")
        if server.follow_up == 4:
            task["queuedPrompt"] = "Review the test names."
    return task


def add_review(task, server):
    if server.follow_up == 2:
        task["message"] = "Midnight events now appear in the calendar. The regression test passed."
        task["review"] = {
            "revision": "review-1", "truncated": False,
            "checks": [{"name": "Calendar tests", "status": "passed", "output": "4 passed"}],
            "files": [{"path": "Calendar.swift", "status": "modified"}],
            "diff": "diff --git a/Calendar.swift b/Calendar.swift\n--- a/Calendar.swift\n"
                    "+++ b/Calendar.swift\n@@ -1 +1 @@\n-return start > day\n+return start >= day\n",
        }
    task["history"] = [{"prompt": code_prompt, "model": "Code", "activity": {
        "id": "first-run", "startedAt": stamp(1), "finishedAt": stamp(0), "status": "completed", "entries": [],
        "context": {"at": stamp(0), "accuracy": "measured", "inputTokens": 2400, "windowTokens": 12000,
                    "reservedOutputTokens": 2000, "usableTokens": 10000},
    }}]


def code_session(handler, path, query):
    server = handler.server
    ready = server.started is not None and time.monotonic() - server.started >= 5
    detail = ["sessions", session_id]
    if len(path) == 3 and path[:2] == detail and handler.command == "POST":
        if not ready or not follow_up(handler, path[2]):
            return handler.send({}, 422)
        path = detail
    task = code_task(server, ready)
    if path == ["sessions"] and handler.command == "GET":
        if query.get("origin") not in (None, "calendar"):
            return handler.send({}, 403)
        return handler.send(code_list(server, task, query.get("origin")))
    if path not in (["sessions"], detail) or server.started is None:
        return handler.send({}, 404)
    if ready:
        add_review(task, server)
    return handler.send(task)


class Handler(BaseHTTPRequestHandler):
    def send(self, body, status=200):
        data = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def dispatch(self):
        if self.headers.get("Authorization") != "Bearer simulator-fixture":
            return self.send({}, 401)
        request = urlsplit(self.path)
        parts = request.path.split("/")[3:]
        q = {k: v[0] for k, v in parse_qs(request.query).items()}
        if parts and parts[0] == "code" and self.server.chat_code:
            return code_fixture(self, parts[1:], q)
        if parts == ["conversations"]:
            return self.send({"conversations": list(chats.values()), "continuation": {"userEvents": {"cursor": 1}}})
        inspection = self.inspection(parts)
        if inspection is not None:
            return self.send(inspection)
        if parts and parts[0] in ["assistants", "runs", "computers", "tools", "models"]:
            return self.send({parts[0]: []})
        if len(parts) < 2 or parts[0] != "conversations" or parts[1] not in chats:
            return self.send({}, 404)
        return self.conversation(parts, q)

    def inspection(self, parts):
        if self.command != "GET":
            return None
        if self.server.chat_code:
            if parts == ["integrations"]:
                return {"integrations": [{"provider": "github", "enabled": True}]}
            if parts == ["integrations", "connected"]:
                return {"integrations": [{"provider": "github", "isPrimary": True}]}
        return self.server.inspections.get(tuple(map(unquote, parts)))

    def conversation(self, parts, q):
        key = parts[1]
        selected = chats[key]
        if self.command == "DELETE":
            if key != "android" or len(parts) != 2:
                return self.send({}, 409)
            del chats[key]
            return self.send({"message": "Conversation deleted successfully"})
        if len(parts) == 2:
            return self.send(selected)
        if self.command == "PUT" and parts[2:] == ["pin"]:
            return self.set_pin(selected)
        if self.command == "POST" and parts[2:] == ["read"]:
            print("Unexpected read receipt", key, flush=True)
            return self.send({}, 400)
        if parts[2:] != ["messages", "page"]:
            return self.send({}, 404)
        return self.message_page(key, selected["latestMessageSequence"], q)

    def set_pin(self, selected):
        payload = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        if payload.get("pinRevision") != selected["pinRevision"]:
            return self.send({}, 409)
        if bool(selected["pinnedAt"]) != payload["pinned"]:
            selected["pinRevision"] += 1
            selected["summaryVersion"] += 1
            selected["pinnedAt"] = stamp(0) if payload["pinned"] else None
        return self.send(selected)

    def message_page(self, key, count, q):
        limit = max(1, min(100, int(q.get("limit", "50"))))
        first = max(1, count-limit+1)
        if "aroundMessageId" in q:
            if "sourceConversationId" in q and self.server.source_revoked:
                return self.send({}, 403)
            if "sourceConversationId" in q and (q["sourceConversationId"] != "answer"
                    or q.get("answerMessageId") != "answer-4" or q["aroundMessageId"] != "android-2317"):
                return self.send({}, 403)
            if "sourceConversationId" in q and self.server.revoke_after_open and limit > 1:
                self.server.source_revoked = True
            first = max(1, int(q["aroundMessageId"].split("-")[-1])-limit//2)
        elif "before" in q:
            first = max(1, int(q["before"][1:])-limit)
        elif "after" in q:
            first = int(q["after"][1:])+1
        last = min(first+limit-1, count, int(q.get("before", f"b{count+1}")[1:])-1)
        return self.send({
            "messages": [message(key, i) for i in range(first, last+1)],
            "olderCursor": f"b{first}" if first > 1 else None,
            "newerCursor": f"a{last}" if last < count else None,
            "latestMessageSequence": count, "atLatest": last == count,
        })

    do_GET = do_POST = do_PUT = do_DELETE = dispatch


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    parser.add_argument("--chat-code", action="store_true", help="One isolated chat-to-Code journey")
    parser.add_argument("--code-filters", action="store_true", help="Three Code sessions with archive and restore")
    parser.add_argument("--follow-up", action="store_true", help="Open the reviewed task for a follow-up")
    parser.add_argument("--revoke-after-open", action="store_true")
    parser.add_argument("--team-inspection", type=Path, help="Directory with synthetic team inspection responses")
    args = parser.parse_args()
    if args.code_filters and args.follow_up:
        parser.error("--code-filters and --follow-up require separate fixtures")
    with HTTPServer(("127.0.0.1", args.port), Handler) as server:
        server.chat_code = args.chat_code or args.follow_up or args.code_filters
        server.code_filters = args.code_filters
        server.started = time.monotonic() - 10 if args.follow_up else None
        server.follow_up = 2
        if server.code_filters:
            task = code_task(server, ready=True)
            server.filter_sessions = {row["id"]: row for row in code_list(server, task, None)["sessions"]}
            server.filter_sessions["review"] = {**task, "id": "review"}
            server.project_version = 1
            server.archived = set()
            server.fail_archive_read = False
        if server.chat_code:
            chats.clear()
            chats["calendar"] = chat("calendar", "Calendar filters", 4, 1)
        server.inspections = team_inspection(args.team_inspection) if args.team_inspection else {}
        server.revoke_after_open = args.revoke_after_open
        server.source_revoked = False
        print(server.server_port, flush=True)
        server.serve_forever()
