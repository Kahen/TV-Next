package dev.tvnext.api

import java.io.StringReader
import java.time.Instant
import java.time.LocalDateTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.ZoneOffset
import java.time.format.DateTimeFormatter
import java.time.format.ResolverStyle
import java.util.Locale
import javax.xml.XMLConstants
import javax.xml.parsers.SAXParserFactory
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController
import org.springframework.web.server.ResponseStatusException
import org.xml.sax.Attributes
import org.xml.sax.InputSource
import org.xml.sax.SAXException
import org.xml.sax.helpers.DefaultHandler

data class EpgChannelRequest(val id: String? = null, val name: String = "", val tvgName: String? = null)

internal fun epgAlias(raw: String?): String? = raw
    ?.takeUnless { it.any { ch -> Character.isISOControl(ch) } }
    ?.trim()?.take(150)?.takeIf { it.isNotBlank() }
data class EpgGuideRequest(
    val xml: String = "",
    val channels: List<EpgChannelRequest> = emptyList(),
    val at: String? = null,
    val hours: Int = 12,
    val pastHours: Int = 0,
    val sourceTimeZone: String? = null
)
data class EpgProgram(
    val start: String,
    val stop: String,
    val title: String,
    val description: String?
)
data class EpgChannelGuide(
    val id: String?,
    val name: String,
    val matchedChannelId: String?,
    val matchType: String,
    val current: EpgProgram?,
    val upcoming: List<EpgProgram>,
    val previous: List<EpgProgram> = emptyList()
)
data class EpgGuideResponse(
    val generatedAt: String,
    val until: String,
    val totalChannels: Int,
    val matchedChannels: Int,
    val channels: List<EpgChannelGuide>,
    val warnings: List<String>
)

private data class XmlProgram(val channel: String, val start: Instant, val stop: Instant, val title: String, val description: String?)
private data class ProgrammeIdentity(val channel: String, val start: Instant, val stop: Instant, val title: String)
private data class XmlProgramDraft(val channel: String, val start: Instant, val stop: Instant?, val title: String, val description: String?)
private data class XmlFeed(val aliases: Map<String, List<String>>, val programs: List<XmlProgram>, val warnings: List<String>)

/**
 * Parses an explicitly supplied XMLTV document ONLY. XML DTDs and external entities are forbidden;
 * no HTTP requests, scripts, images, or external guides are ever fetched.
 */
@Service
class XmltvGuideService {
    companion object {
        const val MAX_XML_CHARS = 2_097_152
        const val MAX_REQUEST_CHANNELS = 300
        private val timestampFormat = DateTimeFormatter.ofPattern("uuuuMMddHHmmss", Locale.ROOT)
            .withResolverStyle(ResolverStyle.STRICT)
        private val xmltvTimestamp = Regex("([0-9]{12}(?:[0-9]{2})?)(?:\\s*(Z|z|UTC|GMT|[+-][0-9]{2}:?[0-9]{2}))?")
    }

