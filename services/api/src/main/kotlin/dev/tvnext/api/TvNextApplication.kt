package dev.tvnext.api

import com.fasterxml.jackson.databind.ObjectMapper
import java.net.URI
import org.springframework.boot.autoconfigure.SpringBootApplication
import org.springframework.boot.runApplication
import org.springframework.context.annotation.Configuration
import org.springframework.http.HttpStatus
import org.springframework.http.ResponseEntity
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.*
import org.springframework.web.server.ResponseStatusException
import org.springframework.web.servlet.config.annotation.CorsRegistry
import org.springframework.web.servlet.config.annotation.WebMvcConfigurer

@SpringBootApplication
class TvNextApplication

fun main(args: Array<String>) {
    runApplication<TvNextApplication>(*args)
}

data class TextImportRequest(val content: String = "")
data class Channel(val name: String, val url: String, val group: String, val logo: String? = null, val tvgId: String? = null, val headers: Map<String,String> = emptyMap(), val timeshift: LiveTimeshift? = null, val catchup: LiveCatchup? = null,
    @get:com.fasterxml.jackson.annotation.JsonInclude(com.fasterxml.jackson.annotation.JsonInclude.Include.NON_NULL)
    val tvgName: String? = null,
    @get:com.fasterxml.jackson.annotation.JsonInclude(com.fasterxml.jackson.annotation.JsonInclude.Include.NON_NULL)
    val channelNumber: String? = null,
    @get:com.fasterxml.jackson.annotation.JsonInclude(com.fasterxml.jackson.annotation.JsonInclude.Include.NON_NULL)
    val hlsHint: Boolean? = null)

private val declaredChannelNumber = Regex("""[0-9]{1,6}(?:\.[0-9]{1,3})?""")
internal fun channelNumber(raw: String?): String? = raw?.trim()?.takeIf(declaredChannelNumber::matches)
data class PlaylistResponse(val channels: List<Channel>, val total: Int = channels.size,
    @get:com.fasterxml.jackson.annotation.JsonInclude(com.fasterxml.jackson.annotation.JsonInclude.Include.NON_NULL)
    val epgSuggestion: String? = null)

// A single absolute guide address for review only. Do not fetch it from an import.
internal fun playlistEpgSuggestion(raw: String?): String? {
    val value = raw?.trim()?.takeIf { it.isNotEmpty() && it.length <= 2048 } ?: return null
    if (value.any { it == ',' || Character.isISOControl(it) }) return null
    val uri = runCatching { URI(value) }.getOrNull() ?: return null
    return value.takeIf {
        uri.scheme?.lowercase() in setOf("http", "https") && !uri.host.isNullOrBlank() &&
            uri.rawUserInfo == null && uri.rawFragment == null
    }
}
data class SitePreview(val key: String, val name: String, val type: Int?)
data class ConfigPreviewResponse(val spiderDeclared: Boolean, val sites: List<SitePreview>, val liveGroupCount: Int)

@Service
class PlaylistParser {
    private val bareStreamHeaders = mapOf("ua" to "User-Agent", "referer" to "Referer", "origin" to "Origin")
    companion object {
        const val MAX_CHARS = 1_048_576
        const val MAX_LINES = 20_000
        const val MAX_CHANNELS = 5_000
        private val attribute = Regex("""(?<![A-Za-z0-9_-])([A-Za-z0-9_-]++)\s*+=\s*+(?:"([^"]*)"|'([^']*)')""")
    }

    // Read whole header attributes in order; never treat text nested in another
    // attribute as a guide declaration. Bare values are allowed for this hint only.
    private val guideAttribute = Regex("""\G[ \t]+([A-Za-z0-9_-]++)[ \t]*+=[ \t]*+(?:"([^"]*)"|'([^']*)'|([^ \t"']++))(?=$|[ \t])""")

    private fun declaredGuide(line: String): String? {
        if (line.length > 8192) return null
        val metadata = line.drop("#EXTM3U".length)
        var consumed = 0
        val guides = mutableListOf<Pair<String, String>>()
        for (match in guideAttribute.findAll(metadata)) {
            if (match.range.first != consumed) return null
            consumed = match.range.last + 1
            val key = match.groupValues[1].lowercase()
            if (key == "tvg-url" || key == "url-tvg") {
                guides += key to (match.groups[2]?.value ?: match.groups[3]?.value ?: match.groupValues[4])
            }
        }
        if (consumed != metadata.length) return null
        val primary = guides.filter { it.first == "tvg-url" }
        return playlistEpgSuggestion(primary.ifEmpty { guides }.singleOrNull()?.second)
    }

