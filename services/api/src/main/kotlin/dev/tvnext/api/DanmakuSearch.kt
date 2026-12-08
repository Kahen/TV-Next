package dev.tvnext.api

import com.fasterxml.jackson.databind.DeserializationFeature
import com.fasterxml.jackson.databind.ObjectMapper
import java.net.URI
import java.net.URLEncoder
import java.security.MessageDigest
import java.util.HexFormat
import org.springframework.beans.factory.annotation.Value
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController
import org.springframework.web.server.ResponseStatusException

data class DanmakuSearchRequest(val name: String = "", val episode: String = "", val providerId: String? = null)
data class DanmakuSearchMatch(val name: String, val url: String)

@Service
class DanmakuSearch(
    private val transport: ProviderTransport,
    mapper: ObjectMapper,
    @Value("\${TV_NEXT_DANMAKU_API:}") configuredEndpoint: String,
    @Value("\${TV_NEXT_DANMAKU_SUBSCRIPTION_APIS:}") approvedEndpoints: String = "",
) {
    private data class Endpoint(val template: String, val endpoint: URI) {
        val templateGet = "{name}" in template || "{episode}" in template
    }

    private val reader = mapper.reader().with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS)
    private val fallback = configuredEndpoint.trim().takeIf { it.isNotEmpty() }?.let(::parseEndpoint)
    private val approvedById = approved(approvedEndpoints)
    private val approvedByTemplate = approvedById.entries.associate { (id, endpoint) -> endpoint.template to id }

    // Merely loading a subscription never causes an outbound danmaku request.
    // Only exact, operator-configured templates can yield a selectable ID.
    internal fun approvedProviderId(declared: String): String? =
        if (declared.length <= 4096) approvedByTemplate[declared.trim()] else null

    private fun approved(value: String): Map<String, Endpoint> {
        if (value.isBlank()) return emptyMap()
        require(value.length <= 65_536) { "Danmaku allowlist is too large" }
        val entries = try { reader.readTree(value) } catch (_: Exception) {
            throw IllegalArgumentException("Invalid danmaku allowlist")
        }
        require(entries != null && entries.isArray && entries.size() <= 16) { "Invalid danmaku allowlist" }
        return entries.associate { entry ->
            require(entry.isTextual) { "Invalid danmaku allowlist template" }
            val template = entry.asText().trim()
            require(template.length in 1..4096) { "Invalid danmaku allowlist template" }
            val digest = MessageDigest.getInstance("SHA-256").digest(template.toByteArray(Charsets.UTF_8))
            HexFormat.of().formatHex(digest) to parseEndpoint(template)
        }
    }

    private fun parseEndpoint(template: String): Endpoint {
        // Substitution is only allowed in the query. Neither the client nor a
        // subscription can change an operator-configured authority or route.
        val base = template.substringBefore('?')
        require('{' !in base && '}' !in base) { "Danmaku API placeholders must be in the query" }
        val uri = try {
            Subscriptions.httpUri(template.replace("{name}", "name").replace("{episode}", "episode"))
        } catch (_: ResponseStatusException) {
            throw IllegalArgumentException("Invalid configured danmaku API")
        }
        return Endpoint(template, uri)
    }

    fun search(request: DanmakuSearchRequest): List<DanmakuSearchMatch> {
        val selected = if (request.providerId == null) fallback else {
            // A stale or invalid selection must not send title/episode to a different provider.
            val id = request.providerId
            if (id.length != 64) unknownProvider()
            approvedById[id] ?: unknownProvider()
        }
        val endpoint = selected ?: throw ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "No danmaku API configured")
        val name = bounded(request.name, required = true)
        val episode = bounded(request.episode, required = false)
        val encodedName = encode(name)
        val encodedEpisode = encode(episode)
        val response = if (endpoint.templateGet) {
            val uri = Subscriptions.httpUri(endpoint.template.replace("{name}", encodedName).replace("{episode}", encodedEpisode))
            transport.requestWithoutRedirects(uri)
        } else {
            transport.requestWithoutRedirects(endpoint.endpoint, "name=$encodedName&episode=$encodedEpisode")
        }
        val array = try {
            reader.readTree(response)
        } catch (_: Exception) {
            invalidResponse()
        }
        if (array == null || !array.isArray || array.size() > 200) invalidResponse()
        val seen = mutableSetOf<URI>()
        return array.asSequence().mapIndexedNotNull { index, item ->
            val url = item.get("url")?.takeIf { it.isTextual }?.asText()?.takeIf { it.isNotEmpty() }
                ?: return@mapIndexedNotNull null
            val uri = try { Subscriptions.httpUri(url) } catch (_: ResponseStatusException) { return@mapIndexedNotNull null }
            if (!seen.add(uri)) return@mapIndexedNotNull null
            val label = item.get("name")?.takeIf { it.isTextual }?.asText()
                ?.filterNot { it.isISOControl() }?.trim()?.take(150)?.ifBlank { null }
                ?: "弹幕源 ${index + 1}"
            DanmakuSearchMatch(label, uri.toString())
        }.take(50).toList()
    }

    private fun bounded(value: String, required: Boolean): String {
        val trimmed = value.trim()
        if (value.length > 160 || value.any { it.isISOControl() } || (required && trimmed.isEmpty())) {
            throw ResponseStatusException(HttpStatus.BAD_REQUEST, "Invalid danmaku search title or episode")
        }
        return trimmed
    }

    private fun encode(value: String): String = URLEncoder.encode(value, Charsets.UTF_8).replace("+", "%20")
    private fun unknownProvider(): Nothing =
        throw ResponseStatusException(HttpStatus.BAD_REQUEST, "Unknown approved danmaku provider")
    private fun invalidResponse(): Nothing =
        throw ResponseStatusException(HttpStatus.BAD_GATEWAY, "Invalid danmaku search response")
}

@RestController
@RequestMapping("/api/v1/danmaku")
class DanmakuSearchController(private val provider: DanmakuSearch) {
    @PostMapping("/search")
    fun search(@RequestBody request: DanmakuSearchRequest) = provider.search(request)
}