    fun guide(request: EpgGuideRequest): EpgGuideResponse {
        validateSize(request.xml)
        if (request.channels.isEmpty() || request.channels.size > MAX_REQUEST_CHANNELS) {
            fail("Provide 1..300 channels for EPG matching")
        }
        if (request.pastHours !in 0..168) fail("pastHours must be between 0 and 168")
        if (request.hours !in 1..72) fail("hours must be between 1 and 72")
        val now = request.at?.let { timestamp ->
            runCatching { OffsetDateTime.parse(timestamp).toInstant() }
                .getOrElse { fail("at must be an ISO-8601 timestamp with timezone") }
        } ?: Instant.now()
        val until = now.plusSeconds(request.hours.toLong() * 3600)
        val sourceZone = request.sourceTimeZone?.let { value ->
            if (value.length !in 1..64) fail("Invalid XMLTV sourceTimeZone")
            runCatching { ZoneId.of(value) }.getOrElse { fail("Invalid XMLTV sourceTimeZone") }
        } ?: ZoneOffset.UTC
        val feed = parseXml(request.xml, sourceZone)
        val byId = feed.programs.groupBy { it.channel }
        val normalizedAliases = mutableMapOf<String, MutableSet<String>>()
        feed.aliases.forEach { (id, aliases) ->
            aliases.forEach { alias -> normalizedAliases.getOrPut(normalize(alias)) { mutableSetOf() }.add(id) }
        }
        val guides = request.channels.map { requested ->
            if (requested.name.length > 200 || (requested.id?.length ?: 0) > 200 ||
                requested.name.any { Character.isISOControl(it) } ||
                requested.id?.any { Character.isISOControl(it) } == true) fail("Invalid channel name or tvg-id")
            val name = requested.name.trim()
            val explicitId = requested.id?.trim()?.takeIf { it.isNotEmpty() }
            if (name.isBlank() && explicitId == null) fail("Every channel needs a name or tvg-id")
            val matched = if (explicitId != null &&
                (feed.aliases.containsKey(explicitId) || byId.containsKey(explicitId))) {
                explicitId
            } else null
            val tvgName = epgAlias(requested.tvgName)
            val aliasNames = tvgName?.let { normalizedAliases[normalize(it)] }
            // The original uses tvg-name as an ID if no explicit ID was declared,
            // and as an alias independently of the playlist's display title.
            val aliasId = tvgName?.takeIf { explicitId == null && (feed.aliases.containsKey(it) || byId.containsKey(it)) }
            val possible = when {
                aliasId != null -> setOf(aliasId)
                !aliasNames.isNullOrEmpty() -> aliasNames
                else -> normalizedAliases[normalize(name)]
            }
            val viaName = if (matched == null && possible?.size == 1) possible.single() else null
            val found = matched ?: viaName
            val events = found?.let { byId[it] }.orEmpty()
            val current = events.filter { !it.start.isAfter(now) && it.stop.isAfter(now) }
                .maxByOrNull { it.start }
            val upcoming = events.asSequence().filter {
                !it.start.isBefore(now) && it.start.isBefore(until)
            }.sortedBy { it.start }.take(20).map { toProgram(it) }.toList()
            EpgChannelGuide(explicitId, name.ifBlank { explicitId.orEmpty() }, found,
                if (matched != null) "id" else if (viaName != null) "name" else "none",
                current?.let { toProgram(it) }, upcoming,
                events.asSequence().filter { !it.stop.isAfter(now) && !it.start.isBefore(now.minusSeconds(request.pastHours.toLong()*3600)) }
                    .sortedByDescending { it.start }.take(40).map { toProgram(it) }.toList())
        }
        return EpgGuideResponse(now.toString(), until.toString(), guides.size,
            guides.count { it.matchedChannelId != null }, guides, feed.warnings)
    }

    private fun validateSize(xml: String) {
        if (xml.isBlank() || xml.length > MAX_XML_CHARS || xml.toByteArray(Charsets.UTF_8).size > MAX_XML_CHARS)
            fail("XMLTV must be 1..2097152 UTF-8 bytes")
    }
    fun validate(xml: String) { validateSize(xml); parseXml(xml) }

    private fun toProgram(item: XmlProgram) =
        EpgProgram(item.start.toString(), item.stop.toString(), item.title, item.description)

    private fun normalize(value: String): String =
        value.trim().lowercase(Locale.ROOT).replace(Regex("\\s+"), " ")