    private fun attributes(metadata: String): Map<String, String> = attribute.findAll(metadata).associate {
        it.groupValues[1].lowercase() to (it.groups[2]?.value ?: it.groupValues[3])
    }

    // Only the prefix before the first unquoted comma is metadata. The display
    // title may itself contain quotes, commas or text that looks like attributes.
    private fun metadataEnd(line: String): Int {
        var quote: Char? = null
        for (index in line.indices) {
            val char = line[index]
            if (quote != null) {
                if (char == quote) quote = null
            } else if (char == '"' || char == '\'') {
                quote = char
            } else if (char == ',') return index
        }
        return line.length
    }

    private fun safeHttpUri(value: String): URI? {
        if (value.length > 2048 || value != value.trim() ||
            value.any { it.code < 0x20 || it.code == 0x7f }) return null
        val uri = runCatching { URI(value) }.getOrNull() ?: return null
        return uri.takeIf {
            it.scheme?.lowercase() in setOf("http", "https") &&
                !it.host.isNullOrBlank() && it.rawUserInfo == null
        }
    }

    private fun m3uCatchup(attrs: Map<String,String>): LiveCatchup? = attrs["catchup-source"]?.takeIf { it.isNotBlank() }?.let {
        LiveCatchup(attrs["catchup"] ?: "append", attrs["catchup-days"] ?: "7", it, replace = attrs["catchup-replace"].orEmpty())
    }

    /** Parse a pasted/uploaded playlist without fetching any listed stream. */
    fun parseImport(content: String): PlaylistResponse {
        validateSize(content)
        val lines = content.removePrefix("\uFEFF").lineSequence().take(MAX_LINES + 1).toList()
        if (lines.size > MAX_LINES) fail("Too many lines")
        val hasM3uTags = lines.any { raw ->
            val line = raw.trim()
            line.equals("#EXTM3U", true) || line.startsWith("#EXTM3U ", true) ||
                line.startsWith("#EXTM3U\t", true) || line.startsWith("#EXTINF:", true) ||
                line.startsWith("#EXTGRP:", true)
        }
        if (hasM3uTags) return parse(content)
        val rows = lines.mapNotNull(::liveTextRow)
        if (rows.none { (_, value) -> value.equals("#genre#", true) || value.contains("://") })
            return parse(content)

        var group = "Uncategorized"
        val channels = mutableListOf<Channel>()
        for ((name, value) in rows) {
            if (value.equals("#genre#", true)) {
                group = name.take(100)
                continue
            }
            for (alternative in value.split('#', limit = 21).take(20)) {
                val url = alternative.trim()
                // Inline request metadata belongs to the explicit subscription
                // path; do not drop required headers and silently play the URL.
                if ('|' in url || safeHttpUri(url) == null) continue
                if (channels.size >= MAX_CHANNELS) fail("Too many channels")
                channels += Channel(name.take(200), url, group)
            }
        }
        return PlaylistResponse(channels)
    }

    private fun liveTextRow(raw: String): Pair<String, String>? {
        val separator = raw.indexOf(',')
        if (separator < 1) return null
        val name = raw.substring(0, separator).trim()
        if (name.isEmpty() || name.startsWith('#') || name.contains("://") || name.any { Character.isISOControl(it) })
            return null
        return name to raw.substring(separator + 1).trim()
    }

