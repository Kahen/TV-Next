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