    private fun parseXml(xml: String, sourceZone: ZoneId = ZoneOffset.UTC): XmlFeed {
        val parser = try {
            val factory = SAXParserFactory.newInstance()
            factory.isNamespaceAware = false
            factory.isValidating = false
            factory.isXIncludeAware = false
            factory.setFeature(XMLConstants.FEATURE_SECURE_PROCESSING, true)
            factory.setFeature("http://apache.org/xml/features/disallow-doctype-decl", true)
            factory.setFeature("http://xml.org/sax/features/external-general-entities", false)
            factory.setFeature("http://xml.org/sax/features/external-parameter-entities", false)
            factory.setFeature("http://apache.org/xml/features/nonvalidating/load-external-dtd", false)
            factory.newSAXParser()
        } catch (_: Exception) {
            throw ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "Secure XML parser unavailable")
        }
        val handler = SafeXmltvHandler(sourceZone)
        try {
            parser.parse(InputSource(StringReader(xml)), handler)
        } catch (_: SAXException) {
            fail("Invalid or forbidden XMLTV content")
        } catch (_: Exception) {
            fail("Invalid XMLTV document")
        }
        // Match TV's programme identity after resolving missing stops. Keep the first
        // entry (including its description); a repeat on another channel is independent.
        val programmes = inferProgrammeStops(handler.programs).distinctBy {
            ProgrammeIdentity(it.channel, it.start, it.stop, it.title)
        }
        return XmlFeed(handler.aliases, programmes, handler.warnings)
    }

    private fun inferProgrammeStops(programs: List<XmlProgramDraft>): List<XmlProgram> {
        if (programs.none { it.stop == null }) return programs.map {
            XmlProgram(it.channel, it.start, requireNotNull(it.stop), it.title, it.description)
        }
        return programs.groupBy { it.channel }.values.flatMap { channel ->
            val entries = channel.sortedBy { it.start }
            val resolved = mutableListOf<XmlProgram>()
            var precedingStart: Instant? = null
            var nextDistinctStart: Instant? = null
            for (entry in entries.asReversed()) {
                if (precedingStart != entry.start) nextDistinctStart = precedingStart
                val stop = entry.stop ?: nextDistinctStart
                if (stop != null) resolved.add(XmlProgram(entry.channel, entry.start, stop, entry.title, entry.description))
                precedingStart = entry.start
            }
            resolved.asReversed()
        }
    }

    private fun fail(message: String): Nothing =
        throw ResponseStatusException(HttpStatus.BAD_REQUEST, message)

    private inner class SafeXmltvHandler(private val sourceZone: ZoneId) : DefaultHandler() {
        val aliases = linkedMapOf<String, List<String>>()
        val programs = mutableListOf<XmlProgramDraft>()
        val warnings = mutableListOf<String>()
        private var depth = 0
        private var currentChannel: String? = null
        private val displayNames = mutableListOf<String>()
        private var programChannel: String? = null
        private var programStart: String? = null
        private var programStop: String? = null
        private var title = ""
        private var description: String? = null
        private var field: String? = null
        private val text = StringBuilder()
        private var channelCount = 0
        private var programCount = 0

        override fun startElement(uri: String?, localName: String?, qName: String?, attributes: Attributes) {
            depth++
            if (depth == 1 && qName != "tv") throw SAXException("Root must be tv")
            if (depth > 20) throw SAXException("XML nesting limit")
            when (qName) {
                "channel" -> if (depth == 2) {
                    channelCount++
                    if (channelCount > 1000 && "channel limit reached" !in warnings) warnings += "channel limit reached"
                    currentChannel = attributes.getValue("id")?.trim()?.take(200)
                    displayNames.clear()
                }
                "programme" -> if (depth == 2) {
                    programCount++
                    if (programCount > 20_000 && "programme limit reached" !in warnings) warnings += "programme limit reached"
                    programChannel = attributes.getValue("channel")?.trim()?.take(200)
                    programStart = attributes.getValue("start")
                    programStop = attributes.getValue("stop")
                    title = ""
                    description = null
                }
                "display-name", "title", "desc" -> if (
                    (currentChannel != null && qName == "display-name" && depth == 3) ||
                    (programChannel != null && qName != "display-name" && depth == 3)
                ) {
                    field = qName
                    text.setLength(0)
                }
            }
        }

        override fun characters(ch: CharArray, start: Int, length: Int) {
            if (field != null && text.length < 3000) text.append(ch, start, minOf(length, 3000 - text.length))
        }

        override fun endElement(uri: String?, localName: String?, qName: String?) {
            if (field == qName) {
                val value = text.toString().trim()
                when (qName) {
                    "display-name" -> if (value.isNotBlank() && displayNames.size < 20) displayNames += value.take(200)
                    "title" -> if (title.isBlank()) title = value.take(300)
                    "desc" -> if (description == null) description = value.take(1500)
                }
                field = null
            }
            if (qName == "channel" && depth == 2) {
                if (channelCount <= 1000) currentChannel?.takeIf { it.isNotBlank() }?.let {
                    aliases[it] = displayNames.toList()
                }
                currentChannel = null
                displayNames.clear()
            }
            if (qName == "programme" && depth == 2) {
                if (programCount <= 20_000 && !programChannel.isNullOrBlank() && title.isNotBlank()) {
                    val start = parseTimestamp(programStart)
                    val stop = parseTimestamp(programStop)
                    // Only a missing or empty stop can be inferred. Reject an explicitly invalid one.
                    if (start != null && (programStop.isNullOrEmpty() || (stop != null && stop.isAfter(start)))) {
                        programs += XmlProgramDraft(programChannel!!, start, stop, title, description)
                    }
                }
                programChannel = null
                programStart = null
                programStop = null
                description = null
                title = ""
            }
            depth--
        }

        private fun parseTimestamp(raw: String?): Instant? {
            val match = raw?.trim()?.let(xmltvTimestamp::matchEntire) ?: return null
            val time = match.groupValues[1]
            val date = runCatching { LocalDateTime.parse(if (time.length == 12) time + "00" else time, timestampFormat) }
                .getOrNull() ?: return null
            return when (val offset = match.groups[2]?.value) {
                null -> date.atZone(sourceZone).toInstant()
                "Z", "z", "UTC", "GMT" -> date.toInstant(ZoneOffset.UTC)
                else -> runCatching { date.toInstant(ZoneOffset.of(offset)) }.getOrNull()
            }
        }
    }
}

@RestController
@RequestMapping("/api/v1/epg")
class EpgController(private val guide: XmltvGuideService) {
    @PostMapping("/guide")
    fun guide(@RequestBody request: EpgGuideRequest): EpgGuideResponse = guide.guide(request)
}
