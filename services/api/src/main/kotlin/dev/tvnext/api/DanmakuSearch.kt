package dev.tvnext.api

import com.fasterxml.jackson.databind.DeserializationFeature
import com.fasterxml.jackson.databind.ObjectMapper
import java.net.URI
import java.net.URLEncoder
import org.springframework.beans.factory.annotation.Value
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Service
import org.springframework.web.bind.annotation.PostMapping
import org.springframework.web.bind.annotation.RequestBody
import org.springframework.web.bind.annotation.RequestMapping
import org.springframework.web.bind.annotation.RestController
import org.springframework.web.server.ResponseStatusException

data class DanmakuSearchRequest(val name: String = "", val episode: String = "")
data class DanmakuSearchMatch(val name: String, val url: String)

@Service
class DanmakuSearch(
    private val transport: ProviderTransport,
    mapper: ObjectMapper,
    @Value("\${TV_NEXT_DANMAKU_API:}") configuredEndpoint: String,
) {
    private val template = configuredEndpoint.trim()
    private val templateGet = "{name}" in template || "{episode}" in template
    private val fixedEndpoint = if (template.isEmpty()) null else {
        // Substitution is only allowed in the query. Neither the client nor a
        // subscription can change the configured authority or route.
        val base = template.substringBefore('?')
        require('{' !in base && '}' !in base) { "Danmaku API placeholders must be in the query" }
        try {
            Subscriptions.httpUri(template.replace("{name}", "name").replace("{episode}", "episode"))
        } catch (_: ResponseStatusException) {
            throw IllegalArgumentException("Invalid configured danmaku API")
        }
    }
    private val reader = mapper.reader().with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS)

    fun search(request: DanmakuSearchRequest): List<DanmakuSearchMatch> {
        val endpoint = fixedEndpoint ?: throw ResponseStatusException(HttpStatus.SERVICE_UNAVAILABLE, "No danmaku API configured")
        val name = bounded(request.name, required = true)
        val episode = bounded(request.episode, required = false)
        val encodedName = encode(name)
        val encodedEpisode = encode(episode)
        val response = if (templateGet) {
            val uri = Subscriptions.httpUri(template.replace("{name}", encodedName).replace("{episode}", encodedEpisode))
            transport.requestWithoutRedirects(uri)
        } else {
            transport.requestWithoutRedirects(endpoint, "name=$encodedName&episode=$encodedEpisode")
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
    private fun invalidResponse(): Nothing =
        throw ResponseStatusException(HttpStatus.BAD_GATEWAY, "Invalid danmaku search response")
}

@RestController
@RequestMapping("/api/v1/danmaku")
class DanmakuSearchController(private val provider: DanmakuSearch) {
    @PostMapping("/search")
    fun search(@RequestBody request: DanmakuSearchRequest) = provider.search(request)
}
