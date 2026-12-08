package dev.tvnext.api

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.net.InetAddress
import java.net.ServerSocket
import java.net.URI
import java.net.URLDecoder
import org.springframework.http.HttpStatus
import org.springframework.web.server.ResponseStatusException
import kotlin.test.*

class DanmakuSearchTest {
    private class Fixture : ProviderTransport() {
        val requests = mutableListOf<Pair<URI, String?>>()
        var response = "[]"
        override fun requestWithoutRedirects(uri: URI, form: String?): String {
            requests += uri to form
            return response
        }
    }
    private val mapper = jacksonObjectMapper()

    @Test fun getUsesFixedEndpointAndEscapesNameAndEpisodeExactlyOnce() {
        val fixture = Fixture()
        val provider = DanmakuSearch(fixture, mapper, "https://provider.invalid/search?series={name}&part={episode}&client=tv")
        assertEquals(emptyList(), provider.search(DanmakuSearchRequest(" 甲 &/# ", "第 2 集")))
        val (url, body) = fixture.requests.single()
        assertEquals("https", url.scheme)
        assertEquals("provider.invalid", url.host)
        assertEquals("/search", url.path)
        assertEquals("series=%E7%94%B2%20%26%2F%23&part=%E7%AC%AC%202%20%E9%9B%86&client=tv", url.rawQuery)
        assertNull(body)
    }

    @Test fun postFormReturnsOnlyBoundedDistinctHttpChoicesInOrder() {
        val fixture = Fixture()
        fixture.response = """[
            {"name":"Lead","url":"https://assets.invalid/a.xml"},
            {"name":"Duplicate","url":"https://assets.invalid/a.xml"},
            {"name":"Callback","url":"spider://owned/comments"},
            {"name":"User info","url":"https://user:password@assets.invalid/b.xml"},
            {"url":"https://assets.invalid/b.json"}
        ]"""
        val provider = DanmakuSearch(fixture, mapper, "https://provider.invalid/search")
        assertEquals(
            listOf(DanmakuSearchMatch("Lead", "https://assets.invalid/a.xml"),
                DanmakuSearchMatch("弹幕源 5", "https://assets.invalid/b.json")),
            provider.search(DanmakuSearchRequest("A+B %20")),
        )
        val (uri, body) = fixture.requests.single()
        assertEquals("https://provider.invalid/search", uri.toString())
        assertEquals("name=A%2BB%20%2520&episode=", body)
        assertEquals("name=A+B %20&episode=", URLDecoder.decode(body, Charsets.UTF_8))
        fixture.response = (1..90).joinToString(",", "[", "]") { """{"url":"https://assets.invalid/$it.xml"}""" }
        assertEquals(50, provider.search(DanmakuSearchRequest("Owned")).size)
    }

    @Test fun disabledInvalidConfigAndBadKeywordsNeverMakeRequests() {
        val fixture = Fixture()
        val disabled = DanmakuSearch(fixture, mapper, "")
        assertEquals(HttpStatus.SERVICE_UNAVAILABLE, assertFailsWith<ResponseStatusException> {
            disabled.search(DanmakuSearchRequest("Owned"))
        }.statusCode)
        for (bad in listOf("https://{name}.invalid/api", "https://provider.invalid/{episode}", "https://provider.invalid/api?x={other}", "file:///tmp/search", "https://user@provider.invalid/")) {
            assertFailsWith<IllegalArgumentException> { DanmakuSearch(fixture, mapper, bad) }
        }
        val provider = DanmakuSearch(fixture, mapper, "https://provider.invalid/search")
        for (invalid in listOf(DanmakuSearchRequest(" "), DanmakuSearchRequest("a".repeat(161)), DanmakuSearchRequest("Owned", "a\nb"))) {
            assertEquals(HttpStatus.BAD_REQUEST, assertFailsWith<ResponseStatusException> { provider.search(invalid) }.statusCode)
        }
        assertTrue(fixture.requests.isEmpty())
    }

