package dev.tvnext.api

import com.fasterxml.jackson.databind.JsonNode
import com.fasterxml.jackson.databind.ObjectMapper
import java.net.URI
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.util.Locale
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.*
import org.springframework.web.server.ResponseStatusException

data class LiveTimeshift(val url: String, val start: Long, val window: Long)
data class LiveCatchup(val type: String = "append", val days: String = "7", val source: String = "",
    val regex: String = "", val replace: String = "")
data class LiveReplayRequest(val channel: Channel, val time: Long = 0, val stop: Long? = null, val timezone: String = "UTC")
internal data class ResolvedLiveReplay(val media: MediaRelayRequest, val hls: Boolean)
data class LiveReplaySession(val path: String, val expiresAt: Long, val hls: Boolean, val time: Long)

/** FongMi TimeshiftPlayback fetches a Result, whereas Catchup formats a media URL. */
@Service
class LiveReplay(private val mapper: ObjectMapper, private val transport: ProviderTransport) {
    internal fun resolve(r: LiveReplayRequest, now: Long = System.currentTimeMillis()): ResolvedLiveReplay {
        Subscriptions.httpUri(r.channel.url)
        ProviderTransport.validateHeaders(r.channel.headers)
        val shift = r.channel.timeshift
        if (shift != null && r.stop == null) {
            val endpoint = timeshiftUrl(shift, r.time, now)
            // The original timeshift RPC does not inherit the playing stream's credentials.
            val root = try { mapper.readTree(transport.get(Subscriptions.httpUri(endpoint))) }
                catch (e: ResponseStatusException) { throw e }
                catch (_: Exception) { fail("Invalid timeshift Result", HttpStatus.BAD_GATEWAY) }
            if (root == null || !root.isObject || root.path("parse").asInt(0) != 0 ||
                root.path("jx").asInt(0) != 0 || root.path("playUrl").asText("").isNotBlank() ||
                root.path("msg").asText("").isNotBlank() || !root.path("drm").isMissingNode && !root.path("drm").isNull)
                fail("Timeshift requires an unsupported parser or DRM", HttpStatus.UNPROCESSABLE_ENTITY)
            val url = directTimeshiftUrl(root.path("url"))
                ?: fail("Timeshift Result must contain a direct URL", HttpStatus.BAD_GATEWAY)
            Subscriptions.httpUri(url)
            var header = root.path("header")
            if (header.isTextual) header = try { mapper.readTree(header.asText()) ?: fail("Invalid timeshift headers", HttpStatus.BAD_GATEWAY) }
                catch (_: Exception) { fail("Invalid timeshift headers", HttpStatus.BAD_GATEWAY) }
            if (!header.isMissingNode && !header.isNull && !header.isObject) fail("Invalid timeshift headers", HttpStatus.BAD_GATEWAY)
            if (header.isObject && header.fields().asSequence().any { !it.value.isTextual }) fail("Invalid timeshift headers", HttpStatus.BAD_GATEWAY)
            val headers = if (header.isObject) header.fields().asSequence().associate { it.key to it.value.asText() } else emptyMap()
            ProviderTransport.validateHeaders(headers)
            return resolved(url, headers, root.path("format").textValue())
        }
        if (r.time == 0L && r.stop == null) {
            val live = resolved(r.channel.url, r.channel.headers)
            return live.copy(hls = live.hls || r.channel.hlsHint == true)
        }
        val catchup = r.channel.catchup ?: pltvCatchup(r.channel.url) ?: fail("This channel does not declare programme catchup", HttpStatus.UNPROCESSABLE_ENTITY)
        return resolved(catchupUrl(r.channel.url, catchup, r.time, r.stop ?: now, r.timezone, now), r.channel.headers)
    }

    private fun resolved(url: String, headers: Map<String, String>, format: String? = null): ResolvedLiveReplay =
        ResolvedLiveReplay(MediaRelayRequest(url, headers),
            isHlsMimeType(format) || java.net.URI(url).path.lowercase().endsWith(".m3u8"))

