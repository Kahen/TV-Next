package dev.tvnext.api

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import java.net.URI
import java.nio.file.Files
import java.nio.file.Path
import kotlin.test.*
import org.springframework.web.server.ResponseStatusException

class LiveReplayTest {
    private val mapper = jacksonObjectMapper()
    private val golden = mapper.readTree(Files.readString(Path.of("../../fixtures/fongmi-live-replay-golden.json")))
    private val now = golden.path("now").asLong()
    private val time = golden.path("time").asLong()
    private val stop = golden.path("stop").asLong()
    private val shift = mapper.treeToValue(golden.path("timeshift"), LiveTimeshift::class.java)
    private val catchup = mapper.treeToValue(golden.path("catchup"), LiveCatchup::class.java)
    private val live = golden.path("liveUrl").asText()
    private class Transport(var body: String = """{"url":"https://example.org/replay.m3u8","header":{"Cookie":"replay-only"}}""") : ProviderTransport() {
        var called: URI? = null
        var suppliedHeaders: Map<String,String>? = null
        override fun get(uri: URI, headers: Map<String,String>, form: String?): String { called=uri;suppliedHeaders=headers;return body }
    }

    @Test fun originalMillisecondWindowAndZeroLiveSentinel() {
        assertEquals(golden.path("expectedEndpoint").asText(), LiveReplay.timeshiftUrl(shift,time,now))
        assertEquals(golden.path("liveEndpoint").asText(), LiveReplay.timeshiftUrl(shift,0,now))
        assertEquals("https://example.org/?t=$time&again=$time",LiveReplay.timeshiftUrl(shift.copy(url="https://example.org/?t={time}&again=%7bTIME%7d"),time,now))
        listOf(-1L,time-1,now+1,Long.MAX_VALUE).forEach { assertFailsWith<ResponseStatusException> { LiveReplay.timeshiftUrl(shift,it,now) } }
        listOf(shift.copy(start=0),shift.copy(start=now),shift.copy(window=-1),shift.copy(url="https://example.org/no-token"),shift.copy(url="file:///{time}"))
            .forEach { assertFailsWith<ResponseStatusException> { LiveReplay.timeshiftUrl(it,time,now) } }
    }
    @Test fun fetchesResultInsteadOfTreatingRpcAsVideoAndDoesNotInheritStreamSecrets() {
        val transport=Transport()
        val result=LiveReplay(mapper,transport).resolve(LiveReplayRequest(Channel("Live",live,"Live",headers=mapOf("Cookie" to "live-only"),timeshift=shift),time),now)
        assertEquals(golden.path("expectedEndpoint").asText(),transport.called.toString())
        assertTrue(transport.suppliedHeaders!!.isEmpty())
        assertEquals("https://example.org/replay.m3u8",result.media.url)
        assertEquals(mapOf("Cookie" to "replay-only"),result.media.headers)
        assertTrue(result.hls)
    }
    @Test fun timeshiftSelectsTheOriginalFongMiUrlVariantWithoutTryingOtherUrls() {
        val channel = Channel("Live", live, "Live", headers=mapOf("Cookie" to "live-only"), timeshift=shift)
        val transport = Transport()
        val replay = LiveReplay(mapper, transport)
        val cases = listOf(
            """["first","https://example.org/first.m3u8","second","https://example.org/second.mp4"]""" to "first.m3u8",
            """{"values":[{"n":"one","v":"https://example.org/first.m3u8"},{"n":"two","v":"https://example.org/second.mp4"}],"position":1}""" to "second.mp4",
            """{"values":[{"v":"https://example.org/first.m3u8"}]}""" to "first.m3u8"
        )
        for ((value, selected) in cases) {
            transport.body = """{"url":$value,"header":{"Cookie":"replay-only"}}"""
            // Use the new response forms for both a seek and the return-to-live sentinel.
            for (whenToPlay in listOf(time, 0L)) {
                val result = replay.resolve(LiveReplayRequest(channel, whenToPlay), now)
                assertEquals("https://example.org/$selected", result.media.url)
                assertEquals(mapOf("Cookie" to "replay-only"), result.media.headers)
                assertTrue(transport.suppliedHeaders?.isEmpty() == true)
                assertEquals(LiveReplay.timeshiftUrl(shift,whenToPlay,now), transport.called.toString())
            }
        }
    }

