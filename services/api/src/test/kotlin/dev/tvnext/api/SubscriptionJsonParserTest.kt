package dev.tvnext.api

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.net.URI
import java.net.URLDecoder
import kotlin.test.*
import org.springframework.web.server.ResponseStatusException

class SubscriptionJsonParserTest {
    private val mapper = jacksonObjectMapper()
    private val prefix = "https://parser.example/resolve?fixed=1&url="
    private val page = "https://parser.example/item/one?a=1&b=x%2By"
    private val media = "https://cdn.example/movie.m3u8"
    private val fixture = """{"list":[{"vod_id":"v1","vod_name":"Owned","vod_play_from":"line","vod_play_url":"E1${'$'}opaque-id"}]}"""
    private class Transport(var detail: String) : ProviderTransport() {
        var player = "{}"
        var resolved = "{}"
        val parserCalls = mutableListOf<URI>()
        val deadlines = mutableListOf<Long>()
        var resolvePath: ((String) -> String)? = null
        override fun get(uri: URI, headers: Map<String, String>, form: String?): String =
            if (uri.rawQuery.orEmpty().contains("play=")) player else detail
        override fun getParserJson(uri: URI, deadline: Long): String {
            assertTrue(deadline > System.nanoTime())
            parserCalls.add(uri)
            deadlines.add(deadline)
            return resolvePath?.invoke(uri.path) ?: resolved
        }
    }

    private fun declarations(endpoint: String = prefix, type: Int = 1) =
        """[{"name":"owned","type":$type,"url":"$endpoint","ext":{"header":{"Cookie":"never-forward"}}}]"""

