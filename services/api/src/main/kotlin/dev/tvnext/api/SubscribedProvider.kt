package dev.tvnext.api

import com.fasterxml.jackson.databind.JsonNode
import com.fasterxml.jackson.databind.ObjectMapper
import com.fasterxml.jackson.databind.node.ObjectNode
import java.net.URI
import java.net.URLEncoder
import java.util.Base64
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.*
import org.springframework.web.server.ResponseStatusException

data class SiteRequest(val content: String = "", val url: String = "", val siteKey: String = "", val categoryId: String? = null,
    val query: String? = null, val vodId: String? = null, val page: Int = 1, val lineIndex: Int = 0,
    val episodeIndex: Int = 0, val action: String? = null, val filters: Map<String, String> = emptyMap(), val quick: Boolean = false, val bypassCache: Boolean = false,
    val quality: PlaybackQuality? = null)
internal data class SelectedSubscriptionEpisode(val name: String, val line: String, val target: String)
data class ProviderPage(val categories: List<MediaCategory>, val items: List<MediaItem>, val total: Int, val page: Int,
    val pageSize: Int, val hasMore: Boolean, val provider: String, val filters: JsonNode)

/** Original SiteApi type 0/1/2/4 request conventions, not a new subscription schema. */
@Service
class SubscribedProvider(private val subscriptions: Subscriptions, private val mapper: ObjectMapper,
    private val parser: StaticFongMiProvider, private val transport: ProviderTransport, private val xml: XmlVodAdapter,
    private val androidSpider: AndroidSpiderBridge? = null,
    private val jsonParser: SubscriptionJsonParser? = null) {
    fun requiresAuthentication(r: SiteRequest): Boolean = r.content.isNotBlank() && subscriptions.site(r.content,r.url,r.siteKey).path("type").asInt() == 3
    fun page(op: String, r: SiteRequest): ProviderPage {
        val site = site(r)
        val root = fetch(site, op, r)
        val data = parser.read(root.toString(), site.path("type").asInt() in setOf(3,4), true)
        val total = root.path("total").asText().toIntOrNull()?.coerceIn(0, 10_000_000) ?: data.entries.size
        val size=root.path("limit").asText().toIntOrNull()?.takeIf { it>0 }?.coerceAtMost(2000) ?: data.entries.size.coerceAtLeast(1)
        val pages = root.path("pagecount").asText().toIntOrNull()?.takeIf { it>0 } ?: ((total+size-1)/size).coerceAtLeast(1)
        val allowed = site.path("categories").map { it.asText() }
        val categories = if (allowed.isEmpty()) data.categories else data.categories.filter { it.name in allowed }.ifEmpty { data.categories }
        return ProviderPage(categories, data.entries.map { it.item }, total, r.page,
            size, r.page < pages,
            r.siteKey, SubscriptionFilters.normalize(root.path("filters"),mapper))
    }
    fun detail(r: SiteRequest): MediaDetail {
        val site = site(r)
        val data = parser.read(fetch(site, "detail", r).toString(), site.path("type").asInt() in setOf(3,4), true)
        return parser.detail(data, MediaQuery(vodId = r.vodId)).copy(provider = r.siteKey)
    }
    fun play(r: SiteRequest): MediaPlayback {
        val site = site(r)
        val type = site.path("type").asInt()
        val spiderPlayback = type == 3 || type == 4
        if (r.quality != null && (!spiderPlayback || r.quality.index !in 0 until 32 ||
                    qualityName(r.quality.name) != r.quality.name)) reject("Invalid playback quality")
        val headers = header(site.path("header"))
        val deadline = System.nanoTime() + 15_000_000_000L
        val (selected, playerResult) = if (type == 3) {
            val vodId = r.vodId?.takeIf { it.isNotBlank() } ?: reject("Missing Spider request argument")
            val bridge = androidSpider
                ?: reject("This site requires a server Spider adapter", HttpStatus.UNPROCESSABLE_ENTITY)
            bridge.playEpisode(SpiderSpec.from(site, flags=site.path("__spiderFlags")), vodId, deadline) {
                selectEpisode(it, type, r)
            }
        } else {
            selectEpisode(fetch(site, "detail", r, deadline=deadline), type, r) to null
        }
        val (episodeName, lineName, target) = selected
        if (!spiderPlayback) {
            // Legacy XML/JSON sites put the selector on the site, not in playerContent.
            val configuredSelector = site.path("playUrl")
            if (!configuredSelector.isMissingNode && !configuredSelector.isNull) {
                val selector = configuredSelector.textValue() ?: unsupportedParser()
                if (selector.isNotBlank()) {
                    val resolved = resolveExplicitParser(selector, site, target, deadline)
                    return MediaPlayback(resolved, episodeName, lineName, r.siteKey, emptyMap())
                }
            }
            Subscriptions.httpUri(target)
            return MediaPlayback(target, episodeName, lineName, r.siteKey, headers)
        }
        val root = playerResult ?: fetch(site, "play", r, mapOf("play" to target, "flag" to lineName),deadline)
        val rawSelector = root.path("playUrl")
        val parseSelector = rawSelector.asText("")
        val namedParser = parseSelector.startsWith("parse:")
        val inlineParser = parseSelector.startsWith("json:")
        val hasNoSelector = rawSelector.isMissingNode || rawSelector.isNull || rawSelector.textValue() == ""
        val jx = root.path("jx")
        // FongMi selects its default parser for a matching subscription flag.
        // Keep an explicit parse request mandatory for this server-side subset.
        val defaultParser = hasNoSelector && (jx.asText() == "1" ||
            (root.path("parse").asText() == "1" &&
                (jx.isMissingNode || jx.isNull || jx.asText() == "0") &&
                matchesSubscriptionParserFlag(root.path("flag"), lineName, site.path("__spiderFlags"))))
        val usesJsonParser = namedParser || inlineParser || defaultParser
        val urls = root.path("url")
        val defaultIndex = if (urls.isObject) urls.path("position").asInt(0) else 0
        val directQuality = hasNoSelector && !usesJsonParser &&
            directFlag(root.path("parse")) && directFlag(jx) && !root.hasNonNull("drm")
        val choices = if (directQuality) playbackQualities(urls) else emptyList()
        val selectedIndex = r.quality?.let { quality ->
            if (quality !in choices) reject("Playback quality is unavailable or has changed", HttpStatus.UNPROCESSABLE_ENTITY)
            quality.index
        } ?: defaultIndex
        val resultUrl = playbackUrl(urls, selectedIndex)
        val activeUrl = if (usesJsonParser) {
            if (root.path("parse").asText() != "1" && root.path("jx").asText() != "1")
                reject("JSON parser requires an explicit parse flag", HttpStatus.UNPROCESSABLE_ENTITY)
            if (root.hasNonNull("drm")) reject("Parser cannot resolve protected playback", HttpStatus.UNPROCESSABLE_ENTITY)
            val parserFlag = root.path("flag").textValue()?.takeIf { it.isNotBlank() } ?: lineName
            if (defaultParser) (jsonParser ?: unsupportedParser())
                .resolveDefault(site.path("__subscriptionParses"), resultUrl, deadline, parserFlag)
            else resolveExplicitParser(parseSelector, site, resultUrl, deadline, parserFlag)
        } else {
            if (root.path("parse").asInt(0) != 0 || root.path("jx").asInt(0) == 1 || parseSelector.isNotBlank())
                reject("Playback requires an unsupported parser or WebView", HttpStatus.UNPROCESSABLE_ENTITY)
            Subscriptions.httpUri(resultUrl)
            resultUrl
        }
        val resultHeaders = if (!usesJsonParser) header(root.path("header")).ifEmpty { headers } else emptyMap()
        return MediaPlayback(activeUrl, episodeName, lineName, r.siteKey, resultHeaders,
            resources(root.path("subs")), resources(root.path("danmaku")), LiveReplay.timeshift(root.path("timeshift"), mapper),
            ProviderSkipSegments.normalize(root.path("skips")), choices,
            selectedIndex.takeIf { index -> choices.any { it.index == index } },
            hlsHint = true.takeIf { !usesJsonParser && !root.hasNonNull("drm") && isHlsMimeType(root.path("format").textValue()) })
    }

    private fun selectEpisode(root: JsonNode, type: Int, r: SiteRequest): SelectedSubscriptionEpisode {
        val data = parser.read(root.toString(), type in setOf(3,4), true)
        val entry = data.entries.firstOrNull { it.item.id == r.vodId } ?: reject("Unknown video", HttpStatus.NOT_FOUND)
        val line = entry.lines.getOrNull(r.lineIndex) ?: reject("Invalid lineIndex")
        val episode = line.episodes.getOrNull(r.episodeIndex) ?: reject("Invalid episodeIndex")
        val target = entry.urls.getOrNull(r.lineIndex)?.getOrNull(r.episodeIndex)
            ?: reject("Unsupported episode", HttpStatus.UNPROCESSABLE_ENTITY)
        return SelectedSubscriptionEpisode(episode.name, line.name, target)
    }

    private fun resolveExplicitParser(selector: String, site: JsonNode, target: String, deadline: Long, flag: String? = null): String {
        val resolver = jsonParser ?: unsupportedParser()
        return when {
            selector.startsWith("parse:") -> resolver.resolve(selector.removePrefix("parse:"), site.path("__subscriptionParses"), target, deadline, flag)
            selector.startsWith("json:") -> resolver.resolveInline(selector.removePrefix("json:"), target, deadline)
            else -> unsupportedParser()
        }
    }

    private fun unsupportedParser(): Nothing =
        reject("Playback requires an unsupported parser or WebView", HttpStatus.UNPROCESSABLE_ENTITY)

    private fun playbackUrl(node: JsonNode, index: Int): String = when {
        index < 0 -> ""
        node.isTextual && index == 0 -> node.asText()
        node.isArray && index < node.size() / 2 -> node.get(index * 2 + 1)?.asText().orEmpty()
        node.isObject -> node.path("values").get(index)?.path("v")?.asText().orEmpty()
        else -> ""
    }

    private fun directFlag(node: JsonNode): Boolean = node.isMissingNode || node.isNull || node.asText() == "0"

    private fun qualityName(raw: String): String? = raw.trim().takeIf {
        it.isNotEmpty() && it.length <= 80 && it.none(Char::isISOControl)
    }

    private fun playbackQualities(node: JsonNode): List<PlaybackQuality> {
        val count = when {
            node.isArray -> node.size() / 2
            node.isObject && node.path("values").isArray -> node.path("values").size()
            else -> 0
        }
        if (count !in 2..32) return emptyList()
        val safe = (0 until count).mapNotNull { index ->
            val row = if (node.isArray) node.path(index * 2) else node.path("values").path(index).path("n")
            val name = row.textValue()?.let(::qualityName) ?: return@mapNotNull null
            val url = playbackUrl(node, index)
            if (runCatching { Subscriptions.httpUri(url) }.isFailure) return@mapNotNull null
            PlaybackQuality(index, name)
        }
        val counts = safe.groupingBy { it.name }.eachCount()
        return safe.filter { counts[it.name] == 1 }.takeIf { it.size >= 2 }.orEmpty()
    }

    fun action(r: SiteRequest): JsonNode {
        val site = site(r)
        if (site.path("type").asInt() != 4) reject("Only HTTP Spider actions are supported",HttpStatus.UNPROCESSABLE_ENTITY)
        val address = r.action?.takeIf { it.isNotBlank() } ?: reject("action required")
        return try { mapper.readTree(transport.get(Subscriptions.httpUri(address))) }
            catch (e: ResponseStatusException) { throw e } catch (_: Exception) { reject("Invalid action response",HttpStatus.BAD_GATEWAY) }
    }
    internal fun params(type: Int, op: String, r: SiteRequest, ext: String): Map<String, String> {
        val p = linkedMapOf<String, String>()
        when (op) {
            "home" -> if (type == 4) p["filter"] = "true"
            "category" -> {
                p["ac"] = if (type == 0) "videolist" else "detail"
                p["t"] = r.categoryId?.takeIf { it.isNotBlank() } ?: reject("categoryId required")
                p["pg"] = r.page.toString()
                if (type == 1 && r.filters.isNotEmpty()) p["f"] = mapper.writeValueAsString(r.filters)
                if (type == 4) p["ext"] = Base64.getUrlEncoder().encodeToString(mapper.writeValueAsBytes(r.filters))
            }
            "detail" -> { p["ac"] = if (type == 0) "videolist" else "detail"; p["ids"] = r.vodId?.takeIf { it.isNotBlank() } ?: reject("vodId required") }
            "search" -> {
                p["wd"] = r.query?.trim()?.takeIf { it.isNotEmpty() } ?: reject("query required")
                p["quick"] = r.quick.toString(); p["extend"] = ""
                if (r.page != 1) p["pg"] = r.page.toString()
            }
        }
        if (ext.isNotBlank() && (op != "home" || type == 4)) p["extend"] = ext
        return p
    }
    private fun matchesSubscriptionParserFlag(resultFlag: JsonNode, lineFlag: String, flags: JsonNode): Boolean {
        if (!flags.isArray || flags.size() !in 1..256) return false
        val flag = when {
            resultFlag.isMissingNode || resultFlag.isNull || resultFlag.textValue() == "" -> lineFlag
            resultFlag.isTextual -> resultFlag.textValue()
            else -> return false
        }
        return flag.isNotBlank() && flag.length <= 200 && flags.any { it.textValue() == flag }
    }

    private fun site(r: SiteRequest): JsonNode {
        if (r.content.isBlank() || r.page !in 1..1000 || (r.query?.length ?: 0) > 120 || (r.vodId?.length ?: 0) > 16384 ||
            (r.categoryId?.length ?: 0) > 4096 || r.filters.size > 30 || r.filters.any { it.key.length > 100 || it.value.length > 1000 }) reject("Invalid site request")
        val site = subscriptions.site(r.content, r.url, r.siteKey)
        if (site.path("type").asInt(0) !in setOf(0, 1, 2, 3, 4)) reject("This site requires a server Spider adapter", HttpStatus.UNPROCESSABLE_ENTITY)
        return site
    }
    private fun fetch(site: JsonNode, op: String, r: SiteRequest, extra: Map<String, String> = emptyMap(), deadline: Long = Long.MAX_VALUE): JsonNode {
        val type = site.path("type").asInt(0)
        if (type == 3) {
            if (op == "category" && r.categoryId.isNullOrBlank() || op == "search" && r.query.isNullOrBlank() || op == "detail" && r.vodId.isNullOrBlank()) reject("Missing Spider request argument")
            return androidSpider?.invoke(SpiderSpec.from(site,flags=site.path("__spiderFlags")),op,r,extra,deadline)
                ?: reject("This site requires a server Spider adapter",HttpStatus.UNPROCESSABLE_ENTITY)
        }
        var ext = site.path("ext").let { if (it.isContainerNode) it.toString() else it.asText("") }
        if (type == 4 && ext.startsWith("http")) ext = transport.get(Subscriptions.httpUri(ext))
        val p = params(type, op, r, ext) + extra
        val endpoint = Subscriptions.httpUri(site.path("api").asText())
        val body = p.entries.joinToString("&") { URLEncoder.encode(it.key, Charsets.UTF_8) + "=" + URLEncoder.encode(it.value, Charsets.UTF_8) }
        val post = ext.length > 1000 && (op != "home" || type == 4)
        val url = if (post || body.isEmpty()) endpoint else URI(endpoint.toString() + (if (endpoint.rawQuery == null) "?" else "&") + body)
        val text = transport.get(url, header(site.path("header")), if (post) body else null)
        val root = try { if (type == 0) xml.parse(text) else mapper.readTree(text) }
            catch (e: ResponseStatusException) { throw e } catch (_: Exception) { reject("Invalid provider response", HttpStatus.BAD_GATEWAY) }
        if (root == null || !root.isObject) reject("Invalid provider object", HttpStatus.BAD_GATEWAY)
        return root
    }
    private fun header(raw: JsonNode): Map<String, String> {
        val node = if (raw.isTextual) runCatching { mapper.readTree(raw.asText()) }.getOrNull() else raw
        val map = if (node?.isObject == true) node.fields().asSequence().associate { it.key to it.value.asText() } else emptyMap()
        ProviderTransport.validateHeaders(map)
        return map
    }
    private fun resources(raw: JsonNode): List<PlaybackResource> {
        val node = if (raw.isTextual && raw.asText().trim().startsWith("[")) runCatching { mapper.readTree(raw.asText()) }.getOrNull() ?: raw else raw
        if (node.isTextual) return runCatching { Subscriptions.httpUri(node.asText()); listOf(PlaybackResource("Default", node.asText())) }.getOrDefault(emptyList())
        return node.takeIf { it.isArray }?.take(30)?.mapNotNull {
            val url = it.path("url").asText("")
            if (runCatching { Subscriptions.httpUri(url) }.isFailure) null else PlaybackResource(it.path("name").asText("Default").take(200), url, it.path("lang").asText("").ifBlank { null })
        }.orEmpty()
    }
    private fun reject(message: String, status: HttpStatus = HttpStatus.BAD_REQUEST): Nothing = throw ResponseStatusException(status, message)
}
@RestController
@RequestMapping("/api/v1/subscriptions")
class SubscribedProviderController(private val gateway: ProviderGateway) {
    @PostMapping("/action") fun action(@RequestBody r: SiteRequest,@RequestHeader("Authorization",required=false) auth: String?)=gateway.action(r,auth)
    @PostMapping("/home") fun home(@RequestBody r: SiteRequest,@RequestHeader("Authorization",required=false) auth: String?)=gateway.page("home",r,auth)
    @PostMapping("/category") fun category(@RequestBody r: SiteRequest,@RequestHeader("Authorization",required=false) auth: String?)=gateway.page("category",r,auth)
    @PostMapping("/search") fun search(@RequestBody r: SiteRequest,@RequestHeader("Authorization",required=false) auth: String?)=gateway.page("search",r,auth)
    @PostMapping("/detail") fun detail(@RequestBody r: SiteRequest,@RequestHeader("Authorization",required=false) auth: String?)=gateway.detail(r,auth)
    @PostMapping("/play") fun play(@RequestBody r: SiteRequest,@RequestHeader("Authorization",required=false) auth: String?)=gateway.play(r,auth)
}
