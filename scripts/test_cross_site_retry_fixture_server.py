"""Regression tests for the owned iOS cross-site search fixture."""
import json
from http.client import HTTPConnection
import threading
import unittest
from http.server import ThreadingHTTPServer
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from cross_site_retry_fixture_server import Handler


class CrossSiteRetryFixtureTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        cls.base = f"http://127.0.0.1:{cls.server.server_port}"
        cls.thread = threading.Thread(target=cls.server.serve_forever, daemon=True)
        cls.thread.start()

    @classmethod
    def tearDownClass(cls):
        cls.server.shutdown()
        cls.server.server_close()
        cls.thread.join(timeout=3)

    def get(self, path):
        with urlopen(self.base + path, timeout=3) as response:
            return json.load(response)

    def post(self, path, body):
        request = Request(self.base + path, data=json.dumps(body).encode(),
                          headers={"Content-Type": "application/json"})
        with urlopen(request, timeout=3) as response:
            return json.load(response)

    def test_success_failure_retry_and_original_query(self):
        self.get("/fixture/reset")
        document = self.post("/api/v1/subscriptions/load", {"content": "fixture", "url": ""})
        self.assertEqual([site["key"] for site in document["sites"]], ["b", "a", "b"])
        self.assertTrue(document["sites"][0]["hidden"])
        self.assertEqual(document["sites"][0]["name"], "Hidden Spoof")
        self.assertEqual([site["name"] for site in document["sites"] if not site["hidden"]],
                         ["Mirror", "Mirror"])
        a = self.post("/api/v1/subscriptions/search", {"siteKey": "a", "query": "original"})
        self.assertEqual(a["items"][0]["id"], "a-id")
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/search", {"siteKey": "b", "query": "original"})
        self.assertEqual(error.exception.code, 503)
        b = self.post("/api/v1/subscriptions/search", {"siteKey": "b", "query": "original"})
        self.assertEqual(b["items"][0]["id"], "b-id")
        state = self.get("/fixture/state")
        self.assertEqual(state["counts"], {"a": 1, "b": 2})
        self.assertEqual({q["query"] for q in state["queries"]}, {"original"})

    def test_line_fallback_fixture_rejects_primary_and_serves_matching_backup(self):
        self.get("/fixture/reset")
        cfg = self.post("/api/v1/subscriptions/load", {"content": "line-fallback-fixture"})
        params = {"content": cfg["content"], "siteKey": "fallback", "vodId": "owned-fallback"}
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/play", dict(params, lineIndex=0, episodeIndex=0))
        self.assertEqual(error.exception.code, 504)
        playback = self.post("/api/v1/subscriptions/play", dict(params, lineIndex=2, episodeIndex=1))
        self.assertEqual(playback["lineName"], "Backup")
        self.assertEqual(self.get("/fixture/state")["counts"], {"line-0-episode-0": 1, "line-2-episode-1": 1})

    def test_alternate_source_fixture_uses_one_exact_title_and_only_the_backup(self):
        self.get("/fixture/reset")
        cfg = self.post("/api/v1/subscriptions/load", {"content": "alternate-source-fixture"})
        request = {"content": cfg["content"], "page": 1, "query": "Owned alternate title"}
        lookup = self.post("/api/v1/subscriptions/search", dict(request, siteKey="backup"))
        self.assertEqual([item["id"] for item in lookup["items"]], ["shared", "sequel", "folder"])
        self.assertFalse(cfg["sites"][2]["quickSearch"])
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/search", dict(request, siteKey="disabled"))
        self.assertEqual(error.exception.code, 409)

    def test_successful_empty_search_is_not_a_transport_failure(self):
        self.get("/fixture/reset")
        for key in ("a", "b"):
            result = self.post("/api/v1/subscriptions/search",
                               {"siteKey": key, "query": "no-results"})
            self.assertEqual(result["items"], [])
            self.assertEqual(result["total"], 0)
            self.assertFalse(result["hasMore"])
        state = self.get("/fixture/state")
        self.assertEqual(state["counts"], {"a": 1, "b": 1})

    def test_oversized_terminal_page_is_not_a_pagination_request(self):
        self.get("/fixture/reset")
        first = self.post("/api/v1/subscriptions/search",
                          {"siteKey": "a", "query": "oversized-page"})
        second = self.post("/api/v1/subscriptions/search",
                           {"siteKey": "b", "query": "oversized-page"})
        self.assertEqual(len(first["items"]), 41)
        self.assertEqual([item["id"] for item in first["items"]],
                         [f"a-{index}" for index in range(41)])
        self.assertFalse(first["hasMore"])
        self.assertEqual(second["items"], [])
        self.assertFalse(second["hasMore"])
        self.assertEqual(self.get("/fixture/state")["counts"], {"a": 1, "b": 1})

    def test_retry_warning_fixture_replaces_clipped_partial_page(self):
        self.get("/fixture/reset")
        a = self.post("/api/v1/subscriptions/search",
                      {"siteKey": "a", "query": "retry-warning", "page": 1})
        self.assertEqual(a["items"][0]["id"], "a-stable")
        partial = self.post("/api/v1/subscriptions/search",
                            {"siteKey": "b", "query": "retry-warning", "page": 1})
        self.assertEqual(len(partial["items"]), 41)
        self.assertTrue(partial["hasMore"])
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/search",
                      {"siteKey": "b", "query": "retry-warning", "page": 2})
        self.assertEqual(error.exception.code, 503)
        recovered = self.post("/api/v1/subscriptions/search",
                              {"siteKey": "b", "query": "retry-warning", "page": 1})
        self.assertEqual(len(recovered["items"]), 40)
        self.assertFalse(recovered["hasMore"])
        self.assertEqual(recovered["items"][0]["id"], "new-0")
        self.assertEqual(self.get("/fixture/state")["counts"], {"a": 1, "b": 3})

    def test_reject_unknown_site(self):
        self.get("/fixture/reset")
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/search", {"siteKey": "other", "query": "x"})
        self.assertEqual(error.exception.code, 400)

    def test_action_requires_independent_provider_authorization(self):
        self.get("/fixture/reset")
        document = self.post("/api/v1/subscriptions/load", {"content": "action-retry-fixture"})
        identity = {"siteKey": document["sites"][0]["key"], "content": document["content"]}
        home = self.post("/api/v1/subscriptions/home", identity)
        action = home["items"][0]["action"]
        route = "/api/v1/subscriptions/action"
        with self.assertRaises(HTTPError) as invalid:
            self.post(route, dict(identity, action="https://example.invalid/wrong"))
        self.assertEqual(invalid.exception.code, 400)
        payload = dict(identity, action=action)
        self.assertEqual(self.post(route, payload)["web"], "https://example.invalid/login")
        with self.assertRaises(HTTPError) as blocked:
            self.post(route, payload)
        self.assertEqual(blocked.exception.code, 503)
        self.get("/fixture/authorize-action")
        self.assertEqual(self.post(route, payload), {"msg": "Provider confirmed operation"})
        self.assertEqual(self.get("/fixture/state")["counts"]["action-retry"], 3)

    def test_provider_skip_subscription_detail_and_ephemeral_episode_metadata(self):
        document = self.post("/api/v1/subscriptions/load", {"content": "provider-skip-fixture"})
        self.assertEqual(document["sites"][0]["key"], "skip")
        request = {"siteKey": "skip", "vodId": "owned-skip"}
        page = self.post("/api/v1/subscriptions/home", request)
        self.assertEqual(page["items"][0]["id"], "owned-skip")
        detail = self.post("/api/v1/subscriptions/detail", request)
        self.assertEqual([episode["name"] for episode in detail["lines"][0]["episodes"]],
                         ["带来源标记", "无来源标记", "下集也有来源标记"])
        first = self.post("/api/v1/subscriptions/play", request)
        self.assertEqual(first["skipSegments"], [{"type": "opening", "startMs": 0, "endMs": 85000}])
        self.assertEqual(first["selectedQualityIndex"], 0)
        request.update(lineIndex=0)
        hd = self.post("/api/v1/subscriptions/play", dict(request, quality={"index": 1, "name": "HD"}))
        self.assertEqual(hd["selectedQualityIndex"], 1)
        self.assertTrue(hd["url"].endswith("?quality=1"))
        with self.assertRaises(HTTPError) as unavailable:
            self.post("/api/v1/subscriptions/play", dict(request, quality={"index": 2, "name": "Unavailable"}))
        self.assertEqual(unavailable.exception.code, 422)
        second = self.post("/api/v1/subscriptions/play", dict(request, episodeIndex=1))
        self.assertEqual(second["skipSegments"], [])
        self.assertEqual(first["url"], second["url"], "Same URL must not preserve previous episode hints")
        third = self.post("/api/v1/subscriptions/play", dict(request, episodeIndex=2))
        self.assertEqual(first["url"], third["url"])
        self.assertEqual(first["skipSegments"], third["skipSegments"])
        self.assertNotEqual(first["name"], third["name"])
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/play", dict(request, episodeIndex=3))
        self.assertEqual(error.exception.code, 400)
        with self.assertRaises(HTTPError) as error:
            self.post("/api/v1/subscriptions/play", dict(request, episodeIndex=True))
        self.assertEqual(error.exception.code, 400)

    def test_reject_oversized_before_reading_body(self):
        # Send headers only: the fixture rejects Content-Length before reading
        # bytes. Sending a body with urllib races the early response against
        # socket teardown with unread bytes (ECONNRESET on macOS).
        self.get("/fixture/reset")
        connection = HTTPConnection("127.0.0.1", self.server.server_port, timeout=3)
        try:
            connection.putrequest("POST", "/api/v1/subscriptions/search")
            connection.putheader("Content-Type", "application/json")
            connection.putheader("Content-Length", "70000")
            connection.endheaders()
            response = connection.getresponse()
            self.assertEqual(response.status, 413)
            self.assertEqual(json.loads(response.read()), {"error": "fixture request too large"})
        finally:
            connection.close()
        self.assertEqual(self.get("/fixture/state"), {"counts": {}, "queries": []})
        self.assertEqual(self.get("/health"), {"ok": True})


if __name__ == "__main__":
    unittest.main()
