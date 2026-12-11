package dev.tvnext.api
import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import kotlin.test.*
import org.springframework.web.server.ResponseStatusException
class LiveSubscriptionsTest {
    private val mapper=jacksonObjectMapper()
    private val transport=ProviderTransport()
    private val service=LiveSubscriptions(mapper,Subscriptions(mapper,transport),transport,PlaylistParser())
    @Test fun originalGenreTxtAndMultiUrls() {
        val result=service.load(LiveImportRequest("News,#genre#\nChannel,https://example.org/a#https://example.org/b\nOther,#genre#\nSecond,https://example.org/c|Referer=x"))
        assertEquals(3,result.total);assertEquals(listOf("News","News","Other"),result.channels.map { it.group })
        assertTrue(result.warnings.isNotEmpty())
    }
    @Test fun originalVlcAndInlineHeadersRemainAssociatedWithTheirChannel() {
        val result=service.load(LiveImportRequest("#EXTM3U\n#EXTINF:-1,One\n#EXTVLCOPT:http-user-agent=TV-Next\n#EXTVLCOPT:http-cookie=own-cookie\nhttps://example.org/a|Referer=https://example.org/\n#EXTINF:-1,Two\nhttps://example.org/b"))
        assertEquals("TV-Next",result.channels[0].headers["User-Agent"])
        assertEquals("own-cookie",result.channels[0].headers["Cookie"])
        assertEquals("https://example.org/",result.channels[0].headers["Referer"])
        assertTrue(result.channels[1].headers.isEmpty())
    }
    @Test fun utf8SignatureKeepsExtendedPlaylistRoutingReplayAndGrouping() {
        val input = "\uFEFF#EXTM3U catchup-source=\"?start={utc:0}\"\r\n" +
            "#EXTGRP:Sports\r\n#EXTINF:-1 tvg-id=\"stadium\",Stadium\r\nhttps://example.org/a\r\n" +
            "#EXTGRP:Unused\r\n#EXTINF:-1 group-title=\"News\",Local\r\nhttps://example.org/b\r\n" +
            "#EXTINF:-1,Neither\r\nhttps://example.org/c\r\n" +
            "#EXTINF:-1,Malformed\r\n\uFEFFhttps://example.org/not-a-url"
        val imported = service.load(LiveImportRequest(input))
        val parsed = PlaylistParser().parse(input)
        assertEquals(parsed.channels, imported.channels)
        assertEquals(listOf("Stadium", "Local", "Neither"), imported.channels.map { it.name })
        assertEquals(listOf("Sports", "News", "Uncategorized"), imported.channels.map { it.group })
        assertEquals("stadium", imported.channels.first().tvgId)
        assertTrue(imported.channels.all { it.catchup?.source == "?start={utc:0}" })
    }
    @Test fun retainsGuideAliasAndChannelTitleIndependentlyInNestedGroups() {
        val input = """[{"name":"News","channel":[{"name":"Mine","tvgId":"news.id","tvgName":"News HD","urls":["https://example.org/live"]}]}]"""
        val channel = service.load(LiveImportRequest(input)).channels.single()
        assertEquals("Mine", channel.name)
        assertEquals("news.id", channel.tvgId)
        assertEquals("News HD", channel.tvgName)
    }

    @Test fun originalNestedGroupJsonAndPlainM3u() {
        val content="""{"lives":[{"name":"IPTV","groups":[{"name":"News","channel":[{"name":"One","urls":["https://example.org/live","rtsp://example.org/live"]}]}]}]}"""
        val result=service.load(LiveImportRequest(content))
        assertEquals(1,result.total);assertTrue(result.warnings.isNotEmpty())
        assertEquals("One",service.load(LiveImportRequest("#EXTM3U\n#EXTINF:-1,One\nhttps://example.org/live")).channels.single().name)
        assertFailsWith<ResponseStatusException> { service.load(LiveImportRequest("x".repeat(1_048_577))) }
    }
}