    @Test fun timeshiftUsesAnExplicitHlsFormatForAnExtensionlessResult() {
        val url = "https://example.org/variant?signature=a%2Bb"
        val channel = Channel("Live", "https://example.org/live.m3u8", "Live", timeshift = shift)
        val transport = Transport()
        val resolver = LiveReplay(mapper, transport)
        for (position in listOf(time, 0L)) {
            for ((format, hls) in listOf(
                "\"application/vnd.apple.mpegurl\"" to true,
                "\" Audio/X-MpegURL \"" to true,
                "\"video/mp4\"" to false, "null" to false, "{}" to false
            )) {
                transport.body = """{"url":"$url","format":$format}"""
                val result = resolver.resolve(LiveReplayRequest(channel, position), now)
                assertEquals(url, result.media.url)
                assertEquals(hls, result.hls)
                assertTrue(transport.suppliedHeaders?.isEmpty() == true)
            }
        }
        transport.body = """{"url":"$url","format":"application/vnd.apple.mpegurl","playUrl":"parse:owned"}"""
        assertFailsWith<ResponseStatusException> { resolver.resolve(LiveReplayRequest(channel, time), now) }
    }

    @Test fun timeshiftDoesNotFallbackFromInvalidOrUnplayableVariants() {
        val transport = Transport()
        val replay = LiveReplay(mapper, transport)
        val request = LiveReplayRequest(Channel("Live",live,"Live",timeshift=shift),time)
        val valid = """{"v":"https://example.org/ok.m3u8"}"""
        val invalid = listOf(
            """["first","file:///secret","backup","https://example.org/ok.m3u8"]""",
            """["first","https://example.org/ok.m3u8","unpaired"]""",
            """["first",{}]""",
            """{"values":[{"v":"https://user:pass@example.org/blocked"},$valid]}""",
            """{"values":[$valid],"position":-1}""",
            """{"values":[$valid],"position":1}""",
            """{"values":[$valid],"position":2147483648}""",
            """{"values":[$valid],"position":"0"}""",
            """{"values":[{"v":42},$valid]}""",
            List(33) { valid }.joinToString(",", """{"values":[""", "]}")
        )
        for (value in invalid) {
            transport.body = """{"url":$value}"""
            assertFailsWith<ResponseStatusException> { replay.resolve(request,now) }
        }
        transport.body = """{"parse":1,"url":{"values":[$valid]}}"""
        assertFailsWith<ResponseStatusException> { replay.resolve(request,now) }
    }

    @Test fun rejectsFailedWebviewDrmAndMalformedTimeshiftResults() {
        listOf("null", "[]", "{}", "{", """{"url":"file:///secret"}""", """{"url":"https://example.org/a","parse":1}""",
            """{"url":"https://example.org/a","jx":1}""", """{"url":"https://example.org/a","msg":"provider secret"}""",
            """{"url":"https://example.org/a","drm":{}}""", """{"url":"https://example.org/a","header":[]}""", """{"url":"https://example.org/a","header":{"Cookie":{}}}""")
            .forEach { body -> assertFailsWith<ResponseStatusException> { LiveReplay(mapper,Transport(body)).resolve(LiveReplayRequest(Channel("Live",live,"Live",timeshift=shift),time),now) } }
    }
    @Test fun goingLiveUsesPlaylistHlsHintButCatchupDoesNotInheritIt() {
        val service = LiveReplay(mapper, ProviderTransport())
        val channel = Channel("Owned", "https://example.org/live", "Live", hlsHint = true,
            catchup = LiveCatchup(type = "default", days = "7", source = "https://example.org/archive.mp4?t={utc:0}"))
        assertTrue(service.resolve(LiveReplayRequest(channel), now).hls)
        assertFalse(service.resolve(LiveReplayRequest(channel, time, stop), now).hls)
    }

