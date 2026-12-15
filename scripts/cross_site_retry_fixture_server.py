#!/usr/bin/env python3
"""Owned localhost-only FongMi search fixture for production SwiftUI XCUI.
No external streams, plugins, credentials or network requests.
"""
import json
import threading
from collections import Counter
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

_lock = threading.Lock()
_counts = Counter()
_queries = []

class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_args):
        pass

    def respond(self, code, payload):
        raw = json.dumps(payload, ensure_ascii=False).encode("utf-8")
        self.send_response(code)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(raw)))
        self.end_headers()
        self.wfile.write(raw)

    def do_GET(self):
        if self.path == "/health":
            return self.respond(200, {"ok": True})
        if self.path == "/fixture/reset":
            with _lock:
                _counts.clear()
                _queries.clear()
            return self.respond(200, {"ok": True})
        if self.path == "/fixture/authorize-action":
            with _lock:
                _counts["action-authorized"] = 1
            return self.respond(200, {"ok": True})
        if self.path == "/fixture/state":
            with _lock:
                snapshot = {"counts": dict(_counts), "queries": list(_queries)}
            return self.respond(200, snapshot)
        return self.respond(404, {"error": "unknown fixture route"})

    def do_POST(self):
        if self.path not in ("/api/v1/subscriptions/load", "/api/v1/subscriptions/search",
                             "/api/v1/subscriptions/home", "/api/v1/subscriptions/detail",
                             "/api/v1/subscriptions/play", "/api/v1/subscriptions/action"):
            return self.respond(404, {"error": "unknown fixture route"})
        try:
            length = int(self.headers.get("Content-Length", "-1"))
            if not 0 <= length <= 65536:
                return self.respond(413, {"error": "fixture request too large"})
            body = json.loads(self.rfile.read(length))
            if not isinstance(body, dict):
                raise ValueError("object required")
        except (ValueError, UnicodeDecodeError, json.JSONDecodeError):
            return self.respond(400, {"error": "invalid fixture request"})
        if "line-fallback-fixture" in str(body.get("content", "")):
            return self.line_fallback_fixture(body)
        if "alternate-source-fixture" in str(body.get("content", "")):
            return self.alternate_source_fixture(body)
        if self.path.endswith("/load") and "action-retry-fixture" in str(body.get("content", "")):
            return self.respond(200, {
                "content": "owned action-retry-fixture", "url": "", "depots": [],
                "liveCount": 0, "warnings": [], "sites": [
                    {"key": "action-retry", "name": "Owned action source", "type": 4,
                     "searchable": False, "hidden": False, "support": ""}
                ]
            })
        if body.get("siteKey") == "action-retry":
            return self.action_retry_fixture(body)
        if self.path.endswith("/action"):
            return self.respond(404, {"error": "unknown fixture action"})
        if self.path.endswith("/load") and "provider-skip-fixture" in str(body.get("content", "")):
            return self.respond(200, {
                "content": "owned provider-skip-fixture", "url": "", "depots": [],
                "liveCount": 0, "warnings": [], "sites": [
                    {"key": "skip", "name": "Owned skip source", "type": 4,
                     "searchable": False, "hidden": False, "support": ""}
                ]
            })
        if self.path.rsplit("/", 1)[-1] in ("home", "detail", "play"):
            return self.provider_skip_fixture(body)
        if self.path.endswith("/load"):
            return self.respond(200, {
                "content": "owned fixture", "url": "", "depots": [],
                "liveCount": 0, "warnings": [],
                "sites": [
                    # Deliberately put a hidden duplicate B first. A raw
                    # first(where: key) lookup would mislabel B's results.
                    {"key": "b", "name": "Hidden Spoof", "type": 0,
                     "searchable": True, "hidden": True, "support": ""},
                    {"key": "a", "name": "Mirror", "type": 0,
                     "searchable": True, "hidden": False, "support": ""},
                    {"key": "b", "name": "Mirror", "type": 0,
                     "searchable": True, "hidden": False, "support": ""}
                ]
            })
        key = body.get("siteKey")
        keyword = body.get("query")
        if key not in ("a", "b") or not isinstance(keyword, str):
            return self.respond(400, {"error": "invalid fixture site"})
        with _lock:
            _counts[key] += 1
            count = _counts[key]
            _queries.append({"siteKey": key, "query": keyword})
        # An explicit zero-hit search succeeds on both providers; it must
        # not be misreported as a failure or show a retry action.
        if keyword == "no-results":
            return self.respond(200, {
                "categories": [], "filters": {}, "total": 0,
                "page": 1, "hasMore": False, "items": []
            })
        # An oversized terminal page is valid fixture data: the iOS client
        # must retain only 40 entries and explicitly disclose the clipping,
        # even though the provider advertises no further pages.
        if keyword == "oversized-page":
            items = ([{"id": f"a-{index}", "name": f"Fixture {index:02d}",
                       "remarks": None, "folder": False, "action": None}
                      for index in range(41)] if key == "a" else [])
            return self.respond(200, {
                "categories": [], "filters": {}, "total": len(items),
                "page": 1, "hasMore": False, "items": items
            })
        # B's first page is clipped, page 2 fails, then a failed-only retry
        # returns an exact 40-item terminal page. A is never retried.
        if keyword == "retry-warning":
            page = body.get("page", 1)
            if key == "a":
                return self.respond(200, {
                    "categories": [], "filters": {}, "total": 1,
                    "page": 1, "hasMore": False,
                    "items": [{"id": "a-stable", "name": "Healthy",
                               "remarks": None, "folder": False, "action": None}]
                })
            if key == "b" and count == 1 and page == 1:
                items = [{"id": f"old-{i}", "name": f"Old {i}",
                          "remarks": None, "folder": False, "action": None}
                         for i in range(41)]
                return self.respond(200, {
                    "categories": [], "filters": {}, "total": 41,
                    "page": 1, "hasMore": True, "items": items
                })
            if key == "b" and count == 2 and page == 2:
                return self.respond(503, {"error": "synthetic page-2 failure"})
            if key == "b" and count == 3 and page == 1:
                items = [{"id": f"new-{i}", "name": f"New {i}",
                          "remarks": None, "folder": False, "action": None}
                         for i in range(40)]
                return self.respond(200, {
                    "categories": [], "filters": {}, "total": 40,
                    "page": 1, "hasMore": False, "items": items
                })
            return self.respond(409, {"error": "unexpected retry page or provider"})
        if key == "b" and count == 1:
            return self.respond(503, {"error": "synthetic transient failure"})
        # Fail closed if SwiftUI re-queries a healthy site or retries using
        # an edited draft instead of the original submitted keyword.
        if (key == "a" and count > 1) or (key == "b" and count > 1 and keyword != "original"):
            return self.respond(409, {"error": "unexpected retry scope or keyword"})
        return self.respond(200, {
            "categories": [], "filters": {}, "total": 1,
            "page": 1, "hasMore": False,
            "items": [{"id": key + "-id", "name": ("A result" if key == "a" else "B result"),
                       "remarks": None, "folder": False, "action": None}]
        })

    def line_fallback_fixture(self, body):
        operation = self.path.rsplit("/", 1)[-1]
        item = {"id": "owned-fallback", "name": "Owned fallback title"}
        episode = {"name": "Owned E1", "playable": True}
        if operation == "load":
            return self.respond(200, {"content": "owned line-fallback-fixture", "url": "", "depots": [],
                "liveCount": 0, "warnings": [], "sites": [
                    {"key": "fallback", "name": "Owned fallback site", "type": 4,
                     "searchable": True, "hidden": False, "support": "http-spider", "changeable": True}]})
        if body.get("siteKey") != "fallback":
            return self.respond(400, {"error": "invalid fallback fixture site"})
        if operation == "home":
            return self.respond(200, {"categories": [], "total": 1, "page": 1, "hasMore": False, "items": [item]})
        if body.get("vodId") != item["id"]:
            return self.respond(400, {"error": "invalid fallback fixture title"})
        if operation == "detail":
            return self.respond(200, {"item": item, "description": None, "lines": [
                {"name": "Primary", "episodes": [episode]},
                {"name": "Ambiguous", "episodes": [episode, episode]},
                {"name": "Backup", "episodes": [{"name": "Owned E2", "playable": True}, episode]},
            ]})
        if operation == "play" and type(body.get("lineIndex")) is int and type(body.get("episodeIndex")) is int:
            line, index = body["lineIndex"], body["episodeIndex"]
            with _lock:
                _counts[f"line-{line}-episode-{index}"] += 1
            if (line, index) == (0, 0):
                return self.respond(504, {"error": "Owned resolver unavailable"})
            if (line, index) == (2, 1):
                return self.respond(200, {"url": "http://127.0.0.1:8765/fixture.mp4",
                    "name": episode["name"], "lineName": "Backup", "headers": {}, "subtitles": [], "danmaku": []})
        return self.respond(422, {"error": "Unexpected fallback line or episode"})

    def alternate_source_fixture(self, body):
        operation = self.path.rsplit("/", 1)[-1]
        key = body.get("siteKey")
        title = "Owned alternate title"
        same = {"id": "shared", "name": title}
        items = []
        if operation == "load":
            sites = [
                {"key": "primary", "name": "Owned primary site"},
                {"key": "backup", "name": "Owned backup site"},
                {"key": "disabled", "name": "Owned disabled site", "quickSearch": False},
            ]
            return self.respond(200, {"content": "owned alternate-source-fixture", "url": "", "depots": [],
                "liveCount": 0, "warnings": [], "sites": [
                    dict(site, type=4, searchable=True, hidden=False, support="http-spider") for site in sites]})
        if operation == "home" and key == "primary":
            items = [same]
        elif operation == "detail" and key in ("primary", "backup") and body.get("vodId") == "shared":
            return self.respond(200, {"item": same, "description": f"Owned detail {key}", "lines": []})
        elif operation == "search":
            with _lock:
                _queries.append({"siteKey": key, "query": body.get("query")})
            if key != "backup" or body.get("query") != title or body.get("page") != 1:
                return self.respond(409, {"error": "unexpected alternate search scope"})
            items = [same, {"id": "sequel", "name": title + " 2"}, {**same, "id": "folder", "folder": True}]
        else:
            return self.respond(404, {"error": "unexpected alternate fixture operation"})
        return self.respond(200, {"categories": [], "total": len(items), "page": 1, "hasMore": False, "items": items})

    def action_retry_fixture(self, body):
        action = "https://example.invalid/owned-action"
        if self.path.endswith("/home"):
            return self.respond(200, {
                "categories": [], "filters": {}, "page": 1, "total": 1,
                "hasMore": False, "items": [{"id": "owned", "name": "Owned login action",
                                            "action": action, "folder": False}]
            })
        if self.path.endswith("/action") and body.get("action") == action \
                and body.get("content") == "owned action-retry-fixture":
            with _lock:
                _counts["action-retry"] += 1
                attempt = _counts["action-retry"]
                authorized = bool(_counts["action-authorized"])
            if attempt == 1:
                return self.respond(200, {"msg": "Open the owned site", "web": "https://example.invalid/login"})
            if not authorized:
                return self.respond(503, {"error": "Provider not ready yet"})
            return self.respond(200, {"msg": "Provider confirmed operation"})
        return self.respond(400, {"error": "invalid owned action request"})

    def provider_skip_fixture(self, body):
        if body.get("siteKey") != "skip":
            return self.respond(400, {"error": "invalid fixture site"})
        item = {"id": "owned-skip", "name": "Owned skip movie", "remarks": None,
                "folder": False, "action": None}
        if self.path.endswith("/home"):
            return self.respond(200, {"categories": [], "filters": {}, "total": 1,
                                      "page": 1, "hasMore": False, "items": [item]})
        if body.get("vodId") != "owned-skip":
            return self.respond(400, {"error": "invalid fixture video"})
        if self.path.endswith("/detail"):
            return self.respond(200, {"item": item, "description": None, "lines": [
                {"name": "Owned", "episodes": [{"name": "带来源标记", "playable": True},
                                                 {"name": "无来源标记", "playable": True},
                                                 {"name": "下集也有来源标记", "playable": True}]}
            ]})
        index = body.get("episodeIndex", 0)
        if type(index) is not int or index not in (0, 1, 2):
            return self.respond(400, {"error": "invalid fixture episode"})
        qualities = [{"index": 0, "name": "SD"}, {"index": 1, "name": "HD"},
                     {"index": 2, "name": "Unavailable"}] if index == 0 else []
        quality = body.get("quality")
        if quality is not None and (not isinstance(quality, dict) or type(quality.get("index")) is not int
                                    or quality not in qualities or quality["index"] == 2 or body.get("lineIndex") != 0):
            return self.respond(422, {"error": "Quality unavailable"})
        selected = quality["index"] if quality else 0
        return self.respond(200, {
            "url": "http://127.0.0.1:8765/fixture.mp4" + ("?quality=1" if selected == 1 else ""),
            "qualities": qualities, "selectedQualityIndex": selected if qualities else None,
            "name": "Owned next episode" if index == 2 else "Owned episode",
            "lineName": "Owned", "headers": {}, "subtitles": [], "danmaku": [],
            "timeshift": None,
            "skipSegments": [{"type": "opening", "startMs": 0, "endMs": 85000}] if index in (0, 2) else []
        })

if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", 8769), Handler).serve_forever()
