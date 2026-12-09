package dev.tvnext.api

import com.fasterxml.jackson.annotation.JsonInclude
import com.fasterxml.jackson.databind.JsonNode
import com.fasterxml.jackson.databind.ObjectMapper
import com.fasterxml.jackson.databind.node.ObjectNode
import com.fasterxml.jackson.databind.node.ArrayNode
import com.fasterxml.jackson.core.json.JsonReadFeature
import com.fasterxml.jackson.databind.DeserializationFeature
import java.net.IDN
import java.net.URI
import java.util.Base64
import javax.crypto.Cipher
import javax.crypto.spec.IvParameterSpec
import javax.crypto.spec.SecretKeySpec
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.*
import org.springframework.web.server.ResponseStatusException

data class SubscriptionRequest(val content: String = "", val url: String = "")
data class SubscriptionSite(val key: String, val name: String, val type: Int, val api: String, val ext: String,
    val jar: String, val searchable: Boolean, val quickSearch: Boolean, val changeable: Boolean,
    val hidden: Boolean, val categories: List<String>, val support: String, val danmakuSearch: Boolean = true)
data class SubscriptionDepot(val name: String, val url: String)
data class SubscriptionDocument(val content: String, val url: String, val sites: List<SubscriptionSite>,
    val depots: List<SubscriptionDepot>, val liveCount: Int, val warnings: List<String>,
    @get:JsonInclude(JsonInclude.Include.NON_NULL) val danmakuProviderId: String? = null)

