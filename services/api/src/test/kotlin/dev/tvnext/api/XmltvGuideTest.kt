package dev.tvnext.api

import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFailsWith
import kotlin.test.assertNull
import kotlin.test.assertTrue
import org.springframework.http.HttpStatus
import org.springframework.web.server.ResponseStatusException

class XmltvGuideTest {
    private val service = XmltvGuideService()

    private val xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <tv>
          <channel id="news.hk"><display-name lang="zh">CCTV 新闻</display-name><display-name>News HD</display-name></channel>
          <channel id="sports.jp"><display-name>Sports</display-name></channel>
          <programme channel="news.hk" start="20261020190000 +0800" stop="20261020200000 +0800">
            <title lang="zh">今日新闻</title><desc>重点节目</desc>
          </programme>
          <programme channel="news.hk" start="20261020200000 +0800" stop="20261020210000 +0800">
            <title>晚间报道</title>
          </programme>
          <programme channel="sports.jp" start="20261020203000 +0900" stop="20261020210000 +0900">
            <title>赛事转播</title>
          </programme>
          <programme channel="news.hk" start="BAD DATE" stop="20261020223000 +0800"><title>无效时间</title></programme>
        </tv>
    """.trimIndent()

    @Test
    fun prefersIdThenUniqueDisplayNameAndMatchesTimezones() {
        val result = service.guide(EpgGuideRequest(
            xml = xml,
            channels = listOf(
                EpgChannelRequest("news.hk", "Wrong name"),
                EpgChannelRequest(name = " SPORTS "),
                EpgChannelRequest("wrong.id", "Unknown")
            ),
            at = "2026-10-20T11:30:00Z",
            hours = 3
        ))
        assertEquals(3, result.totalChannels)
        assertEquals(2, result.matchedChannels)
        assertEquals("id", result.channels[0].matchType)
        assertEquals("今日新闻", result.channels[0].current?.title)
        assertEquals("2026-10-20T11:00:00Z", result.channels[0].current?.start)
        assertEquals("晚间报道", result.channels[0].upcoming.single().title)
        assertEquals("name", result.channels[1].matchType)
        assertEquals("sports.jp", result.channels[1].matchedChannelId)
        assertEquals("赛事转播", result.channels[1].current?.title)
        assertEquals("none", result.channels[2].matchType)
        assertNull(result.channels[2].current)
    }

    @Test
    fun playlistAliasMatchesWithoutReplacingTheDisplayTitleOrOverrideAnExactId() {
        val guide = service.guide(EpgGuideRequest(xml = xml, channels = listOf(
            EpgChannelRequest(id = "news.hk", name = "Personal title", tvgName = "Sports"),
            EpgChannelRequest(id = "unknown", name = "Another title", tvgName = " NEWS  HD "),
            EpgChannelRequest(name = "Sports channel", tvgName = "sports.jp"),
            EpgChannelRequest(name = "Sports", tvgName = "Missing")
        ), at = "2026-10-20T11:30:00Z"))
        assertEquals(listOf("news.hk", "news.hk", "sports.jp", "sports.jp"),
            guide.channels.map { it.matchedChannelId })
        assertEquals(listOf("id", "name", "name", "name"), guide.channels.map { it.matchType })
        assertEquals("Another title", guide.channels[1].name)
    }

    @Test
    fun ambiguousExplicitAliasDoesNotGuessFromThePlaylistTitle() {
        val feed = """<tv><channel id="a"><display-name>Duplicate</display-name><display-name>Mine</display-name></channel>
            <channel id="b"><display-name>Duplicate</display-name></channel></tv>"""
        val guide = service.guide(EpgGuideRequest(xml = feed,
            channels = listOf(EpgChannelRequest(name = "Mine", tvgName = "Duplicate"))))
        assertNull(guide.channels.single().matchedChannelId)
    }

    @Test
    fun parsesShortTimestampsAndUtcDefault() {
        val result = service.guide(EpgGuideRequest(
            xml = """<tv><channel id="c"><display-name>C</display-name></channel>
                <programme start="202610201200" stop="202610201300" channel="c"><title>Live</title></programme></tv>""",
            channels = listOf(EpgChannelRequest("c", "C")),
            at = "2026-10-20T12:10:00+00:00"
        ))
        assertEquals("Live", result.channels.single().current?.title)
    }

    @Test
    fun originalXmltvZoneSuffixesNormalizeToUtcWithoutGuessingInvalidZones() {
        val feed = """<tv><channel id="c"><display-name>C</display-name></channel>
          <programme channel="c" start="20261020193015+08:00" stop="202610201200 GMT"><title>Current</title></programme>
          <programme channel="c" start="202610201200 UTC" stop="202610201230Z"><title>UTC name</title></programme>
          <programme channel="c" start="202610200730-0500" stop="20261020130000z"><title>Compact offset</title></programme>
          <programme channel="c" start="202610201300 EST" stop="202610201400Z"><title>Ambiguous zone</title></programme>
          <programme channel="c" start="202610201300+1860" stop="202610201400Z"><title>Invalid offset</title></programme>
          <programme channel="c" start="202610201300 UTC +0100" stop="202610201400Z"><title>Duplicate zones</title></programme>
          <programme channel="c" start="20261020" stop="202610201400Z"><title>Too little precision</title></programme>
          <programme channel="c" start="20260230130000Z" stop="202610201400Z"><title>Invalid date</title></programme></tv>"""
        val request = EpgGuideRequest(xml = feed, channels = listOf(EpgChannelRequest("c", "C")),
            at = "2026-10-20T11:45:00Z", hours = 3)
        val guide = service.guide(request).channels.single()
        assertEquals("2026-10-20T11:30:15Z", guide.current?.start)
        assertEquals("2026-10-20T12:00:00Z", guide.current?.stop)
        assertEquals(listOf("UTC name", "Compact offset"), guide.upcoming.map { it.title })
        assertEquals(listOf("2026-10-20T12:00:00Z", "2026-10-20T12:30:00Z"), guide.upcoming.map { it.start })
        assertEquals(listOf("2026-10-20T12:30:00Z", "2026-10-20T13:00:00Z"), guide.upcoming.map { it.stop })
    }

    @Test
    fun parsesHourPrecisionWithExplicitOrSourceZonesAndRejectsDateOnly() {
        val feed = """<tv>
            <programme channel="one" start="2026102019+0800" stop="2026102020+0800"><title>Hour with offset</title></programme>
            <programme channel="one" start="2026102021" stop="202610202200"><title>Local hour</title></programme>
            <programme channel="one" start="20261020" stop="20261020190000"><title>Date only</title></programme>
            <programme channel="one" start="2026102024" stop="202610210100"><title>Invalid hour</title></programme>
            </tv>"""
        val guide = service.guide(EpgGuideRequest(xml = feed, channels = listOf(EpgChannelRequest("one")),
            at = "2026-10-20T11:30:00Z", sourceTimeZone = "Asia/Tokyo", pastHours = 12)).channels.single()
        assertEquals("Hour with offset", guide.current?.title)
        assertEquals("2026-10-20T11:00:00Z", guide.current?.start)
        assertEquals("2026-10-20T12:00:00Z", guide.current?.stop)
        val localHour = guide.upcoming.single()
        assertEquals("Local hour", localHour.title)
        assertEquals("2026-10-20T12:00:00Z", localHour.start)
        assertEquals("2026-10-20T13:00:00Z", localHour.stop)
    }

    @Test
    fun sourceZoneAppliesOnlyWhenNoZoneIsDeclaredAndDefaultsToUtc() {
        val feed = """<tv><channel id="c"><display-name>C</display-name></channel>
          <programme channel="c" start="202610201200" stop="202610201300"><title>Local time</title></programme>
          <programme channel="c" start="202610200400UTC" stop="202610200500GMT"><title>Explicit UTC</title></programme></tv>"""
        val request = EpgGuideRequest(xml = feed, channels = listOf(EpgChannelRequest("c")),
            at = "2026-10-20T03:30:00Z", hours = 3)
        val tokyo = service.guide(request.copy(sourceTimeZone = "Asia/Tokyo")).channels.single()
        assertEquals("2026-10-20T03:00:00Z", tokyo.current?.start)
        assertEquals("2026-10-20T04:00:00Z", tokyo.current?.stop)
        assertEquals("Explicit UTC", tokyo.upcoming.single().title)
        assertEquals("2026-10-20T04:00:00Z", tokyo.upcoming.single().start)
        assertNull(service.guide(request).channels.single().current)
        assertEquals("2026-10-20T03:00:00Z",
            service.guide(request.copy(sourceTimeZone = "+09:00")).channels.single().current?.start)
        listOf("", "Mars/Olympus", " Asia/Tokyo", "x".repeat(65)).forEach { invalid ->
            assertEquals(HttpStatus.BAD_REQUEST, assertFailsWith<ResponseStatusException> {
                service.guide(request.copy(sourceTimeZone = invalid))
            }.statusCode)
        }
    }

    @Test
    fun sourceZoneUsesItsOffsetRulesAtEachProgramTime() {
        val feed = """<tv><channel id="c"><display-name>C</display-name></channel>
          <programme channel="c" start="202611010115" stop="202611010230"><title>Autumn clock change</title></programme></tv>"""
        val request = EpgGuideRequest(xml = feed, channels = listOf(EpgChannelRequest("c")),
            at = "2026-11-01T06:30:00Z", sourceTimeZone = "America/New_York")
        val active = service.guide(request).channels.single().current
        assertEquals("2026-11-01T05:15:00Z", active?.start)
        assertEquals("2026-11-01T07:30:00Z", active?.stop)
    }

    @Test
    fun infersOnlyMissingStopsFromNextDistinctStartOnTheSameChannel() {
        val feed = """<tv>
          <programme channel="one" start="202610200650UTC"><title>No later start</title></programme>
          <programme channel="one" start="202610200500UTC" stop="202610200540UTC"><title>Explicit end</title></programme>
          <programme channel="one" start="202610201200"><title>Local first</title></programme>
          <programme channel="two" start="202610200330UTC" stop="202610200400UTC"><title>Other channel</title></programme>
          <programme channel="one" start="202610200300UTC" stop=""><title>Same start</title></programme>
          <programme channel="one" start="202610200400UTC" stop="invalid"><title>Bad stop</title></programme>
          <programme channel="one" start="202610200420UTC" stop="202610200419UTC"><title>Backwards stop</title></programme>
        </tv>"""
        val request = EpgGuideRequest(xml = feed, channels = listOf(EpgChannelRequest("one")),
            at = "2026-10-20T03:30:00Z", sourceTimeZone = "Asia/Tokyo", pastHours = 6)
        val current = service.guide(request).channels.single()
        assertEquals("Local first", current.current?.title)
        assertEquals("2026-10-20T05:00:00Z", current.current?.stop)
        assertEquals(listOf("Explicit end"), current.upcoming.map { it.title })
        assertEquals("2026-10-20T05:40:00Z", current.upcoming.single().stop)
        val historical = service.guide(request.copy(at = "2026-10-20T05:45:00Z")).channels.single()
        assertEquals(listOf("Explicit end", "Local first", "Same start"), historical.previous.map { it.title })
        assertEquals(listOf("2026-10-20T05:00:00Z", "2026-10-20T05:00:00Z"),
            historical.previous.drop(1).map { it.stop })
    }

    @Test
    fun collapsesDuplicateProgrammeSlotsBeforeApplyingGuideLimits() {
        val feed = buildString {
            append("""<tv><programme channel="a" start="202610201200Z"><title>News</title><desc>First</desc></programme>""")
            repeat(25) {
                append("""<programme channel="a" start="202610201200Z" stop="202610201300Z"><title>News</title><desc>Duplicate</desc></programme>""")
            }
            append("""
                <programme channel="a" start="202610201200Z" stop="202610201230Z"><title>News</title></programme>
                <programme channel="a" start="202610201200Z" stop="202610201300Z"><title>Weather</title></programme>
                <programme channel="a" start="202610201300Z" stop="202610201400Z"><title>News</title></programme>
                <programme channel="b" start="202610201200Z" stop="202610201300Z"><title>News</title></programme>
                </tv>
            """.trimIndent())
        }
        val request = EpgGuideRequest(xml = feed, channels = listOf(EpgChannelRequest("a"), EpgChannelRequest("b")),
            at = "2026-10-20T11:55:00Z", pastHours = 4)
        val (a, b) = service.guide(request).channels
        assertEquals(listOf("News", "News", "Weather", "News"), a.upcoming.map { it.title })
        assertEquals(listOf("First", null, null, null), a.upcoming.map { it.description })
        assertEquals(listOf("2026-10-20T13:00:00Z", "2026-10-20T12:30:00Z", "2026-10-20T13:00:00Z",
            "2026-10-20T14:00:00Z"), a.upcoming.map { it.stop })
        assertEquals("News", b.upcoming.single().title)
        val past = service.guide(request.copy(at = "2026-10-20T14:00:00Z")).channels.first().previous
        assertEquals(4, past.size)
    }

    @Test
    fun ambiguousDisplayNamesDoNotAssociateWrongChannels() {
        val feed = """<tv><channel id="a"><display-name>Same</display-name></channel>
          <channel id="b"><display-name> SAME </display-name></channel>
          <programme channel="a" start="20261020120000 +0000" stop="20261020130000 +0000"><title>A</title></programme></tv>"""
        val result = service.guide(EpgGuideRequest(
            xml=feed, channels=listOf(EpgChannelRequest(name="Same")),
            at="2026-10-20T12:20:00Z"
        ))
        assertEquals("none", result.channels.single().matchType)
    }

    @Test
    fun rejectsDoctypeAndExternalEntitiesWithoutReadingAnything() {
        val malicious = """<?xml version="1.0"?>
        <!DOCTYPE tv [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
        <tv><channel id="a"><display-name>&xxe;</display-name></channel></tv>"""
        assertEquals(HttpStatus.BAD_REQUEST, assertFailsWith<ResponseStatusException> {
            service.guide(EpgGuideRequest(xml=malicious, channels=listOf(EpgChannelRequest(name="a"))))
        }.statusCode)
    }

    @Test
    fun rejectsMalformedXmlTimeHorizonAndOversizeInputs() {
        val channel = listOf(EpgChannelRequest("c", "C"))
        val badRequests = listOf(
            EpgGuideRequest("<tv>", channel),
            EpgGuideRequest(xml, channel, hours=0),
            EpgGuideRequest(xml, channel, hours=73),
            EpgGuideRequest(xml, channel, at="2026-10-20"),
            EpgGuideRequest("<root><channel id=\"c\"/></root>", channel),
            EpgGuideRequest(xml, listOf(EpgChannelRequest(name="bad\nname"))),
            EpgGuideRequest(xml, listOf(EpgChannelRequest(name="A".repeat(201)))),
            EpgGuideRequest(xml, emptyList()),
            EpgGuideRequest("x".repeat(2_097_153), channel)
        )
        badRequests.forEach {
            assertEquals(HttpStatus.BAD_REQUEST, assertFailsWith<ResponseStatusException> {
                service.guide(it)
            }.statusCode)
        }
    }

    @Test
    fun excludesPastAndBeyondHorizonUpcomingAndLimitsResults() {
        val result = service.guide(EpgGuideRequest(xml, listOf(EpgChannelRequest("news.hk", "News")),
            at="2026-10-20T11:30:00Z",hours=1))
        assertTrue(result.channels.single().upcoming.isNotEmpty())
        assertEquals("晚间报道", result.channels.single().upcoming.single().title)
    }
}