    @Test fun catchupUsesOriginalAppendReplacementAndExplicitTimezone() {
        assertEquals(golden.path("expectedHongKong").asText(),LiveReplay.catchupUrl(live,catchup,time,stop,"Asia/Hong_Kong",now))
        assertEquals(golden.path("expectedUTC").asText(),LiveReplay.catchupUrl(live,catchup.copy(source=catchup.source.replace("yyyyMMddHHmmss}","yyyyMMddHHmmss|UTC}")),time,stop,"Asia/Hong_Kong",now))
        val c=LiveCatchup(type="default",source="https://example.org/replay?b={utc:0}&e={utcend:0}")
        assertEquals("https://example.org/replay?b=${time/1000}&e=${stop/1000}",LiveReplay.catchupUrl(live,c,time,stop,"UTC",now))
    }
    @Test fun supportsOriginalNamedBeginEndMarkersAndBlankAppendMode() {
        val c = LiveCatchup(type = "", source = "?from={(begin)timestamp}&to={(end)yyyyMMddHHmmss|UTC}")
        assertEquals(LiveReplay.catchupUrl(live, c.copy(type = "append",
            source = "?from={(b)timestamp}&to={(e)yyyyMMddHHmmss|UTC}"), time, stop, "Asia/Hong_Kong", now),
            LiveReplay.catchupUrl(live, c, time, stop, "Asia/Hong_Kong", now))
        val parsed = PlaylistParser().parse("#EXTM3U catchup=\"\" catchup-source=\"?from={(begin)timestamp}\"\n" +
            "#EXTINF:-1,Fixture\nhttps://example.org/live").channels.single()
        assertEquals("https://example.org/live?from=${time / 1000}",
            LiveReplay.catchupUrl(parsed.url, checkNotNull(parsed.catchup), time, stop, "UTC", now))
    }

    @Test fun supportsMinutePrecisionWithoutRoundingOrChangingExistingQueryBytes() {
        val channel = "https://example.org/watch?key=a%2Bb"
        val guideStart = time + 37_244
        val guideStop = stop + 58_670
        val c = LiveCatchup(source =
            "?from={(b)yyyyMMddHHmm}&to={(e)yyyy-MM-dd'T'HH:mmXXX}&utc={(b)yyyy-MM-dd HH:mm|UTC}&clock={(e)HH:mm}")
        assertEquals("https://example.org/watch?key=a%2Bb&from=202610251500&to=2026-10-25T15:30%2B08:00" +
            "&utc=2026-10-25%2007:00&clock=15:30",
            LiveReplay.catchupUrl(channel, c, guideStart, guideStop, "Asia/Hong_Kong", now))

        val imported = PlaylistParser().parse("#EXTM3U\n#EXTINF:-1 catchup-source='?p={(e)HHmm}',Fixture\n" +
            "https://example.org/live").channels.single()
        assertEquals("https://example.org/live?p=0730", LiveReplay.catchupUrl(imported.url,
            checkNotNull(imported.catchup), guideStart, guideStop, "UTC", now))
        assertFailsWith<ResponseStatusException> {
            LiveReplay.catchupUrl(channel, c.copy(source = "?from={(b)yyyy-MM-dd'T'HH:mm'Z'}"),
                guideStart, guideStop, "Asia/Hong_Kong", now)
        }
    }

    @Test fun catchupAppendChangesOnlyTheLeadingQueryDelimiter() {
        val c = LiveCatchup(source = "?asset=movie?track=main&start={(b)HHmm}")
        val base = "https://example.org/live"
        val suffix = "asset=movie?track=main&start=0700"
        assertEquals("$base?$suffix", LiveReplay.catchupUrl(base, c, time, stop, "UTC", now))
        assertEquals("$base?$suffix", LiveReplay.catchupUrl("$base?", c, time, stop, "UTC", now))
        assertEquals("$base?token=a%2Bb?c&$suffix",
            LiveReplay.catchupUrl("$base?token=a%2Bb?c", c, time, stop, "UTC", now))
        assertEquals("$base?token=a%2Bb?c&$suffix",
            LiveReplay.catchupUrl("$base?token=a%2Bb?c", c.copy(source = "&" + c.source.drop(1)),
                time, stop, "UTC", now))
        assertEquals("https://example.org/replay?$suffix",
            LiveReplay.catchupUrl("$base?token=a%2Bb?c", c.copy(type = "default", source = "https://example.org/replay" + c.source),
                time, stop, "UTC", now))
    }

    @Test fun rejectsUnboundedMarkersAndUnsupportedCatchupModesAndOrigins() {
        val base = LiveCatchup(source = "?from={(begin)timestamp}")
        listOf(
            base.copy(source = "?from={(start)timestamp}"),
            base.copy(source = "?from={(begin)yyyy-ww}"),
            base.copy(source = "?from={(beginMarkerWithTooManyLetters)timestamp}"),
            base.copy(type = "shift"),
            base.copy(type = "default", source = "https://other.example.org/archive/{(end)timestamp}")
        ).forEach { unsupported ->
            assertFailsWith<ResponseStatusException> { LiveReplay.catchupUrl(live, unsupported, time, stop, "UTC", now) }
        }
    }