    companion object {
        private const val MAX_RESULT_VARIANTS = 32

        // FongMi UrlAdapter selects the first name/URL pair or the object's
        // explicit position. Never guess a fallback if the selected value fails.
        private fun directTimeshiftUrl(node: JsonNode): String? {
            val value = when {
                node.isTextual -> node
                node.isArray -> {
                    if (node.size() !in 2..(MAX_RESULT_VARIANTS * 2) || node.size() % 2 != 0 ||
                        node.any { !it.isTextual }) return null
                    node.path(1)
                }
                node.isObject -> {
                    val entries = node.path("values")
                    if (!entries.isArray || entries.size() !in 1..MAX_RESULT_VARIANTS ||
                        entries.any { !it.isObject || !it.path("v").isTextual }) return null
                    val raw = node.path("position")
                    val position = when {
                        raw.isMissingNode -> 0
                        raw.isIntegralNumber && raw.canConvertToInt() -> raw.intValue()
                        else -> return null
                    }
                    if (position !in 0 until entries.size()) return null
                    entries.path(position).path("v")
                }
                else -> return null
            }
            return value.textValue()?.takeIf { it.isNotBlank() }
        }

        private val timeToken = Regex("\\{time\\}|%7Btime%7D", RegexOption.IGNORE_CASE)
        private val catchupToken = Regex("\\$?\\{([^{}]+)}")
        // TV reads the direction from the first letter and the format after
        // the closing parenthesis. Keep the marker bounded and ASCII-only.
        private val catchupDateTag = Regex("""\(([be])[A-Za-z0-9_-]{0,15}\)(.+)""")
        private const val DAY = 86_400_000L
        // Catchup.java uses Java time patterns. Compile only our bounded, URL-safe
        // subset rather than passing provider-supplied format strings to the formatter.
        private val catchupIsoFormats = setOf("yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm:ss.SSS")
        private val catchupSpaceFormats = setOf("yyyy-MM-dd HH:mm", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd HH:mm:ss.SSS")
        private val catchupDateFormats = (setOf(
            "yyyyMMddHHmm", "yyyyMMddHHmmss", "yyyyMMdd", "yyyy-MM-dd", "HHmm", "HH:mm", "HHmmss", "HH:mm:ss"
        ) + catchupIsoFormats + catchupSpaceFormats +
            catchupIsoFormats.flatMap { date -> listOf("XX", "XXX", "xx", "xxx", "Z", "'Z'").map { date + it } } +
            catchupSpaceFormats.flatMap { date -> listOf("Z", " Z").map { date + it } }
        ).associateWith { DateTimeFormatter.ofPattern(it, Locale.ROOT) }
        private val pltv = LiveCatchup(
            source = "?playseek=${'$'}{(b)yyyyMMddHHmmss}-${'$'}{(e)yyyyMMddHHmmss}",
            regex = "/PLTV/",
            replace = "/PLTV/,/TVOD/"
        )

        // FongMi has a built-in PLTV catchup fallback. Only a literal path match is
        // accepted here, never a marker in an opaque/signed query or fragment.
        internal fun pltvCatchup(live: String): LiveCatchup? =
            runCatching { Subscriptions.httpUri(live) }.getOrNull()
                ?.takeIf(::isPltvPath)?.let { pltv }

        private fun isPltvPath(uri: URI): Boolean = uri.rawPath.orEmpty().contains("/PLTV/")

        internal fun timeshiftUrl(s: LiveTimeshift, time: Long, now: Long): String {
            if (s.url.length > 2048 || !timeToken.containsMatchIn(s.url) || s.start <= 0 || s.start >= now || s.window <= 0)
                fail("Invalid timeshift declaration")
            val lower = maxOf(s.start, now - s.window)
            if (time != 0L && time !in lower..now) fail("Replay time is outside the provider window")
            return timeToken.replace(s.url, time.toString()).also { Subscriptions.httpUri(it) }
        }

        internal fun catchupUrl(live: String, c: LiveCatchup, start: Long, stop: Long, timezone: String, now: Long): String {
            val days = c.days.toIntOrNull()?.takeIf { it in 1..30 } ?: fail("Catchup days must be 1..30")
            if (start <= 0 || start < now - days * DAY || start >= stop || stop > now) fail("Programme is outside the catchup window")
            if ((c.type.isNotBlank() && c.type !in setOf("default", "append")) || c.source.isBlank() || c.source.length > 2048)
                fail("Unsupported catchup mode", HttpStatus.UNPROCESSABLE_ENTITY)
            if (timezone.length > 80) fail("Invalid catchup timezone")
            val zone = runCatching { ZoneId.of(timezone) }.getOrElse { fail("Invalid catchup timezone") }
            // Deliberately restrict regex/replacement to literals: never execute provider regular expressions.
            if (c.regex.length > 200 || c.regex.any { it in "[](){}*+?^$|\\" } || c.regex.isNotEmpty() && !live.contains(c.regex))
                fail("Unsupported catchup match", HttpStatus.UNPROCESSABLE_ENTITY)
            var base = live
            if (c == pltv) {
                val uri = Subscriptions.httpUri(live)
                if (!isPltvPath(uri)) fail("Unsupported catchup match", HttpStatus.UNPROCESSABLE_ENTITY)
                val path = uri.rawPath.replace("/PLTV/", "/TVOD/")
                val query = uri.rawQuery?.takeIf { it.isNotEmpty() }?.let { "?$it" }.orEmpty()
                base = "${uri.scheme}://${uri.rawAuthority}$path$query"
            } else if (c.replace.isNotEmpty()) {
                val pair = c.replace.split(',', limit = 2)
                if (pair.size != 2 || pair[0].isEmpty() || c.replace.length > 400 || pair.any { p -> p.any { it in "[](){}*+?^$|\\" } })
                    fail("Unsupported catchup replacement", HttpStatus.UNPROCESSABLE_ENTITY)
                base = base.replace(pair[0], pair[1])
            }
            val source = catchupToken.replace(c.source) { match ->
                val tag = match.groupValues[1]
                when {
                    tag.startsWith("utcend:") -> (stop / 1000).toString()
                    tag.startsWith("utc:") -> (start / 1000).toString()
                    else -> {
                        val dateTag = catchupDateTag.matchEntire(tag)
                            ?: fail("Unsupported catchup token", HttpStatus.UNPROCESSABLE_ENTITY)
                        var pattern = dateTag.groupValues[2]
                        val utc = pattern.endsWith("|UTC")
                        if (utc) pattern = pattern.removeSuffix("|UTC")
                        val millis = if (dateTag.groupValues[1] == "b") start else stop
                        if (pattern == "timestamp") (millis / 1000).toString()
                        else {
                            val formatter = catchupDateFormats[pattern]
                                ?: fail("Unsupported catchup time format", HttpStatus.UNPROCESSABLE_ENTITY)
                            val instant = Instant.ofEpochMilli(millis)
                            val formatZone = if (utc) ZoneId.of("UTC") else zone
                            if (pattern.endsWith("'Z'") && formatZone.rules.getOffset(instant).totalSeconds != 0)
                                fail("Catchup time marked Z must use UTC", HttpStatus.UNPROCESSABLE_ENTITY)
                            val formatted = formatter.withZone(formatZone).format(instant)
                            // Escape only the generated value, not delimiters or existing query bytes.
                            formatted.replace(" ", "%20").replace("+", "%2B")
                        }
                    }
                }
            }
            if (source.contains('{') || source.contains('}') || Regex("%7[BD]", RegexOption.IGNORE_CASE).containsMatchIn(source))
                fail("Unresolved catchup template")
            val result = if (c.type == "default") source else {
                // Only the first '?' is a delimiter. Later ones belong to the provider's query values.
                val suffix = if (!source.startsWith('?')) source else when (URI(base).rawQuery) {
                    null -> source
                    "" -> source.drop(1)
                    else -> "&" + source.drop(1)
                }
                base + suffix
            }
            Subscriptions.httpUri(result)
            // A programme URL on another origin must not receive the live stream's credentials.
            if (mediaOrigin(Subscriptions.httpUri(result)) != mediaOrigin(Subscriptions.httpUri(live)))
                fail("Cross-origin catchup is unsupported", HttpStatus.UNPROCESSABLE_ENTITY)
            return result
        }

        internal fun timeshift(node: JsonNode, mapper: ObjectMapper): LiveTimeshift? =
            node.takeIf { it.isObject && it.path("start").isIntegralNumber && it.path("start").canConvertToLong() &&
                it.path("window").isIntegralNumber && it.path("window").canConvertToLong() && it.path("url").isTextual }
                ?.let { runCatching { mapper.treeToValue(it, LiveTimeshift::class.java) }.getOrNull() }
        internal fun catchup(node: JsonNode, mapper: ObjectMapper): LiveCatchup? =
            node.takeIf { it.isObject }?.let { runCatching { mapper.treeToValue(it, LiveCatchup::class.java) }.getOrNull() }?.takeIf { it.source.isNotBlank() }
        private fun fail(message: String, status: HttpStatus = HttpStatus.BAD_REQUEST): Nothing = throw ResponseStatusException(status, message)
    }
}

@RestController
@RequestMapping("/api/v1/subscriptions")
class LiveReplayController(private val accounts: HomeAccounts, private val replay: LiveReplay, private val relay: MediaRelay) {
    @PostMapping("/replay")
    fun replay(@RequestHeader("Authorization", required = false) auth: String?, @RequestBody r: LiveReplayRequest, response: jakarta.servlet.http.HttpServletResponse): LiveReplaySession {
        response.setHeader("Cache-Control", "no-store, private")
        val principal = accounts.principal(auth) // Authorize before provider I/O.
        val resolved = replay.resolve(r)
        val result = relay.create(principal, resolved.media)
        return LiveReplaySession(result.path, result.expiresAt, resolved.hls, r.time)
    }
}
