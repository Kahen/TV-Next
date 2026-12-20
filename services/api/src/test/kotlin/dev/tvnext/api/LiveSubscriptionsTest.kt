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
    @Test fun txtLiveGroupsAcceptBomAndMixedCaseWithoutSwallowingStreams() {
        val text = "\uFEFFNews, #GENRE#\r\n" +
            "News One,https://example.org/a#genre#https://example.org/b\r\n" +
            "#Comment,https://example.org/ignored\r\n" +
            "Other, #Genre#\r\nSecond,https://example.org/c"
        val result = service.load(LiveImportRequest(content = text))
        assertEquals(listOf("News", "News", "Other"), result.channels.map { it.group })
        assertEquals(listOf("News One", "News One", "Second"), result.channels.map { it.name })
        assertEquals(listOf("https://example.org/a", "https://example.org/b", "https://example.org/c"),
            result.channels.map { it.url })
    }

    @Test fun fetchedLiveDocumentRemovesBomBeforeDetectingGroupJson() {
        val fixtureTransport = object : ProviderTransport() {
            override fun get(uri: java.net.URI, headers: Map<String, String>, form: String?): String {
                assertEquals("https://example.org/live.json", uri.toString())
                return "\uFEFF" + """[{"name":"News","channel":[{"name":"Station","urls":["https://example.org/a"]}]}]"""
            }
        }
        val fixture = LiveSubscriptions(mapper, Subscriptions(mapper, fixtureTransport), fixtureTransport, PlaylistParser())
        val input = """{"lives":[{"name":"Fixture","url":"https://example.org/live.json"}]}"""
        val channel = fixture.load(LiveImportRequest(content = input)).channels.single()
        assertEquals(Channel("Station", "https://example.org/a", "News"), channel)
    }

    @Test fun originalVlcAndInlineHeadersRemainAssociatedWithTheirChannel() {
        val result=service.load(LiveImportRequest("#EXTM3U\n#EXTINF:-1,One\n#EXTVLCOPT:http-user-agent=TV-Next\n#EXTVLCOPT:http-cookie=own-cookie\nhttps://example.org/a|Referer=https://example.org/\n#EXTINF:-1,Two\nhttps://example.org/b"))
        assertEquals("TV-Next",result.channels[0].headers["User-Agent"])
        assertEquals("own-cookie",result.channels[0].headers["Cookie"])
        assertEquals("https://example.org/",result.channels[0].headers["Referer"])
        assertTrue(result.channels[1].headers.isEmpty())
    }
    @Test fun originalM3uAlternatesRetainMetadataButNeverEachOthersHeaders() {
        val playlist = """
            #EXTM3U
            #EXTINF:-1 group-title="News" tvg-id="station" tvg-chno="007.2" catchup-source="?start={utc:0}",News One
            #EXTVLCOPT:http-cookie=owned
            https://one.example/live
            #EXTVLCOPT:http-referrer=https://two.example/
            https://two.example/live
            #EXTINF:-1,New Channel
            https://three.example/live
            javascript:alert(1)
            https://bare.example/live
        """.trimIndent()
        val result = service.load(LiveImportRequest(playlist))
        assertEquals(4, result.total)
        val (primary, alternate, next, bare) = result.channels
        assertEquals(primary.copy(url = "https://two.example/live", headers = mapOf("Referer" to "https://two.example/")), alternate)
        assertEquals(mapOf("Cookie" to "owned"), primary.headers)
        assertEquals("News One", alternate.name)
        assertEquals("News", alternate.group)
        assertEquals("station", alternate.tvgId)
        assertEquals("007.2", alternate.channelNumber)
        assertEquals("?start={utc:0}", alternate.catchup?.source)
        assertEquals(Channel("New Channel", "https://three.example/live", "Uncategorized"), next)
        assertEquals(Channel("bare.example", "https://bare.example/live", "Uncategorized"), bare)
    }
    @Test fun originalBareHeaderOptionsAreConsumedPerStream() {
        val playlist = """
            #EXTM3U
            #EXTINF:-1 http-user-agent="Default Agent",News
            ua="Owned Player"
            referer="https://owned.example/watch?a=1&b=2"
            origin=https://owned.example
            https://owned.example/primary
            UA=Alternate Player
            https://owned.example/alternate
            origin=https://ignored.example
            javascript:alert(1)
            https://owned.example/independent
        """.trimIndent()
        val result = service.load(LiveImportRequest(playlist))
        assertTrue(result.warnings.any { it.contains("media request headers") })
        val channels = result.channels
        assertEquals(3, channels.size)
        assertEquals(mapOf("User-Agent" to "Owned Player", "Referer" to "https://owned.example/watch?a=1&b=2",
            "Origin" to "https://owned.example"), channels[0].headers)
        assertEquals(mapOf("User-Agent" to "Alternate Player"), channels[1].headers)
        assertTrue(channels[2].headers.isEmpty())
    }
    @Test fun bareHeaderOptionsStillGoThroughProviderHeaderValidation() {
        val playlist = "#EXTM3U\n#EXTINF:-1,News\nua=Invalid\u0000Value\nhttps://owned.example/live"
        assertFailsWith<ResponseStatusException> { service.load(LiveImportRequest(playlist)) }
    }
    @Test fun originalManifestOptionsOnlyMarkTheCorrespondingClearHlsLine() {
        val input = """
            #EXTM3U
            #EXTINF:-1,News
            #KODIPROP:inputstream.adaptive.manifest_type=hls
            https://owned.example/live
            https://owned.example/alternate
            #EXTINF:-1,Music
            format=application/vnd.apple.mpegurl
            https://owned.example/music
            #EXTINF:-1,DASH
            #KODIPROP:inputstream.adaptive.manifest_type=mpd
            https://owned.example/dash
            #EXTINF:-1,Protected
            #KODIPROP:inputstream.adaptive.manifest_type=hls
            #KODIPROP:inputstream.adaptive.license_type=widevine
            https://owned.example/protected
            #EXTINF:-1,Invalid
            format=hls
            javascript:alert(1)
            https://owned.example/fallback
        """.trimIndent()
        val channels = service.load(LiveImportRequest(input)).channels
        assertEquals(listOf(true, null, true, null, null, null), channels.map { it.hlsHint })
        assertEquals(listOf("News", "News", "Music", "DASH", "Protected", "owned.example"), channels.map { it.name })
        assertEquals("https://owned.example/live", channels.first().url)
    }
    @Test fun syncedLibraryKeepsOnlyTheLiteralTrueHlsHint() {
        val raw = mapper.readTree("""{"version":1,"channels":[
            {"name":"Valid","url":"https://owned.example/live","group":"News","hlsHint":true},
            {"name":"String","url":"https://owned.example/text","group":"News","hlsHint":"true"},
            {"name":"False","url":"https://owned.example/false","group":"News","hlsHint":false}
        ],"favorites":[],"recent":[],"positions":{}}""")
        val channels = LibrarySync(org.springframework.jdbc.core.JdbcTemplate(), mapper).normalize(raw).path("channels")
        assertTrue(channels[0].path("hlsHint").booleanValue())
        assertFalse(channels[1].has("hlsHint"))
        assertFalse(channels[2].has("hlsHint"))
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
    @Test fun declaredGuidePrecedenceAndNoFetchBeforeOptIn() {
        val calls = mutableListOf<String>()
        val playlist = "#EXTM3U url-tvg='https://example.org/fallback.xml' tvg-url=\"https://example.org/primary.xml.gz\"\n" +
            "#EXTINF:-1,News\nhttps://example.org/news.m3u8"
        val stub = object : ProviderTransport() {
            override fun get(uri: java.net.URI, headers: Map<String, String>, form: String?): String {
                calls += uri.toString()
                check(uri.toString() == "https://example.org/playlist.m3u")
                return playlist
            }
        }
        val parser = PlaylistParser()
        val live = LiveSubscriptions(mapper,Subscriptions(mapper,stub),stub,parser)
        assertEquals("https://example.org/primary.xml.gz", parser.parse(playlist).epgSuggestion)
        assertEquals("https://example.org/primary.xml.gz", live.load(LiveImportRequest(playlist)).epgSuggestion)
        assertTrue(calls.isEmpty())
        val config = """{"lives":[{"url":"https://example.org/playlist.m3u","epg":"https://example.org/explicit.xml"}]}"""
        assertEquals("https://example.org/explicit.xml", live.load(LiveImportRequest(config)).epgSuggestion)
        assertEquals(listOf("https://example.org/playlist.m3u"), calls)
        val fallback = playlist.replace(" tvg-url=\"https://example.org/primary.xml.gz\"", "")
        assertEquals("https://example.org/fallback.xml", parser.parse(fallback).epgSuggestion)
    }

    @Test fun originalLiveTimeZoneIsReturnedForTheSelectedSourceOnly() {
        val groups = listOf(mapOf("name" to "News", "channel" to listOf(
            mapOf("name" to "News", "urls" to listOf("https://example.org/news.m3u8")))))
        val options = listOf("Asia/Shanghai", "+09:00", "Mars/Olympus", 8, "", "x".repeat(65), null)
        val config = mapper.writeValueAsString(mapOf("lives" to options.map {
            mapOf("groups" to groups, "timeZone" to it)
        }))
        assertEquals(options.take(2) + List(5) { null }, options.indices.map { index ->
            val result = service.load(LiveImportRequest(config, liveIndex = index))
            assertEquals(1, result.total)
            assertNull(result.epgSuggestion)
            val body = mapper.valueToTree<com.fasterxml.jackson.databind.JsonNode>(result)
            assertEquals(index < 2, body.has("epgTimeZoneSuggestion"))
            result.epgTimeZoneSuggestion
        })
        assertNull(service.load(LiveImportRequest("News,https://example.org/news.m3u8")).epgTimeZoneSuggestion)
    }

    @Test fun acceptsBareGuideUrlsWithoutInterpretingEmbeddedAttributes() {
        val parser = PlaylistParser()
        val url = "https://example.org/guide.xml.gz?region=CN&fmt=xml"
        val tail = "\n#EXTINF:-1,News\nhttps://example.org/live"
        for (header in listOf(
            "tvg-url=$url",
            "url-tvg=$url",
            "url-tvg='https://example.org/fallback.xml' TVG-URL = $url",
            """description="label tvg-url='https://example.org/hidden.xml'" tvg-url=$url"""
        )) {
            assertEquals(url, parser.parse("#EXTM3U $header" + tail).epgSuggestion, header)
        }
        for (header in listOf(
            "tvg-url=$url tvg-url='https://example.org/other.xml'",
            """description="label tvg-url='https://example.org/hidden.xml'"""",
            """description="unclosed tvg-url=$url""",
            "tvg-url=${url},https://example.org/other.xml",
            "tvg-url=https://user:pass@example.org/guide.xml",
            "url-tvg=${url}#fragment",
            "tvg-url=../guide.xml"
        )) {
            val result = parser.parse("#EXTM3U $header" + tail)
            assertNull(result.epgSuggestion, header)
            assertEquals(1, result.total)
        }
    }

    @Test fun ignoresAmbiguousUnsafeAndChannelLevelGuideDeclarations() {
        val parser = PlaylistParser()
        listOf(
            "tvg-url='https://example.org/one.xml,https://example.org/two.xml'",
            "tvg-url='https://example.org/one.xml' tvg-url='https://example.org/two.xml'",
            "tvg-url='https://name:secret@example.org/private.xml'",
            "tvg-url='https://example.org/guide.xml#fragment'",
            "tvg-url='javascript:alert(1)'",
            "tvg-url='/relative.xml'", ""
        ).forEach { header ->
            val playlist = "#EXTM3U $header\n#EXTINF:-1 tvg-url='https://example.org/channel.xml',News\nhttps://example.org/live"
            val result = parser.parse(playlist)
            assertNull(result.epgSuggestion, header)
            assertEquals(1, result.total)
        }
    }

    @Test fun preservesOnlyDeclaredChannelNumbersInM3uAndGroups() {
        val playlist = """
            #EXTM3U
            #EXTINF:-1 tvg-chno='007.2',News
            https://example.org/a
            #EXTINF:-1,No number
            https://example.org/b
            #EXTINF:-1 tvg-chno='1234567',Malformed number
            https://example.org/c
        """.trimIndent()
        val imported = service.load(LiveImportRequest(playlist))
        assertEquals(listOf("007.2", null, null), imported.channels.map { it.channelNumber })
        assertEquals("News", imported.channels.first().name)
        val grouped = """[{"name":"Live","channel":[{"name":"News","number":12,"urls":["https://example.org/a"]},{"name":"Kids","number":"002","urls":["https://example.org/b"]}]}]"""
        assertEquals(listOf("12", "002"), service.load(LiveImportRequest(grouped)).channels.map { it.channelNumber })
    }

    @Test fun retainsGuideAliasAndChannelTitleIndependentlyInNestedGroups() {
        val input = """[{"name":"News","channel":[{"name":"Mine","tvgId":"news.id","tvgName":"News HD","urls":["https://example.org/live"]}]}]"""
        val channel = service.load(LiveImportRequest(input)).channels.single()
        assertEquals("Mine", channel.name)
        assertEquals("news.id", channel.tvgId)
        assertEquals("News HD", channel.tvgName)
    }

    @Test fun originalJsonChannelsUsePerChannelHeadersAndClearHlsFormat() {
        val input = """
            {"lives":[{"name":"Owned","ua":"default-agent","referer":"https://owned.example/default",
            "origin":"https://owned.example","groups":[{"name":"Live","channel":[
              {"name":"News","urls":["https://owned.example/live","https://owned.example/backup"],
               "ua":"news-agent","origin":"https://owned.example/channel","header":{"user-agent":"legacy",
               "referer":"https://owned.example/news"},"format":"application/x-mpegURL"},
              {"name":"Music","urls":["https://owned.example/music"],"format":"mpd"},
              {"name":"Protected","urls":["https://owned.example/protected"],"format":"hls","drm":{}}
            ]}]}]}
        """.trimIndent()
        val (primary, alternate, music, protected) = service.load(LiveImportRequest(input)).channels
        assertEquals(true, primary.hlsHint)
        assertEquals(primary.copy(url = alternate.url), alternate)
        assertEquals(mapOf("User-Agent" to "news-agent", "referer" to "https://owned.example/news",
            "Origin" to "https://owned.example/channel"), primary.headers)
        assertEquals(mapOf("User-Agent" to "default-agent", "Referer" to "https://owned.example/default",
            "Origin" to "https://owned.example"), music.headers)
        assertNull(music.hlsHint)
        assertNull(protected.hlsHint)
    }

    @Test fun channelHeaderDoesNotAffectTheExternalPlaylistFetch() {
        val requests = mutableListOf<Map<String, String>>()
        val stub = object : ProviderTransport() {
            override fun get(uri: java.net.URI, headers: Map<String, String>, form: String?): String {
                assertEquals("https://owned.example/channels.json", uri.toString())
                requests += headers
                return """[{"name":"Live","channel":[{"name":"News","ua":"media-agent","urls":["https://owned.example/live"]}]}]"""
            }
        }
        val live = LiveSubscriptions(mapper, Subscriptions(mapper, stub), stub, PlaylistParser())
        val input = """{"lives":[{"url":"https://owned.example/channels.json","ua":"fetch-agent"}]}"""
        assertEquals(mapOf("User-Agent" to "media-agent"), live.load(LiveImportRequest(input)).channels.single().headers)
        assertEquals(listOf(mapOf("User-Agent" to "fetch-agent")), requests)
    }

    @Test fun rejectsUnsafeJsonChannelHeadersBeforeReturningMedia() {
        val template = """[{"name":"Live","channel":[{"name":"Owned","urls":["https://owned.example/live"],%s}]}]"""
        for (field in listOf(""""ua":"unsafe\nvalue"""", """"header":{"Host":"other.example"}""",
            """"header":{"User-Agent":"one","user-agent":"two"}""")) {
            val error = assertFailsWith<ResponseStatusException> { service.load(LiveImportRequest(template.format(field))) }
            assertEquals(400, error.statusCode.value())
        }
    }
    @Test fun originalNestedGroupJsonAndPlainM3u() {
        val content="""{"lives":[{"name":"IPTV","groups":[{"name":"News","channel":[{"name":"One","urls":["https://example.org/live","rtsp://example.org/live"]}]}]}]}"""
        val result=service.load(LiveImportRequest(content))
        assertEquals(1,result.total);assertTrue(result.warnings.isNotEmpty())
        assertEquals("One",service.load(LiveImportRequest("#EXTM3U\n#EXTINF:-1,One\nhttps://example.org/live")).channels.single().name)
        assertFailsWith<ResponseStatusException> { service.load(LiveImportRequest("x".repeat(1_048_577))) }
    }
}