    @Test fun dstUsesInstantAndNamedZoneRatherThanServerTimezone() {
        val begin=java.time.Instant.parse("2026-11-01T05:30:00Z").toEpochMilli()
        val end=begin+3_600_000
        val c=LiveCatchup(source="?from=${'$'}{(b)yyyyMMddHHmmss}&to=${'$'}{(e)yyyyMMddHHmmss}")
        assertEquals("https://example.org/live?from=20261101013000&to=20261101013000",LiveReplay.catchupUrl("https://example.org/live",c,begin,end,"America/New_York",end))
        assertEquals("https://example.org/live?from=20261101053000&to=20261101063000",LiveReplay.catchupUrl("https://example.org/live",c.copy(source=c.source.replace("yyyyMMddHHmmss}","yyyyMMddHHmmss|UTC}")),begin,end,"America/New_York",end))
    }
    @Test fun catchupFormatsIsoDatesForPathsAndExistingQueries() {
        val begin = java.time.Instant.parse("2026-10-25T15:00:01.125Z").toEpochMilli()
        val end = java.time.Instant.parse("2026-10-25T15:30:02.750Z").toEpochMilli()
        val local = LiveCatchup(type = "default", source = "https://example.org/archive/{(b)yyyy-MM-dd'T'HH:mm:ss}/{(e)yyyy-MM-dd'T'HH:mm:ss.SSS}.m3u8")
        assertEquals("https://example.org/archive/2026-10-25T23:00:01/2026-10-25T23:30:02.750.m3u8",
            LiveReplay.catchupUrl(live, local, begin, end, "Asia/Hong_Kong", end))

        val utc = LiveCatchup(source = "?from=${'$'}{(b)yyyy-MM-dd'T'HH:mm:ss.SSS'Z'|UTC}&to={(e)yyyy-MM-dd'T'HH:mm:ss'Z'|UTC}")
        val expected = "https://example.org/live?channel=news&from=2026-10-25T15:00:01.125Z&to=2026-10-25T15:30:02Z"
        assertEquals(expected, LiveReplay.catchupUrl("https://example.org/live?channel=news", utc, begin, end, "Asia/Hong_Kong", end))
        val withoutOverride = utc.copy(source = utc.source.replace("|UTC", ""))
        assertEquals(expected, LiveReplay.catchupUrl("https://example.org/live?channel=news", withoutOverride, begin, end, "UTC", end))
        assertFailsWith<ResponseStatusException> {
            LiveReplay.catchupUrl(live, withoutOverride, begin, end, "Asia/Hong_Kong", end)
        }
    }
    @Test fun catchupFormatsIsoOffsetsWithoutLosingThePositiveSignInQueries() {
        val begin = java.time.Instant.parse("2026-10-25T15:00:01.125Z").toEpochMilli()
        val end = begin + 1_800_000
        val base = "https://example.org/live?signature=a%2Bb"
        val c = LiveCatchup(source = "?from={(b)yyyy-MM-dd'T'HH:mm:ss.SSSXXX}&to={(e)yyyy-MM-dd'T'HH:mm:ssxx|UTC}")
        val result = LiveReplay.catchupUrl(base, c, begin, end, "Asia/Kolkata", end)
        assertEquals("$base&from=2026-10-25T20:30:01.125%2B05:30&to=2026-10-25T15:30:01%2B0000", result)
        val decoded = java.net.URLDecoder.decode(URI(result).rawQuery, Charsets.UTF_8)
        assertEquals("signature=a+b&from=2026-10-25T20:30:01.125+05:30&to=2026-10-25T15:30:01+0000", decoded)
    }