    fun parse(content: String, inheritedCatchup: LiveCatchup? = null): PlaylistResponse {
        validateSize(content)
        val channels = mutableListOf<Channel>()
        var name: String? = null
        var group = "Uncategorized"
        var logo: String? = null
        var tvgId: String? = null
        var tvgName: String? = null
        var number: String? = null
        var mediaHeaders = emptyMap<String,String>()
        var hlsHint = false
        var declaredDrm = false
        var globalCatchup: LiveCatchup? = null
        var epgSuggestion: String? = null
        var guideHeaderSeen = false
        var catchup: LiveCatchup? = null
        var usedDescriptor = false
        fun resetDescriptor() {
            name = null
            group = "Uncategorized"
            logo = null
            tvgId = null
            tvgName = null
            number = null
            catchup = null
            usedDescriptor = false
        }
        var lines = 0
        // A UTF-8 signature is metadata only at the very start, not part of a URL.
        content.removePrefix("\uFEFF").lineSequence().forEach { raw ->
            lines++
            if (lines > MAX_LINES) fail("Too many lines")
            val line = raw.trim()
            val bareHeader = if ('=' in line) bareStreamHeaders[line.substringBefore('=').lowercase()] else null
            when {
                line.startsWith("#EXTM3U", ignoreCase = true) -> {
                    if (usedDescriptor) resetDescriptor()
                    globalCatchup = m3uCatchup(attributes(line))
                    if (!guideHeaderSeen) {
                        guideHeaderSeen = true
                        epgSuggestion = declaredGuide(line)
                    }
                }
                line.startsWith("#EXTINF", ignoreCase = true) -> {
                    if (usedDescriptor) resetDescriptor()
                    val end = metadataEnd(line)
                    val attrs = attributes(line.substring(0, end))
                    catchup = m3uCatchup(attrs)
                    name = end.takeIf { it < line.length }?.let { line.substring(it + 1).trim() }?.takeIf { it.isNotEmpty() }
                        ?: attrs["tvg-name"]?.takeIf { it.isNotBlank() } ?: "Unnamed"
                    group = attrs["group-title"]?.takeIf { it.isNotBlank() } ?: group
                    logo = attrs["tvg-logo"]?.takeIf { safeHttpUri(it) != null }
                    tvgId = attrs["tvg-id"]?.takeIf { it.isNotBlank() }
                    tvgName = epgAlias(attrs["tvg-name"])
                    number = channelNumber(attrs["tvg-chno"])
                    attrs["http-user-agent"]?.let { mediaHeaders = mediaHeaders + ("User-Agent" to it) }
                }
                line.startsWith("#EXTGRP:", ignoreCase = true) -> {
                    if (usedDescriptor) resetDescriptor()
                    group = line.substringAfter(":").trim().ifBlank { "Uncategorized" }
                }
                // FongMi's Settings consume playback options per stream URL.
                bareHeader != null -> {
                    val value = line.substringAfter('=').trim().removeSurrounding("\"")
                    // These are the same standard fields as VLC options; no arbitrary
                    // header names or new credential handling are enabled.
                    if (value.isNotEmpty()) mediaHeaders = mediaHeaders + (bareHeader to value)
                }
                line.startsWith("format=", ignoreCase = true) ->
                    hlsHint = isDeclaredLiveHls(line.substringAfter('='))
                line.startsWith("#KODIPROP:", ignoreCase = true) -> {
                    val option = line.substringAfter(':')
                    when (option.substringBefore('=').trim().lowercase()) {
                        "inputstream.adaptive.manifest_type" -> hlsHint = isDeclaredLiveHls(option.substringAfter('=', ""))
                        "inputstream.adaptive.license_type", "inputstream.adaptive.license_key",
                        "inputstream.adaptive.drm", "inputstream.adaptive.drm_legacy" -> declaredDrm = true
                    }
                }
                line.startsWith("#EXTVLCOPT:",true) -> {
                    val option = line.substringAfter(":"); val field = option.substringBefore('=').lowercase()
                    val key = mapOf("http-user-agent" to "User-Agent","http-referrer" to "Referer","http-origin" to "Origin","http-cookie" to "Cookie")[field]
                    if (key != null) mediaHeaders = mediaHeaders + (key to option.substringAfter('=',"").trim())
                }
                line.startsWith("#EXTHTTP:",true) -> {
                    val node = runCatching { com.fasterxml.jackson.module.kotlin.jacksonObjectMapper().readTree(line.substringAfter(':')) }.getOrNull()
                    if (node?.isObject == true) mediaHeaders = mediaHeaders + node.fields().asSequence().associate { it.key to it.value.asText() }
                }
                line.isEmpty() || line.startsWith("#") -> Unit
                else -> {
                    val stream = line.substringBefore('|')
                    val extra = LiveHeaders.inline(line.substringAfter('|',""))
                    val uri = safeHttpUri(stream)
                    if (uri != null) {
                        if (channels.size >= MAX_CHANNELS) fail("Too many channels")
                        channels += Channel(name?.take(200) ?: (uri.host ?: "Stream"),
                            stream, group.take(100), logo, tvgId?.take(150), (mediaHeaders + extra).also { ProviderTransport.validateHeaders(it) }, catchup = catchup ?: globalCatchup ?: inheritedCatchup ?: LiveReplay.pltvCatchup(stream), tvgName = tvgName, channelNumber = number,
                            hlsHint = true.takeIf { hlsHint && !declaredDrm })
                    }
                    // A named EXTINF can describe several consecutive stream URLs.
                    // Request headers are consumed per URL, never inherited by an alternate.
                    if (uri != null && name != null) usedDescriptor = true else resetDescriptor()
                    mediaHeaders = emptyMap()
                    hlsHint = false
                    declaredDrm = false
                }
            }
        }
        return PlaylistResponse(channels, epgSuggestion = epgSuggestion.takeIf { channels.isNotEmpty() })
    }
}

