package dev.tvnext.api

import com.fasterxml.jackson.module.kotlin.jacksonObjectMapper
import kotlin.test.Test
import kotlin.test.assertEquals

class SubscriptionDanmakuFlagTest {
    @Test fun normalizesSiteOptOutWithoutChangingTheConfig() {
        val mapper = jacksonObjectMapper()
        val original = """{"sites":[
            {"key":"default","type":4},
            {"key":"null","type":4,"danmaku":null},
            {"key":"disabled","type":4,"danmaku":0},
            {"key":"enabled","type":4,"danmaku":1}
        ]}"""
        val result = Subscriptions(mapper, ProviderTransport()).load(SubscriptionRequest(original))
        assertEquals(listOf(true, true, false, true), result.sites.map { it.danmakuSearch })
        assertEquals(mapper.readTree(original), mapper.readTree(result.content))
    }
}