    @Test fun subscriptionCanSelectOnlyAnExactlyApprovedTemplateAndLoadingNeverSearches() {
        val transport = Fixture()
        val approved = "https://approved.invalid/find?title={name}&ep={episode}"
        val fallback = "https://default.invalid/search"
        val search = DanmakuSearch(transport, mapper, fallback, mapper.writeValueAsString(listOf(approved)))
        val subscriptions = Subscriptions(mapper, transport, danmakuSearch = search)
        fun load(declaration: Any) = subscriptions.load(SubscriptionRequest(
            content = mapper.writeValueAsString(mapOf("danmaku" to declaration)),
            url = "https://approved.invalid/subscription.json",
        ))
        val selected = load(approved)
        val id = assertNotNull(selected.danmakuProviderId)
        assertEquals(64, id.length)
        assertEquals(id, mapper.readTree(mapper.writeValueAsString(selected)).path("danmakuProviderId").asText())
        for (unapproved in listOf(approved + "&extra=1", "./find?title={name}&ep={episode}",
            "https://approved.invalid/other?title={name}", fallback, mapOf("url" to approved))) {
            val rejected = load(unapproved)
            assertNull(rejected.danmakuProviderId)
            assertFalse(mapper.readTree(mapper.writeValueAsString(rejected)).has("danmakuProviderId"))
        }
        assertTrue(transport.requests.isEmpty())
        search.search(DanmakuSearchRequest("Fixture", "02", id))
        search.search(DanmakuSearchRequest("Legacy"))
        assertEquals(listOf(
            URI("https://approved.invalid/find?title=Fixture&ep=02") to null,
            URI(fallback) to "name=Legacy&episode=",
        ), transport.requests)
        for (unknown in listOf("", "0".repeat(64), approved)) {
            assertEquals(HttpStatus.BAD_REQUEST, assertFailsWith<ResponseStatusException> {
                search.search(DanmakuSearchRequest("Do not send", providerId = unknown))
            }.statusCode)
        }
        assertEquals(2, transport.requests.size, "Invalid selections must not fall back or send a title")
    }

    @Test fun allowlistIsOptionalAndValidatesAllEntriesWithoutNetworkCalls() {
        val transport = Fixture()
        val allowed = "https://approved.invalid/search"
        val registry = mapper.writeValueAsString(listOf(allowed))
        val operator = DanmakuSearch(transport, mapper, "", registry)
        val id = assertNotNull(operator.approvedProviderId(allowed))
        assertEquals(HttpStatus.SERVICE_UNAVAILABLE, assertFailsWith<ResponseStatusException> {
            operator.search(DanmakuSearchRequest("No selection"))
        }.statusCode)
        assertEquals(emptyList(), operator.search(DanmakuSearchRequest("Explicit", providerId = id)))
        assertEquals(URI(allowed) to "name=Explicit&episode=", transport.requests.single())
        for (invalid in listOf("null", "{}", "[1]", "[] []", mapper.writeValueAsString(List(17) { allowed }),
            mapper.writeValueAsString(listOf("https://{name}.invalid/search")))) {
            assertFailsWith<IllegalArgumentException> { DanmakuSearch(transport, mapper, "", invalid) }
        }
        assertEquals(1, transport.requests.size)
    }

    @Test fun malformedOrOversizedResponseIsRejected() {
        val fixture = Fixture()
        val provider = DanmakuSearch(fixture, mapper, "https://provider.invalid/search")
        for (invalid in listOf("", "null", "{}", "[] {}", List(201) { "{}" }.joinToString(",", "[", "]"))) {
            fixture.response = invalid
            assertEquals(HttpStatus.BAD_GATEWAY, assertFailsWith<ResponseStatusException> {
                provider.search(DanmakuSearchRequest("Owned"))
            }.statusCode)
        }
    }

    @Test fun evenSameOriginRedirectNeverGetsTheSearchRequest() {
        val loopback = InetAddress.getLoopbackAddress()
        ServerSocket(0, 2, loopback).use { server ->
            server.soTimeout = 1500
            val requested = java.util.concurrent.CompletableFuture<String>()
            val transport = object : ProviderTransport() {
                override fun resolveAddress(uri: URI) = loopback
            }
            val worker = Thread.ofVirtual().start {
                try {
                    server.accept().use { socket ->
                        socket.soTimeout = 1500
                        val reader = socket.getInputStream().bufferedReader()
                        val requestLine = reader.readLine()
                        while (!reader.readLine().isNullOrEmpty()) {}
                        socket.getOutputStream().write(
                            ("HTTP/1.1 302 Found\r\nLocation: /same-origin-other-route\r\nContent-Length: 0\r\n\r\n").toByteArray()
                        )
                        requested.complete(requestLine)
                    }
                } catch (e: Exception) { requested.completeExceptionally(e) }
            }
            try {
                val provider = DanmakuSearch(transport, mapper, "http://provider.invalid:${server.localPort}/search?name={name}")
                assertEquals(HttpStatus.BAD_GATEWAY, assertFailsWith<ResponseStatusException> {
                    provider.search(DanmakuSearchRequest("Owned"))
                }.statusCode)
                assertEquals("GET /search?name=Owned HTTP/1.1", requested.get(3, java.util.concurrent.TimeUnit.SECONDS))
                // The transport would try to resolve another hop if redirects were enabled.
                assertFailsWith<java.net.SocketTimeoutException> { server.accept().use {} }
            } finally { worker.join(3000) }
        }
    }
}
