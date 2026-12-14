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

/** Approved FongMi JSON parsing; no WebView or execution of supplied code. */
@Component
class SubscriptionJsonParser(
    private val mapper: ObjectMapper,
    private val transport: ProviderTransport,
    @Value("\${TV_NEXT_SUBSCRIPTION_JSON_PARSERS:}") allowlist: String = "",
    @Value("\${TV_NEXT_SUBSCRIPTION_JSON_DEFAULT:false}") private val allowDefault: Boolean = false,
    @Value("\${TV_NEXT_SUBSCRIPTION_JSON_FALLBACK:false}") private val allowFallback: Boolean = false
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

    fun resolve(name: String, parsers: JsonNode, target: String, deadline: Long, flag: String? = null): String {
        if (name.isBlank() || name.length > 100 || prefixes.isEmpty() || !parsers.isArray || parsers.size() > 64) unsupported()
        val matching = parsers.filter { it.isObject && it.path("name").textValue() == name }
        return resolveSelection(matching.singleOrNull() ?: unsupported(), parsers, target, deadline, flag)
    }

    fun resolveDefault(parsers: JsonNode, target: String, deadline: Long, flag: String): String {
        if (!allowDefault || !parsers.isArray || parsers.size() !in 1..64) unsupported()
        // FongMi starts with the first declaration; never infer a different default.
        return resolveSelection(parsers[0], parsers, target, deadline, flag)
    }

    private fun resolveSelection(selected: JsonNode, parsers: JsonNode, target: String, deadline: Long, flag: String?): String =
        if (parserType(selected) == 4 && allowFallback && flag != null) resolveCandidates(parsers, target, deadline, flag)
        else resolveEntry(selected, target, deadline)

    private fun resolveEntry(parse: JsonNode, target: String, deadline: Long): String {
        if (parserType(parse) != 1) unsupported()
        val prefix = parse.path("url").textValue() ?: unsupported()
        return resolvePrefix(prefix, target, deadline)
    }

    private fun parserType(parse: JsonNode): Int? =
        parse.path("type").takeIf { it.isIntegralNumber && it.canConvertToInt() }?.intValue()

    private fun resolveCandidates(parsers: JsonNode, target: String, deadline: Long, flag: String): String {
        val page = Subscriptions.httpUri(target)
        val json = parsers.filter { parserType(it) == 1 }
        val matching = json.filter { parser ->
            val flags = parser.path("ext").path("flag")
            flag.isNotBlank() && flags.isArray && flags.any { it.textValue() == flag }
        }
        // FongMi prioritizes flag matches. Do not widen that set if they lack approval.
        val approved = matching.ifEmpty { json }.mapNotNull { it.path("url").textValue() }
            .filter { it in prefixes && mediaOrigin(Subscriptions.httpUri(it)) == mediaOrigin(page) }
            .distinct().take(3)
        if (approved.isEmpty()) unsupported()
        for (prefix in approved) {
            if (Thread.currentThread().isInterrupted || System.nanoTime() >= deadline)
                throw ResponseStatusException(HttpStatus.GATEWAY_TIMEOUT, "JSON parser deadline exceeded")
            val request = parserRequest(prefix, page)
            val response = try { transport.getParserJson(request, deadline) }
            catch (e: ResponseStatusException) {
                if (e.statusCode.value() !in setOf(502, 504)) throw e
                continue
            }
            // Only empty direct results or network failure fall through. Never follow a
            // returned parser selector, WebView URL or DRM declaration.
            readDirectResult(response)?.let { return it }
        }
        badResult()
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
        val request = parserRequest(prefix, page)
        return readDirectResult(transport.getParserJson(request, deadline)) ?: badResult()
    }

    private fun parserRequest(prefix: String, page: URI): URI =
        Subscriptions.httpUri(prefix + URLEncoder.encode(page.toASCIIString(), Charsets.UTF_8))

    private fun readDirectResult(json: String): String? {
        val result = try { mapper.reader().with(DeserializationFeature.FAIL_ON_TRAILING_TOKENS).readTree(json) }
            catch (_: Exception) { badResult() }
        if (result == null || !result.isObject || needsAnotherStep(result)) badResult()
        val data = result.path("data")
        if (data.isObject && needsAnotherStep(data)) badResult()
        val url = result.path("url").textValue()?.takeIf(String::isNotBlank)
            ?: data.path("url").textValue()?.takeIf(String::isNotBlank) ?: return null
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