@Service
class ConfigInspector(private val mapper: ObjectMapper) {
    fun inspect(content: String): ConfigPreviewResponse {
        validateSize(content)
        val root = try { mapper.readTree(content) } catch (_: Exception) { fail("Invalid JSON configuration") }
        if (root == null || !root.isObject) fail("Expected JSON object")
        val sites = root.path("sites")
        val lives = root.path("lives")
        if (!sites.isMissingNode && !sites.isArray) fail("sites must be an array")
        if (!lives.isMissingNode && !lives.isArray) fail("lives must be an array")
        val preview = sites.take(1000).filter { it.isObject }.map {
            SitePreview(it.path("key").asText("").take(200), it.path("name").asText("").take(200),
                if (it.path("type").isInt) it.path("type").asInt() else null)
        }
        return ConfigPreviewResponse(
            spiderDeclared = root.path("spider").asText("").isNotBlank(),
            sites = preview,
            liveGroupCount = if (lives.isArray) lives.size() else 0
        )
    }
}

private fun validateSize(content: String) {
    if (content.isBlank() || content.length > PlaylistParser.MAX_CHARS ||
        content.toByteArray(Charsets.UTF_8).size > PlaylistParser.MAX_CHARS) {
        fail("Text must be 1..1048576 UTF-8 bytes")
    }
}

private fun fail(message: String): Nothing = throw ResponseStatusException(HttpStatus.BAD_REQUEST, message)

@RestController
@RequestMapping("/api/v1")
class ImportController(private val playlists: PlaylistParser, private val configs: ConfigInspector) {
    @GetMapping("/health")
    fun health() = mapOf("status" to "ok", "service" to "tv-next-api")

    @PostMapping("/playlists/parse")
    fun parsePlaylist(@RequestBody request: TextImportRequest) = playlists.parseImport(request.content)

    @PostMapping("/configs/inspect")
    fun inspectConfig(@RequestBody request: TextImportRequest) = configs.inspect(request.content)
}

@RestControllerAdvice
class ApiErrorHandler {
    @ExceptionHandler(ResponseStatusException::class)
    fun handle(error: ResponseStatusException): ResponseEntity<Map<String, String>> =
        ResponseEntity.status(error.statusCode).body(mapOf("error" to (error.reason ?: "Request rejected")))

    @ExceptionHandler(org.springframework.http.converter.HttpMessageNotReadableException::class)
    fun malformed(): ResponseEntity<Map<String, String>> =
        ResponseEntity.status(HttpStatus.BAD_REQUEST).body(mapOf("error" to "Invalid request JSON"))
}

@Configuration
class ApiCors : WebMvcConfigurer {
    override fun addCorsMappings(registry: CorsRegistry) {
        val origins = System.getenv("TV_NEXT_CORS_ALLOWED_ORIGINS")
            ?.split(",")?.map { it.trim() }
            ?.filter { it.startsWith("http://") || it.startsWith("https://") }
            ?.takeIf { it.isNotEmpty() }
            ?: listOf("http://localhost:5173", "http://127.0.0.1:5173")
        registry.addMapping("/api/**").allowedOrigins(*origins.toTypedArray())
            .allowedMethods("GET", "HEAD", "POST", "OPTIONS").allowedHeaders("Content-Type", "Authorization", "Range").exposedHeaders("X-Request-Id", "Content-Length", "Content-Range", "Accept-Ranges")
    }
}