    @Test fun explicitlySelectedTypeFourUsesOnlyApprovedFlagMatchedJsonFallbacks() {
        val transport = Transport(fixture)
        val endpoints = listOf("https://parser.example/empty?url=", "https://parser.example/playable?url=",
            "https://parser.example/generic?url=", "https://else.example/foreign?url=")
        val allowlist = mapper.writeValueAsString(endpoints)
        fun service(enabled: Boolean) = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper), transport,
            XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, allowlist, allowFallback = enabled))
        val config = """{"sites":[{"key":"test","type":4,"api":"https://video.example/api"}],
            "parses":[{"name":"combined","type":4},{"name":"generic","type":1,"url":"${endpoints[2]}"},
              {"name":"unknown","type":1,"url":"https://parser.example/unapproved?url=","ext":{"flag":["source"]}},
              {"name":"other","type":1,"url":"${endpoints[3]}","ext":{"flag":["source"]}},
              {"name":"empty","type":1,"url":"${endpoints[0]}","ext":{"flag":["source"]}},
              {"name":"usable","type":1,"url":"${endpoints[1]}","ext":{"flag":["source"]}}]}"""
        val request = SiteRequest(content = config, siteKey = "test", vodId = "v1")
        transport.player = """{"url":"$page","playUrl":"parse:combined","parse":1,
            "flag":"source","header":{"Cookie":"not-forwarded"},"danmaku":"https://video.example/owned.xml"}"""
        transport.resolvePath = { path -> if (path == "/empty") "{}" else """{"url":"$media"}""" }
        assertEquals(422, assertFailsWith<ResponseStatusException> { service(false).play(request) }.statusCode.value())
        assertTrue(transport.parserCalls.isEmpty())
        val result = service(true).play(request)
        assertEquals(media, result.url)
        assertTrue(result.headers.isEmpty())
        assertEquals("https://video.example/owned.xml", result.danmaku.single().url)
        assertEquals(listOf("/empty", "/playable"), transport.parserCalls.map(URI::getPath))
        assertEquals(1, transport.deadlines.distinct().size)
        assertTrue(transport.parserCalls.all {
            URLDecoder.decode(it.rawQuery.removePrefix("url="), Charsets.UTF_8) == page
        })
        transport.parserCalls.clear()
        transport.player = transport.player.dropLast(1) + ""","drm":{}}"""
        assertEquals(422, assertFailsWith<ResponseStatusException> { service(true).play(request) }.statusCode.value())
        assertTrue(transport.parserCalls.isEmpty())
    }

    @Test fun defaultTypeFourRequiresBothOptInsAndDoesNotChooseADifferentDefault() {
        val transport = Transport(fixture)
        val second = "https://parser.example/fallback?url="
        val allowed = mapper.writeValueAsString(listOf(prefix, second))
        fun service(default: Boolean, fallback: Boolean) = SubscribedProvider(Subscriptions(mapper, transport), mapper,
            StaticFongMiProvider(mapper), transport, XmlVodAdapter(mapper),
            jsonParser = SubscriptionJsonParser(mapper, transport, allowed, allowDefault = default, allowFallback = fallback))
        val first = """{"name":"combined","type":4}"""
        val primary = """{"name":"primary","type":1,"url":"$prefix","ext":{"flag":["line"]}}"""
        val alternate = """{"name":"second","type":1,"url":"$second","ext":{"flag":["line"]}}"""
        fun request(defaultParser: String = first) = SiteRequest(
            content = """{"sites":[{"key":"test","type":4,"api":"https://video.example/api"}],
                "flags":["line"],"parses":[$defaultParser,$primary,$alternate]}""",
            siteKey = "test", vodId = "v1")
        transport.player = """{"url":"$page","jx":1}"""
        transport.resolvePath = { path ->
            if (path == "/resolve") throw ResponseStatusException(org.springframework.http.HttpStatus.BAD_GATEWAY, "fixture unavailable")
            """{"url":"$media"}"""
        }
        for ((default, fallback) in listOf(false to false, false to true, true to false)) {
            assertEquals(422, assertFailsWith<ResponseStatusException> { service(default, fallback).play(request()) }.statusCode.value())
        }
        assertEquals(422, assertFailsWith<ResponseStatusException> {
            service(true, true).play(request("""{"name":"unsupported","type":2}"""))
        }.statusCode.value())
        assertTrue(transport.parserCalls.isEmpty())

        assertEquals(media, service(true, true).play(request()).url)
        assertEquals(listOf("/resolve", "/fallback"), transport.parserCalls.map(URI::getPath))
        assertEquals(1, transport.deadlines.distinct().size)
        transport.parserCalls.clear()
        transport.player = """{"url":"$page","parse":1,"jx":0,"flag":"line"}"""
        assertEquals(media, service(true, true).play(request()).url)
        assertEquals(listOf("/resolve", "/fallback"), transport.parserCalls.map(URI::getPath))

        transport.parserCalls.clear()
        transport.player = """{"url":"$page","jx":1,"playUrl":"parse:second"}"""
        assertEquals(media, service(true, true).play(request()).url)
        assertEquals(listOf("/fallback"), transport.parserCalls.map(URI::getPath))
        transport.parserCalls.clear()
        transport.player = """{"url":"$page","flag":"line"}"""
        assertEquals(page, service(true, true).play(request()).url)
        assertTrue(transport.parserCalls.isEmpty())
    }

    @Test fun combinedJsonFallbackIsBoundedAndDoesNotFollowNestedSelectors() {
        val transport = Transport(fixture)
        val urls = (1..4).map { "https://parser.example/p$it?url=" }
        val selected = mapOf("name" to "combined", "type" to 4)
        val entries = listOf(selected) + urls.mapIndexed { i, url -> mapOf("name" to "try$i", "type" to 1, "url" to url) }
        val parses = mapper.valueToTree<com.fasterxml.jackson.databind.JsonNode>(entries)
        val resolver = SubscriptionJsonParser(mapper, transport, mapper.writeValueAsString(urls), allowFallback = true)
        fun resolve() = resolver.resolve("combined", parses, page, System.nanoTime() + 1_000_000_000L, "unmatched")
        assertEquals(502, assertFailsWith<ResponseStatusException> { resolve() }.statusCode.value())
        assertEquals(listOf("/p1", "/p2", "/p3"), transport.parserCalls.map(URI::getPath))

        transport.parserCalls.clear()
        transport.resolvePath = { """{"url":"$media","playUrl":"parse:try1","parse":1}""" }
        assertEquals(502, assertFailsWith<ResponseStatusException> { resolve() }.statusCode.value())
        assertEquals(listOf("/p1"), transport.parserCalls.map(URI::getPath))
        transport.parserCalls.clear()
        assertEquals(504, assertFailsWith<ResponseStatusException> {
            resolver.resolve("combined", parses, page, System.nanoTime() - 1, "unmatched")
        }.statusCode.value())
        assertTrue(transport.parserCalls.isEmpty())
    }

    @Test fun legacyXmlAndJsonSitesUseOnlyExplicitApprovedSiteSelectors() {
        val detail = fixture.replace("opaque-id", page)
        val xml = """<rss><list><video><id>v1</id><name>Owned</name><dl>
            <dd flag="line"><![CDATA[E1${'$'}$page]]></dd>
            </dl></video></list></rss>"""
        for (type in 0..2) {
            val transport = Transport(if (type == 0) xml else detail)
            val service = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper), transport,
                XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, """["$prefix"]""", true))
            fun request(selector: String?): SiteRequest {
                val field = selector?.let { ""","playUrl":$it""" }.orEmpty()
                return SiteRequest(content = """{"sites":[{"key":"test","type":$type,
                    "api":"https://video.example/api","header":{"Cookie":"site-private"}$field}],
                    "flags":["line"],"parses":${declarations()}}""", siteKey = "test", vodId = "v1")
            }

            assertTrue(service.detail(request(null)).lines.single().episodes.single().playable)
            val direct = service.play(request(null))
            assertEquals(page, direct.url)
            assertEquals(mapOf("Cookie" to "site-private"), direct.headers)
            assertTrue(transport.parserCalls.isEmpty())

            transport.resolved = """{"data":{"url":"$media"},"Cookie":"ignore-me"}"""
            for (selector in listOf("parse:owned", "json:$prefix")) {
                val parsed = service.play(request(mapper.writeValueAsString(selector)))
                assertEquals(media, parsed.url)
                assertEquals("E1", parsed.name)
                assertEquals("line", parsed.lineName)
                assertTrue(parsed.headers.isEmpty())
                assertTrue(parsed.qualities.isEmpty())
                assertEquals(page, URLDecoder.decode(transport.parserCalls.last().rawQuery.substringAfter("&url="), Charsets.UTF_8))
            }
            for (selector in listOf("parse:missing", "json:${prefix}changed", "https://parser.example/sniff?url=")) {
                assertEquals(422, assertFailsWith<ResponseStatusException> {
                    service.play(request(mapper.writeValueAsString(selector)))
                }.statusCode.value())
            }
            assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(request("{}")) }.statusCode.value())
            assertEquals(2, transport.parserCalls.size)

            val sameOriginDetail = transport.detail
            transport.detail = sameOriginDetail.replace(page, "https://other.example/item")
            assertEquals(422, assertFailsWith<ResponseStatusException> {
                service.play(request(mapper.writeValueAsString("json:$prefix")))
            }.statusCode.value())
            assertEquals(2, transport.parserCalls.size)
            transport.detail = sameOriginDetail

            transport.resolved = """{"url":"$media","jx":1}"""
            assertEquals(502, assertFailsWith<ResponseStatusException> { service.play(request(mapper.writeValueAsString("parse:owned"))) }.statusCode.value())
        }
    }

    @Test fun explicitApprovedParserHandlesTopLevelAndNestedResultsThroughPlayback() {
        val transport = Transport(fixture)
        val service = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper), transport,
            XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, """["$prefix"]"""))
        val config = """{"sites":[{"key":"test","type":4,"api":"https://video.example/api","header":{"Cookie":"site-private"}}],"parses":${declarations()}}"""
        val request = SiteRequest(content = config, siteKey = "test", vodId = "v1")
        transport.player = """{"url":"$page","playUrl":"parse:owned","parse":1,"header":{"Cookie":"play-private"},"danmaku":"https://video.example/comments.xml"}"""
        for (response in listOf("""{"url":"$media","Cookie":"not-a-media-header"}""", """{"data":{"url":"$media"}}""")) {
            transport.resolved = response
            val result = service.play(request)
            assertEquals(media, result.url)
            assertTrue(result.headers.isEmpty())
            assertEquals("https://video.example/comments.xml", result.danmaku.single().url)
        }
        assertEquals(2, transport.parserCalls.size)
        transport.parserCalls.forEach {
            val parts = it.rawQuery.split('&')
            assertEquals(2, parts.size)
            assertEquals("fixed=1", parts.first())
            assertEquals(page, URLDecoder.decode(parts.last().removePrefix("url="), Charsets.UTF_8))
            assertEquals("parser.example", it.host)
        }
        for (response in listOf("""{"url":"$page","playUrl":"json:${prefix}unapproved","parse":1}""",
            """{"url":"$page","playUrl":"parse:owned"}""", """{"url":"$page","playUrl":"parse:owned","parse":1,"drm":{}}""")) {
            transport.player = response
            assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(request) }.statusCode.value())
        }
        assertEquals(2, transport.parserCalls.size)
    }

    @Test fun approvedInlineSelectorWorksWithoutNamedParsersAndCannotWidenPolicy() {
        val transport = Transport(fixture)
        val service = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper), transport,
            XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, """["$prefix"]"""))
        val config = """{"sites":[{"key":"test","type":4,"api":"https://video.example/api","header":{"Cookie":"private"}}]}"""
        val request = SiteRequest(content = config, siteKey = "test", vodId = "v1")
        transport.player = """{"url":"$page","playUrl":"json:$prefix","jx":1,"header":{"Cookie":"private"}}"""
        transport.resolved = """{"data":{"url":"$media"}}"""
        val result = service.play(request)
        assertEquals(media, result.url)
        assertTrue(result.headers.isEmpty())
        assertEquals(page, URLDecoder.decode(transport.parserCalls.single().rawQuery.substringAfter("&url="), Charsets.UTF_8))

        val unsupported = listOf(
            """{"url":"$page","playUrl":"json:$prefix"}""",
            """{"url":"https://video.example/page","playUrl":"json:$prefix","parse":1}""",
            """{"url":"$page","playUrl":"json:${prefix}changed","parse":1}""",
            """{"url":"$page","playUrl":"json:$prefix","parse":1,"drm":{}}"""
        )
        for (response in unsupported) {
            transport.player = response
            assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(request) }.statusCode.value())
        }
        assertEquals(1, transport.parserCalls.size)

        transport.player = """{"url":"$page","playUrl":"json:$prefix","parse":1}"""
        transport.resolved = """{"data":{"url":"$media","jx":1}}"""
        assertEquals(502, assertFailsWith<ResponseStatusException> { service.play(request) }.statusCode.value())
        assertEquals(2, transport.parserCalls.size)
    }

    @Test fun defaultJxParserRequiresOptInAndPreservesExplicitSelection() {
        val transport = Transport(fixture)
        val second = "https://parser.example/another?url="
        val allowed = """["$prefix","$second"]"""
        val first = declarations().removeSurrounding("[", "]")
        val next = declarations(second).removeSurrounding("[", "]").replace("owned", "another")
        val config = """{"sites":[{"key":"test","type":4,"api":"https://video.example/api","header":{"Cookie":"site-private"}}],"parses":[$first,$next]}"""
        val request = SiteRequest(content = config, siteKey = "test", vodId = "v1")
        fun service(enabled: Boolean) = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper),
            transport, XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, allowed, enabled))

        transport.resolved = """{"url":"$media","header":{"Cookie":"parser-private"}}"""
        transport.player = """{"url":"$page","jx":1,"header":{"Cookie":"player-private"},"danmaku":"https://video.example/comments.xml"}"""
        assertEquals(422, assertFailsWith<ResponseStatusException> { service(false).play(request) }.statusCode.value())
        assertTrue(transport.parserCalls.isEmpty())
        val enabled = service(true)
        val playback = enabled.play(request)
        assertEquals(media, playback.url)
        assertTrue(playback.headers.isEmpty())
        assertEquals("https://video.example/comments.xml", playback.danmaku.single().url)
        assertEquals("/resolve", transport.parserCalls.single().path)

        transport.player = """{"url":"$page","jx":1,"playUrl":"parse:another"}"""
        assertEquals(media, enabled.play(request).url)
        assertEquals("/another", transport.parserCalls.last().path)
        transport.player = """{"url":"$page","jx":1,"playUrl":"json:$second"}"""
        assertEquals(media, enabled.play(request).url)
        assertEquals(listOf("/resolve","/another","/another"), transport.parserCalls.map(URI::getPath))
    }

    @Test fun defaultJxParserCannotSkipEntriesOrGuessFromMalformedResults() {
        val transport = Transport(fixture)
        val service = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper),
            transport, XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, """["$prefix"]""", true))
        fun request(parses: String) = SiteRequest(content =
            """{"sites":[{"key":"test","type":4,"api":"https://video.example/api"}],"parses":$parses}""",
            siteKey = "test", vodId = "v1")
        val approved = declarations().removeSurrounding("[", "]")
        transport.player = """{"url":"$page","jx":1,"playUrl":""}"""
        for (first in listOf(declarations(type = 0), declarations(type = 3), declarations(prefix + "unapproved"))) {
            val invalidFirst = request("[${first.removeSurrounding("[", "]")},$approved]")
            assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(invalidFirst) }.statusCode.value())
        }
        assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(request("[]")) }.statusCode.value())
        for (result in listOf("""{"url":"$page","parse":1}""", """{"url":"$page","jx":1,"playUrl":{}}""",
            """{"url":"$page","jx":1,"playUrl":"parse:unknown"}""", """{"url":"$page","jx":1,"drm":{}}""",
            """{"url":"https://another.example/video","jx":1}""")) {
            transport.player = result
            assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(request(declarations())) }.statusCode.value())
        }
        assertTrue(transport.parserCalls.isEmpty())
    }

    @Test fun subscriptionFlagUsesOnlyOptedInFirstParserForExplicitParseRequest() {
        val transport = Transport(fixture)
        val second = "https://parser.example/another?url="
        val allowed = """["$prefix","$second"]"""
        val first = declarations().removeSurrounding("[", "]")
        val next = declarations(second).removeSurrounding("[", "]").replace("owned", "another")
        fun request(flags: String, parses: String = "[$first,$next]") = SiteRequest(content =
            """{"sites":[{"key":"test","type":4,"api":"https://video.example/api"}],"flags":$flags,"parses":$parses}""",
            siteKey = "test", vodId = "v1")
        fun service(enabled: Boolean) = SubscribedProvider(Subscriptions(mapper, transport), mapper, StaticFongMiProvider(mapper),
            transport, XmlVodAdapter(mapper), jsonParser = SubscriptionJsonParser(mapper, transport, allowed, enabled))

        transport.resolved = """{"url":"$media"}"""
        transport.player = """{"url":"$page","parse":1,"header":{"Cookie":"not-forwarded"}}"""
        val enabled = service(true)
        val byLine = request("""["line"]""")
        assertEquals(422, assertFailsWith<ResponseStatusException> { service(false).play(byLine) }.statusCode.value())
        assertTrue(transport.parserCalls.isEmpty())
        val playback = enabled.play(byLine)
        assertEquals(media, playback.url)
        assertTrue(playback.headers.isEmpty())

        transport.player = """{"url":"$page","parse":1,"flag":"origin"}"""
        assertEquals(media, enabled.play(request("""["origin"]""")).url)
        assertEquals(422, assertFailsWith<ResponseStatusException> { enabled.play(byLine) }.statusCode.value())
        assertEquals(422, assertFailsWith<ResponseStatusException> { enabled.play(request("""{"origin":true}""")) }.statusCode.value())
        assertEquals(422, assertFailsWith<ResponseStatusException> {
            enabled.play(request("""["origin"]""", """[{"name":"bad","type":0,"url":"$second"},$first]"""))
        }.statusCode.value())

        for (bad in listOf("""{"url":"$page","parse":1,"flag":{}}""",
            """{"url":"$page","parse":1,"playUrl":{}}""", """{"url":"$page","parse":1,"jx":{}}""",
            """{"url":"$page","parse":1,"drm":{}}""", """{"url":"https://other.example/x","parse":1}""",
            """{"url":"$page","parse":1,"playUrl":"parse:missing"}""")) {
            transport.player = bad
            assertEquals(422, assertFailsWith<ResponseStatusException> { enabled.play(byLine) }.statusCode.value())
        }
        transport.player = """{"url":"$media","parse":0}"""
        assertEquals(media, enabled.play(byLine).url)
        assertEquals(listOf("/resolve","/resolve"), transport.parserCalls.map(URI::getPath))
    }

    @Test fun unapprovedAndAmbiguousParsersNeverIssueRequests() {
        val transport = Transport(fixture)
        val adapter = SubscriptionJsonParser(mapper, transport, """["$prefix"]""")
        val rejected = listOf(declarations(type = 0), declarations(type = 2), declarations(prefix + "extra"),
            "[${declarations().removeSurrounding("[", "]")},${declarations().removeSurrounding("[", "]")}]")
        rejected.forEach {
            assertEquals(422, assertFailsWith<ResponseStatusException> {
                adapter.resolve("owned", mapper.readTree(it), page, System.nanoTime() + 10_000_000_000L)
            }.statusCode.value())
        }
        val list = mapper.readTree(declarations())
        for (target in listOf("http://parser.example/v", "https://video.example/v", "https://video.example/v?signature=private")) {
            assertEquals(422, assertFailsWith<ResponseStatusException> {
                adapter.resolve("owned", list, target, System.nanoTime() + 10_000_000_000L)
            }.statusCode.value())
        }
        assertFailsWith<ResponseStatusException> { SubscriptionJsonParser(mapper, transport).resolve("owned", list, page, Long.MAX_VALUE) }
        assertTrue(transport.parserCalls.isEmpty())
    }

    @Test fun parserCannotChainOrReturnNonHttpAddresses() {
        val transport = Transport(fixture)
        val adapter = SubscriptionJsonParser(mapper, transport, """["$prefix"]""")
        val list = mapper.readTree(declarations())
        for (response in listOf("null", """{"url":"$media"}{}""", """{"url":"$media","parse":1}""",
            """{"data":{"url":"$media","playUrl":"parse:again"}}""", """{"url":"$media","drm":{}}""",
            """{"url":"file:///owned-fixture.mp4"}""", """{"url":{"value":"$media"}}""")) {
            transport.resolved = response
            assertFailsWith<ResponseStatusException> { adapter.resolve("owned", list, page, Long.MAX_VALUE) }
        }
        assertEquals(7, transport.parserCalls.size)
    }
}
