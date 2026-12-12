package dev.tvnext.api

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.nio.file.Files
import java.nio.file.Path
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertFalse
import kotlin.test.assertTrue
import org.springframework.web.server.ResponseStatusException

class ImportTest {
    @Test
    fun parsesM3uAndAttributes() {
        val content = """
            #EXTM3U
            #EXTINF:-1 tvg-id="one" group-title="News",Example
            https://example.org/live.m3u8
        """.trimIndent()
        val channel = PlaylistParser().parse(content).channels.single()
        assertEquals("Example", channel.name)
        assertEquals("News", channel.group)
        assertEquals("one", channel.tvgId)
    }

    @Test
    fun importsPlainLiveTextThroughTheExistingControllerWithoutPrivateRoutes() {
        val controller = ImportController(PlaylistParser(), ConfigInspector(jacksonObjectMapper()))
        val text = "\uFEFF" + listOf(
            "News,#genre#",
            "Current News,https://example.org/primary.m3u8?args=a,b#https://example.org/backup.m3u8",
            "Private,https://example.org/private|Referer=https://example.org",
            "Credentials,https://user:pass@example.org/secret",
            "Unsupported,rtsp://example.org/live",
            "Documentaries,#GENRE#",
            "Documentary,https://example.org/doc.mp4"
        ).joinToString("\r\n")
        val result = controller.parsePlaylist(TextImportRequest(text))
        assertEquals(listOf("Current News", "Current News", "Documentary"), result.channels.map { it.name })
        assertEquals(listOf("News", "News", "Documentaries"), result.channels.map { it.group })
        assertEquals("https://example.org/primary.m3u8?args=a,b", result.channels.first().url)
        assertTrue(result.channels.all { it.headers.isEmpty() })
        assertEquals(null, result.epgSuggestion)
    }

    @Test
    fun capsAlternativesAndKeepsM3uAndBareUrlImport() {
        val parser = PlaylistParser()
        val alternatives = (1..23).joinToString("#") { "https://example.org/$it" }
        val txt = parser.parseImport("News,#genre#\nChannel,$alternatives")
        assertEquals(20, txt.total)
        assertEquals("https://example.org/20", txt.channels.last().url)
        val url = "https://example.org/movie.mp4?reflect=https://example.org/a,b"
        assertEquals(url, parser.parseImport(url).channels.single().url)
        val m3u = "#EXTM3U\n#EXTINF:-1,Contains,comma\n$url"
        assertEquals(parser.parse(m3u), parser.parseImport(m3u))
        assertFailsWith<ResponseStatusException> { parser.parseImport("\n".repeat(20_000)) }
    }

    @Test
    fun titleTextCannotDeclareMediaHeadersOrCatchup() {
        val content = """
            #EXTM3U catchup-source='?start={utc:0}'
            #EXTINF:-1 http-user-agent="Owned Fixture",Today's programme, http-user-agent="Title only", catchup-source="?wrong=1"
            https://example.org/live.m3u8
        """.trimIndent()
        val channel = PlaylistParser().parse(content).channels.single()
        assertEquals("Owned Fixture", channel.headers["User-Agent"])
        assertEquals("?start={utc:0}", channel.catchup?.source)
        assertTrue(channel.name.startsWith("Today's programme, http-user-agent="))
    }

    @Test
    fun filtersUnsupportedAndUnsafeSchemes() {
        val content = "#EXTM3U\n#EXTINF:-1,Javascript\njavascript:alert(1)\n#EXTINF:-1,Embedded secrets\nhttps://user:pass@example.org/x.mp4"
        assertEquals(0, PlaylistParser().parse(content).total)
    }

    @Test
    fun rejectsOversizeContent() {
        assertFailsWith<ResponseStatusException> { PlaylistParser().parse("x".repeat(1_048_577)) }
    }

    @Test
    fun rejectsUnicodePayloadsOverUtf8ByteBudget() {
        val emojiPayload = "😀".repeat(300_000)
        assertTrue(emojiPayload.length <= PlaylistParser.MAX_CHARS)
        assertTrue(emojiPayload.toByteArray(Charsets.UTF_8).size > PlaylistParser.MAX_CHARS)
        assertFailsWith<ResponseStatusException> { PlaylistParser().parse(emojiPayload) }
        assertFailsWith<ResponseStatusException> {
            ConfigInspector(jacksonObjectMapper()).inspect("""{"sites":[],"note":"$emojiPayload"}""")
        }
    }

    @Test
    fun acceptsUtf8PayloadAtExactByteBoundary() {
        val prefix = "#EXTM3U\n"
        val content = prefix + "#".repeat(PlaylistParser.MAX_CHARS - prefix.toByteArray(Charsets.UTF_8).size)
        assertEquals(0, PlaylistParser().parse(content).total)
    }

    @Test
    fun sharedGoldenM3uMatchesNativeMetadataContract() {
        val fixtureRoot = Path.of("..", "..", "fixtures")
        val input = Files.readString(fixtureRoot.resolve("p1-m3u-golden.m3u"))
        val expected = jacksonObjectMapper().readValue(
            Files.readString(fixtureRoot.resolve("p1-m3u-golden.json")),
            Array<Channel>::class.java
        ).toList()
        assertEquals(expected, PlaylistParser().parse(input).channels)
    }

    @Test
    fun inspectNeverExecutesSpider() {
        val result = ConfigInspector(jacksonObjectMapper()).inspect("""{"spider":"./spider.jar","sites":[{"key":"demo","name":"Example","type":3}],"lives":[{}]}""")
        assertTrue(result.spiderDeclared)
        assertEquals("demo", result.sites.single().key)
        assertEquals(1, result.liveGroupCount)
        assertFalse(ConfigInspector(jacksonObjectMapper()).inspect("{}").spiderDeclared)
    }
}
