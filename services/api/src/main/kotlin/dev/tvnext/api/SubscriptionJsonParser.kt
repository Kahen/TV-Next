package dev.tvnext.api

import com.fasterxml.jackson.databind.DeserializationFeature
import com.fasterxml.jackson.databind.JsonNode
import com.fasterxml.jackson.databind.ObjectMapper
import java.net.URI
import java.net.URLEncoder
import org.springframework.beans.factory.annotation.Value
import org.springframework.http.HttpStatus
import org.springframework.stereotype.Component
import org.springframework.web.server.ResponseStatusException

/** One approved FongMi type-1 step; no fallback or WebView. */
@Component
class SubscriptionJsonParser(
    private val mapper: ObjectMapper,
    private val transport: ProviderTransport,
    @Value("\${TV_NEXT_SUBSCRIPTION_JSON_PARSERS:}") allowlist: String = "",
    @Value("\${TV_NEXT_SUBSCRIPTION_JSON_DEFAULT:false}") private val allowDefault: Boolean = false
) {
    private val prefixes: Set<String> = if (allowlist.isBlank()) emptySet() else {
        require(allowlist.length <= 16_384) { "JSON parser allowlist too large" }
        val root = mapper.reader().with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS).readTree(allowlist)
        require(root != null && root.isArray && root.size() <= 16 && root.all { it.isTextual }) {
            "Expected up to 16 approved HTTPS JSON parser prefixes"
        }
        root.map { node ->
            val prefix = node.textValue()
            val uri = Subscriptions.httpUri(prefix)
            require(prefix.length <= 1024 && uri.scheme == "https" &&
                uri.rawQuery.orEmpty().substringAfterLast('&').matches(Regex("[A-Za-z0-9_.-]{1,40}="))) {
                "JSON parser prefix must end with an empty URL query parameter"
            }
            prefix
        }.toSet()
    }

    fun resolve(name: String, parsers: JsonNode, target: String, deadline: Long): String {
        if (name.isBlank() || name.length > 100 || prefixes.isEmpty() || !parsers.isArray || parsers.size() > 64) unsupported()
        val matching = parsers.filter { it.isObject && it.path("name").textValue() == name }
        return resolveEntry(matching.singleOrNull() ?: unsupported(), target, deadline)
    }

    fun resolveDefault(parsers: JsonNode, target: String, deadline: Long): String {
        if (!allowDefault || !parsers.isArray || parsers.size() !in 1..64) unsupported()
        // FongMi's initial selection is the first declaration. Never scan later entries.
        return resolveEntry(parsers[0], target, deadline)
    }

    private fun resolveEntry(parse: JsonNode, target: String, deadline: Long): String {
        val type = parse.path("type")
        if (!type.isIntegralNumber || !type.canConvertToInt() || type.intValue() != 1) unsupported()
        val prefix = parse.path("url").textValue() ?: unsupported()
        return resolvePrefix(prefix, target, deadline)
    }

    // FongMi allows a direct prefix in Result.playUrl, not just a named entry.
    // It has exactly the same approval, origin and transport rules.
    fun resolveInline(prefix: String, target: String, deadline: Long): String =
        resolvePrefix(prefix, target, deadline)

    private fun resolvePrefix(prefix: String, target: String, deadline: Long): String {
        if (prefix !in prefixes) unsupported()
        val destination = Subscriptions.httpUri(prefix)
        val page = Subscriptions.httpUri(target)
        // An approved parser may see only its own origin's page URLs.
        if (mediaOrigin(page) != mediaOrigin(destination)) unsupported()
        val request = Subscriptions.httpUri(prefix + URLEncoder.encode(page.toASCIIString(), Charsets.UTF_8))
        val json = transport.getParserJson(request, deadline)
        val result = try { mapper.reader().with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS).readTree(json) }
            catch (_: Exception) { badResult() }
        if (result == null || !result.isObject || needsAnotherStep(result)) badResult()
        val data = result.path("data")
        if (data.isObject && needsAnotherStep(data)) badResult()
        val url = result.path("url").textValue()?.takeIf(String::isNotBlank)
            ?: data.path("url").textValue()?.takeIf(String::isNotBlank) ?: badResult()
        Subscriptions.httpUri(url)
        return url
    }

    private fun needsAnotherStep(result: JsonNode) =
        listOf("parse", "jx").any { result.hasNonNull(it) && result.path(it).asText() != "0" } ||
            result.hasNonNull("playUrl") && !(result.path("playUrl").isTextual && result.path("playUrl").asText().isBlank()) ||
            result.hasNonNull("drm")

    private fun unsupported(): Nothing =
        throw ResponseStatusException(HttpStatus.UNPROCESSABLE_ENTITY, "Playback requires an unsupported or unapproved parser")
    private fun badResult(): Nothing =
        throw ResponseStatusException(HttpStatus.BAD_GATEWAY, "Invalid JSON parser result")
}
