package dev.tvnext.api

private val hlsMimeTypes = setOf(
    "application/vnd.apple.mpegurl", "application/x-mpegurl", "audio/mpegurl", "audio/x-mpegurl"
)

internal fun isHlsMimeType(value: String?): Boolean =
    value?.trim()?.lowercase() in hlsMimeTypes
