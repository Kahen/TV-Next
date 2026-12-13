package dev.tvnext.api

private val hlsMimeTypes = setOf(
    "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl"
)

internal fun isHlsMimeType(value: String?): Boolean =
    value?.trim()?.lowercase() in hlsMimeTypes

internal fun isDeclaredLiveHls(value: String?): Boolean =
    value?.trim().equals("hls", ignoreCase = true) || isHlsMimeType(value)
