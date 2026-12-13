package dev.tvnext.api

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.net.URI
import kotlin.test.*
import org.springframework.web.server.ResponseStatusException

class SubscriptionPlaybackQualityTest {
    private val mapper = jacksonObjectMapper()
    private val first = "https://media.example/low.m3u8"
    private val second = "https://media.example/high.m3u8"
    private val fixture = """{"list":[{"vod_id":"v1","vod_name":"Owned","vod_play_from":"line","vod_play_url":"E1${'$'}owned-id"}]}"""
    private val config = """{"sites":[{"key":"owned","type":4,"api":"https://fixture.example/api"}]}"""
    private val request = SiteRequest(content = config, siteKey = "owned", vodId = "v1")

    private inner class Transport : ProviderTransport() {
        var player = "{}"
        var calls = 0
        override fun get(uri: URI, headers: Map<String, String>, form: String?): String {
            assertEquals("fixture.example", uri.host)
            calls++
            return if (uri.rawQuery.orEmpty().contains("play=")) player else fixture
        }
    }

    @Test fun exposesOnlyRecognizedHlsHintsForDirectProviderMedia() {
        val t = Transport()
        val service = SubscribedProvider(Subscriptions(mapper, t), mapper, StaticFongMiProvider(mapper), t, XmlVodAdapter(mapper))
        val extensionless = "https://media.example/manifest?variant=owned"
        for (format in listOf("application/vnd.apple.mpegurl", " Application/X-MpegURL ", "audio/mpegurl", "audio/x-mpegurl")) {
            t.player = mapper.writeValueAsString(mapOf("url" to extensionless, "format" to format))
            val result = service.play(request)
            assertEquals(extensionless, result.url)
            assertEquals(true, result.hlsHint)
        }
        for (raw in listOf("null", "{}", "true", "\"text/html\"", "\"video/mp4\"", "\"application/dash+xml\"")) {
            t.player = """{"url":"$extensionless","format":$raw}"""
            assertEquals(null, service.play(request).hlsHint)
        }
        t.player = """{"url":"$extensionless","format":"application/vnd.apple.mpegurl","drm":{}}"""
        assertEquals(null, service.play(request).hlsHint)
    }

    @Test fun handlesBothOriginalNamedQualityFormatsAndNeverReturnsOtherAddresses() {
        val t = Transport()
        val service = SubscribedProvider(Subscriptions(mapper, t), mapper, StaticFongMiProvider(mapper), t, XmlVodAdapter(mapper))
        for ((url, defaultIndex) in listOf(
            """["SD","$first","HD","$second","odd trailing label"]""" to 0,
            """{"position":1,"values":[{"n":"SD","v":"$first"},{"n":"HD","v":"$second"}]}""" to 1
        )) {
            t.player = """{"url":$url,"danmaku":"https://media.example/comments.xml"}"""
            val shown = service.play(request)
            assertEquals(defaultIndex, shown.selectedQualityIndex)
            assertEquals(if (defaultIndex == 0) first else second, shown.url)
            assertEquals(listOf(PlaybackQuality(0,"SD"), PlaybackQuality(1,"HD")), shown.qualities)
            val choice = service.play(request.copy(quality = PlaybackQuality(1,"HD")))
            assertEquals(second, choice.url)
            assertEquals(1, choice.selectedQualityIndex)
            assertEquals("https://media.example/comments.xml", choice.danmaku.single().url)
            assertFalse(mapper.writeValueAsString(choice).contains(first))
        }
        assertEquals(8, t.calls)
    }

    @Test fun refusesStaleInvalidProtectedAndParserChoicesWithoutChangingDefaultPlayback() {
        val t = Transport()
        val service = SubscribedProvider(Subscriptions(mapper, t), mapper, StaticFongMiProvider(mapper), t, XmlVodAdapter(mapper))
        val quality = request.copy(quality = PlaybackQuality(1,"HD"))
        val rows = """["SD","$first","HD","$second"]"""
        for (player in listOf(
            """{"url":["HD","$second","SD","$first"]}""",
            """{"url":["SD","$first","HD","file:///private"]}""",
            """{"url":["SD","$first","HD","$second","HD","https://media.example/other"]}""",
            """{"url":$rows,"drm":{}}""",
            """{"url":$rows,"parse":1,"playUrl":"parse:owned"}""",
            """{"url":"$first"}"""
        )) {
            t.player = player
            assertEquals(422, assertFailsWith<ResponseStatusException> { service.play(quality) }.statusCode.value())
        }
        t.player = """{"url":["SD","$first","HD","file:///private"]}"""
        assertEquals(first, service.play(request).url)
        assertTrue(service.play(request).qualities.isEmpty())
        val beforeBadRequest = t.calls
        assertEquals(400, assertFailsWith<ResponseStatusException> {
            service.play(quality.copy(quality = PlaybackQuality(32,"HD")))
        }.statusCode.value())
        assertEquals(beforeBadRequest, t.calls)
    }
}