/** Port of Decoder/VodConfig/Site/ExtAdapter semantics from Kahen/TV release 0af3b31 (GPL-3.0). */
@Service
class Subscriptions(private val mapper: ObjectMapper, private val transport: ProviderTransport,
    private val spiderPolicy: SpiderPolicy = SpiderPolicy(), private val danmakuSearch: DanmakuSearch? = null) {
    // Upstream Gson accepts comments. Keep this compatibility local to subscription
    // documents: authentication, RPC and other JSON endpoints remain strict.
    private val configReader = mapper.reader()
        .with(JsonReadFeature.ALLOW_JAVA_COMMENTS.mappedFeature())
        .with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS)
    fun load(request: SubscriptionRequest): SubscriptionDocument {
        var base = request.url.takeIf { it.isNotBlank() }?.let { httpUri(it) }
        val text = if (request.content.isNotBlank()) request.content else {
            if (base == null) bad("Provide subscription URL or content")
            val fetched=transport.getDocument(base)
            base=fetched.uri
            fetched.content
        }
        val root = try { configReader.readTree(decode(text)) } catch (e: ResponseStatusException) { throw e }
            catch (_: Exception) { bad("Invalid subscription JSON") }
        if (root == null || !root.isObject) bad("Expected subscription object")
        if (root.has("msg")) bad(root.path("msg").asText("Subscription returned an error").take(200))
        resolveNode(root, base)
        val warnings = mutableListOf<String>()
        val spider = root.path("spider").asText("")
        if (spider.length > 8192) bad("Spider reference exceeds limit")
        val keys = mutableSetOf<String>()
        if (root.path("sites").size() > 1000 || root.path("urls").size() > 100) bad("Subscription exceeds limits")
        val sites = root.path("sites").takeIf { it.isArray }?.mapNotNull { node ->
            val key = node.path("key").asText("")
            if (key.isBlank() || !keys.add(key)) return@mapNotNull null
            if (key.length > 200 || node.path("api").asText("").length > 4096 || node.path("jar").asText("").length > 8192) bad("Site field exceeds limit")
            val type = node.path("type").asInt(0)
            val ext = node.path("ext").let { if (it.isObject || it.isArray) it.toString() else it.asText("").trim() }
            SubscriptionSite(key.take(200), node.path("name").asText(key).take(200), type, node.path("api").asText(""), ext,
                node.path("jar").asText("").ifBlank { spider }, node.path("searchable").asInt(1) == 1,
                node.path("quickSearch").asInt(1) == 1, node.path("changeable").asInt(1) == 1,
                node.path("hide").asInt(0) == 1, node.path("categories").take(100).map { it.asText().take(150) },
                when(type) { 0 -> "xml-api"; 1, 2 -> "json-api"; 4 -> "http-spider"; 3 -> if (spiderPolicy.allows(SpiderSpec.from(node,spider,root.path("flags")))) "android-spider" else "requires-spider-runtime"; else -> "unsupported-type" },
                node.path("danmaku").asInt(1) != 0)
        }.orEmpty()
        if (sites.any { it.type == 3 && it.support != "android-spider" }) warnings += "Type 3 requires an administrator-approved server Spider runtime; metadata import does not execute its JAR/JS/Python."
        if (sites.any { it.support == "android-spider" }) warnings += "Approved Spider sites use a separate experimental Android host and require a signed-in device; stateless HTTP(S) results only."
        if (root.has("parses")) warnings += "Only explicitly named, administrator-approved JSON parsers are supported; Android WebView sniffing needs an adapter."
        val depots = root.path("urls").takeIf { it.isArray }?.mapNotNull {
            val url = it.path("url").asText("")
            if (runCatching { httpUri(url) }.isFailure) null else SubscriptionDepot(it.path("name").asText(url).take(200), url)
        }.orEmpty()
        val danmakuProviderId = root.path("danmaku").takeIf { it.isTextual }
            ?.asText()?.let { danmakuSearch?.approvedProviderId(it) }
        val document = SubscriptionDocument(root.toString(), base?.toString().orEmpty(), sites, depots,
            root.path("lives").takeIf { it.isArray }?.size() ?: 0, warnings, danmakuProviderId)
        if (mapper.writeValueAsBytes(document).size > 3_145_728) bad("Normalized subscription response exceeds 3 MiB")
        return document
    }
    fun site(content: String, base: String, key: String): JsonNode {
        val doc = load(SubscriptionRequest(content, base))
        val root = mapper.readTree(doc.content)
        val site = root.path("sites").firstOrNull { it.path("key").asText() == key }
            ?: throw ResponseStatusException(HttpStatus.NOT_FOUND, "Unknown subscription site")
        return site.deepCopy<ObjectNode>().apply {
            if (path("jar").asText("").isBlank()) put("jar",root.path("spider").asText(""))
            set<JsonNode>("__spiderFlags",root.path("flags"))
            set<JsonNode>("__subscriptionParses",root.path("parses"))
        }
    }
    internal fun decode(raw: String): String {
        if (raw.toByteArray(Charsets.UTF_8).size > 1_048_576) bad("Subscription exceeds 1 MiB")
        var data = raw.trim().removePrefix("\uFEFF")
        if (data.startsWith("{")) return data
        val marker = Regex("[A-Za-z0-9]{8}\\*\\*").find(data)
        if (marker != null) data = try {
            val payload = data.substring(marker.range.last + 1).replace(Regex("[\\t\\r\\n ]"), "")
            Charsets.UTF_8.newDecoder().decode(java.nio.ByteBuffer.wrap(Base64.getDecoder().decode(payload))).toString()
        }
            catch (_: Exception) { bad("Invalid subscription base64") }
        if (data.startsWith("2423")) data = try {
            val hex = data.replace(Regex("\\s+"), "")
            require(hex.length % 2 == 0)
            val decoded = String(hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray(), Charsets.UTF_8).lowercase()
            val key = decoded.substringAfter("$#").substringBefore("#$").also { require(it.length <= 16) }.padEnd(16, '0')
            val iv = decoded.takeLast(13).padEnd(16, '0')
            val cipherHex = hex.substring(hex.indexOf("2324") + 4, hex.length - 26)
            val cipher = Cipher.getInstance("AES/CBC/PKCS5Padding")
            cipher.init(Cipher.DECRYPT_MODE, SecretKeySpec(key.toByteArray(Charsets.UTF_8), "AES"), IvParameterSpec(iv.toByteArray(Charsets.UTF_8)))
            String(cipher.doFinal(cipherHex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()), Charsets.UTF_8)
        } catch (_: Exception) { bad("Invalid encrypted subscription") }
        if (data.toByteArray(Charsets.UTF_8).size > 1_048_576) bad("Decoded subscription exceeds limit")
        return data
    }
    private fun resolveNode(node: JsonNode, base: URI?, depth: Int = 0) {
        if (depth > 40) bad("Subscription nesting limit")
        when {
            node.isObject -> (node as ObjectNode).fields().asSequence().toList().forEach { (key, value) ->
                // Search endpoints are exact absolute declarations, not resolved media URLs.
                if (depth == 0 && key == "danmaku") return@forEach
                if (value.isTextual && base != null && value.asText().let { it.startsWith("./") || it.startsWith("../") || it.startsWith("//") })
                    node.put(key, base.resolve(value.asText()).toString())
                else resolveNode(value, base, depth + 1)
            }
            node.isArray -> (node as ArrayNode).forEachIndexed { index, value ->
                if (value.isTextual && base != null && value.asText().let { it.startsWith("./") || it.startsWith("../") || it.startsWith("//") })
                    node.set(index,mapper.nodeFactory.textNode(base.resolve(value.asText()).toString()))
                else resolveNode(value,base,depth+1)
            }
        }
    }
    companion object {
        internal fun httpUri(value: String): URI {
            val uri = runCatching { URI(value) }.getOrElse { bad("Invalid HTTP(S) address") }
            val scheme = uri.scheme?.lowercase()
            val authority = uri.rawAuthority ?: bad("Invalid HTTP(S) address")
            if (value.toByteArray(Charsets.UTF_8).size > 4096 || value.any { it.code <= 32 || it.code == 127 || it == '\\' } ||
                scheme !in setOf("http", "https") || uri.isOpaque || uri.rawFragment != null ||
                authority.any { it == '@' || it == '%' }) bad("Invalid HTTP(S) address")
            // URI.host is null for Unicode DNS names. Normalize the authority only;
            // preserve the raw path/query (including signed query parameters).
            val ascii = if (authority.startsWith("[")) authority else runCatching {
                val parts = authority.split(':')
                require(parts.size in 1..2 && parts[0].isNotEmpty())
                IDN.toASCII(parts[0], IDN.USE_STD3_ASCII_RULES).lowercase() +
                    if (parts.size == 2) ":" + parts[1].also { require(it.isNotEmpty()) } else ""
            }.getOrElse { bad("Invalid HTTP(S) address") }
            val normalized = runCatching {
                URI("$scheme://$ascii${uri.rawPath.orEmpty()}${uri.rawQuery?.let { "?$it" }.orEmpty()}").parseServerAuthority()
            }.getOrElse { bad("Invalid HTTP(S) address") }
            if (normalized.host.isNullOrBlank() || normalized.rawUserInfo != null ||
                normalized.port !in -1..65535 || normalized.port == 0) bad("Invalid HTTP(S) address")
            return normalized
        }
        private fun bad(message: String): Nothing = throw ResponseStatusException(HttpStatus.BAD_REQUEST, message)
    }
}
@RestController
@RequestMapping("/api/v1/subscriptions")
class SubscriptionController(private val subscriptions: Subscriptions) {
    @PostMapping("/load") fun load(@RequestBody r: SubscriptionRequest) = subscriptions.load(r)
}