    @Test fun catchupFormatsSpaceSeparatedDatesAndRfc822Offsets() {
        val begin = java.time.Instant.parse("2026-12-01T00:15:25.125Z").toEpochMilli()
        val end = java.time.Instant.parse("2026-12-01T01:15:26.250Z").toEpochMilli()
        val base = "https://example.org/live?signature=a%2Bb%20c"
        val template = LiveCatchup(source = "?begin={(b)yyyy-MM-dd HH:mm:ss.SSS Z}&end={(e)yyyy-MM-dd HH:mm:ss|UTC}")
        val result = LiveReplay.catchupUrl(base, template, begin, end, "Asia/Kolkata", end)
        assertEquals(base + "&begin=2026-12-01%2005:45:25.125%20%2B0530&end=2026-12-01%2001:15:26", result)
        val query = URI(result).rawQuery.split("&")
        assertEquals("2026-12-01 05:45:25.125 +0530",
            java.net.URLDecoder.decode(query[1].substringAfter("="), Charsets.UTF_8))

        val path = LiveCatchup(type = "default",
            source = "https://example.org/archive/{(b)yyyy-MM-dd'T'HH:mm:ssZ}/{(e)yyyy-MM-dd HH:mm:ssZ}")
        assertEquals("https://example.org/archive/2026-11-30T19:15:25-0500/2026-11-30%2020:15:26-0500",
            LiveReplay.catchupUrl(base, path, begin, end, "America/New_York", end))
        val unsupported = template.copy(source = "?from={(b)yyyy-MM-dd HH:mm:ss z}")
        assertFailsWith<ResponseStatusException> { LiveReplay.catchupUrl(base, unsupported, begin, end, "UTC", end) }
    }

    @Test fun catchupOffsetDistinguishesTheTwoLocalTimesDuringDstFallback() {
        val begin = java.time.Instant.parse("2026-11-01T05:30:00Z").toEpochMilli()
        val end = begin + 3_600_000
        val c = LiveCatchup(type = "default", source = "https://example.org/archive/{(b)yyyy-MM-dd'T'HH:mm:ssXXX}/{(e)yyyy-MM-dd'T'HH:mm:ssXXX}.m3u8")
        assertEquals("https://example.org/archive/2026-11-01T01:30:00-04:00/2026-11-01T01:30:00-05:00.m3u8",
            LiveReplay.catchupUrl(live, c, begin, end, "America/New_York", end))
        val utc = c.copy(source = c.source.replace("XXX}", "XXX|UTC}"))
        assertEquals("https://example.org/archive/2026-11-01T05:30:00Z/2026-11-01T06:30:00Z.m3u8",
            LiveReplay.catchupUrl(live, utc, begin, end, "America/New_York", end))
    }

    @Test fun rejectsUnsupportedTemplatesCrossOriginAndUnboundedPrograms() {
        listOf(catchup.copy(type="shift"),catchup.copy(days="0"),catchup.copy(days="999999999999"),catchup.copy(regex="(a+)+"),
            catchup.copy(source="?begin={unknown}"),catchup.copy(source="?begin=%7Btime%7D"),catchup.copy(source="?begin=${'$'}{(b)invalid}"),
            catchup.copy(type="default",source="https://attacker.invalid/?b={utc:0}"),catchup.copy(replace="/PLTV/,[bad"))
            .forEach { assertFailsWith<ResponseStatusException> { LiveReplay.catchupUrl(live,it,time,stop,"UTC",now) } }
        listOf(0L to stop,(now-31L*86_400_000) to stop,time to time,time to now+1,Long.MIN_VALUE to stop).forEach { (b,e) ->
            assertFailsWith<ResponseStatusException> { LiveReplay.catchupUrl(live,catchup,b,e,"UTC",now) }
        }
        assertFailsWith<ResponseStatusException> { LiveReplay.catchupUrl(live,catchup,time,stop,"bad/timezone",now) }
    }
    @Test fun programmeCatchupDoesNotCallTimeshiftRpc() {
        val transport=Transport()
        val result=LiveReplay(mapper,transport).resolve(LiveReplayRequest(Channel("Live",live,"Live",timeshift=shift,catchup=catchup),time,stop,"Asia/Hong_Kong"),now)
        assertNull(transport.called);assertEquals(golden.path("expectedHongKong").asText(),result.media.url)
    }
    @Test fun m3uAndNestedJsonRetainCatchupAndTimeshiftWithoutCrossChannelBleed() {
        val m3u=PlaylistParser().parse("#EXTM3U catchup=\"append\" catchup-source=\"?b={utc:0}\"\n#EXTINF:-1,One\nhttps://example.org/a\n#EXTINF:-1 catchup=\"default\" catchup-source=\"https://example.org/b?time={utc:0}\",Two\nhttps://example.org/b\n#EXTINF:-1,Three\nhttps://example.org/c")
        assertEquals("append",m3u.channels[0].catchup?.type);assertEquals("default",m3u.channels[1].catchup?.type);assertEquals("append",m3u.channels[2].catchup?.type)
        val transport=Transport();val service=LiveSubscriptions(mapper,Subscriptions(mapper,transport),transport,PlaylistParser())
        val channel=mapper.createObjectNode().put("name","One").put("tvgId","news").set<com.fasterxml.jackson.databind.node.ObjectNode>("timeshift",golden.path("timeshift"))
        channel.putArray("urls").add("https://example.org/a")
        val group=mapper.createObjectNode().put("name","News");group.putArray("channel").add(channel)
        val live=mapper.createObjectNode();live.set<com.fasterxml.jackson.databind.node.ObjectNode>("catchup",golden.path("catchup"));live.putArray("groups").add(group)
        val root=mapper.createObjectNode();root.putArray("lives").add(live)
        val parsed=service.load(LiveImportRequest(root.toString())).channels.single()
        assertEquals(shift,parsed.timeshift);assertEquals(catchup,parsed.catchup);assertEquals("news",parsed.tvgId)
    }
    @Test fun pltvFallbackRewritesOnlyPathAndUsesTheProgrammeTimezone() {
        val playlist = Files.readString(Path.of("../../fixtures/fongmi-pltv-fallback.m3u"))
        val channels = PlaylistParser().parse(playlist).channels
        assertEquals(6, channels.size)
        val (signed, plain, explicit) = channels
        assertEquals("/PLTV/,/TVOD/", signed.catchup?.replace)
        assertEquals(signed.catchup, plain.catchup)
        assertEquals("?custom={utc:0}", explicit.catchup?.source)
        assertTrue(channels.drop(3).all { it.catchup == null })
        val begin = java.time.Instant.parse("2026-10-25T07:00:00Z").toEpochMilli()
        val end = begin + 1_800_000
        val transport = Transport()
        val replay = LiveReplay(mapper, transport)
        fun replayUrl(ch: Channel) = replay.resolve(LiveReplayRequest(ch, begin, end, "Asia/Hong_Kong"), end).media.url
        assertEquals("https://example.org/iptv/TVOD/news.m3u8?token=x%2By&marker=/PLTV/&playseek=20261025150000-20261025153000", replayUrl(signed))
        assertEquals("https://example.org/TVOD/news.m3u8?playseek=20261025150000-20261025153000", replayUrl(plain.copy(catchup = null)))
        assertEquals("https://example.org/PLTV/sports.m3u8?custom=${begin / 1000}", replayUrl(explicit))
        assertNull(transport.called)
        assertFailsWith<ResponseStatusException> { replayUrl(channels[3]) }
        assertFailsWith<ResponseStatusException> { replayUrl(channels[3].copy(catchup = plain.catchup)) }
        assertNull(LiveReplay.pltvCatchup("https://example.org/PLTV/news.m3u8#fragment"))
    }

