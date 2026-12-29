"""Loopback-only, in-memory server for GaiaUITests.testContinuityAcrossChats."""
import argparse
import json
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
        if parts == ["conversations"]:
            return self.send({"conversations": list(chats.values()), "continuation": {"userEvents": {"cursor": 1}}})
        inspection = self.server.inspections.get(tuple(map(unquote, parts)))
        if self.command == "GET" and inspection is not None:
            return self.send(inspection)
        if parts and parts[0] in ["assistants", "runs", "computers", "tools", "models"]:
            return self.send({parts[0]: []})
        if len(parts) < 2 or parts[0] != "conversations" or parts[1] not in chats:
            return self.send({}, 404)
        return self.conversation(parts, q)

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
    parser.add_argument("--revoke-after-open", action="store_true")
    parser.add_argument("--team-inspection", type=Path, help="Directory with synthetic team inspection responses")
    args = parser.parse_args()
    with HTTPServer(("127.0.0.1", args.port), Handler) as server:
        server.inspections = team_inspection(args.team_inspection) if args.team_inspection else {}
        server.revoke_after_open = args.revoke_after_open
        server.source_revoked = False
        print(server.server_port, flush=True)
        server.serve_forever()