    @Test fun pltvFallbackNeverOverridesInheritedCatchupAndSupportsTxtLiveImport() {
        val url = "https://example.org/PLTV/news.m3u8"
        val transport = Transport("News,$url")
        val service = LiveSubscriptions(mapper, Subscriptions(mapper, transport), transport, PlaylistParser())
        val txt = service.load(LiveImportRequest("News,$url"))
        assertEquals("/PLTV/", txt.channels.single().catchup?.regex)

        val root = """{"lives":[{"name":"News","url":"https://example.org/list","catchup":{"source":"?inherited={utc:0}"}}]}"""
        transport.body = "#EXTM3U\n#EXTINF:-1,News\n$url"
        assertEquals("?inherited={utc:0}", service.load(LiveImportRequest(root)).channels.single().catchup?.source)
        transport.body = "#EXTM3U catchup-source=\"?playlist={utc:0}\"\n#EXTINF:-1,News\n$url"
        assertEquals("?playlist={utc:0}", service.load(LiveImportRequest(root)).channels.single().catchup?.source)
    }

    @Test fun epgHistoryIsBoundedAndRemainsDistinctFromUpcoming() {
        val xml="""<tv><channel id="n"><display-name>News</display-name></channel><programme channel="n" start="20261025070000 +0000" stop="20261025073000 +0000"><title>Replay</title></programme></tv>"""
        val service=XmltvGuideService();val request=EpgGuideRequest(xml,listOf(EpgChannelRequest("n","News")),"2026-10-25T08:00:00Z")
        assertTrue(service.guide(request).channels[0].previous.isEmpty())
        val guide=service.guide(request.copy(pastHours=1)).channels[0]
        assertEquals("Replay",guide.previous.single().title);assertNull(guide.current);assertTrue(guide.upcoming.isEmpty())
        assertFailsWith<ResponseStatusException> { service.guide(request.copy(pastHours=169)) }
    }
}
