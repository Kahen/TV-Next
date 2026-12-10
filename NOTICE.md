TV-Next includes compatibility work adapted from FongMi/TV and Kahen/TV, licensed under GPL-3.0.
Reference: Kahen/TV release commit 0af3b31a1783b8fa4f0ce12e52ac9fad78ddfb1e.
Copyright remains with the original contributors. See LICENSE.md.

Subscriptions.kt ports Decoder, Site and ExtAdapter semantics to Kotlin without Android dependencies.
Provider operation mapping follows SiteApi. Danmaku metadata follows DanmakuAdapter/DanmakuData.
This notice does not claim ownership of third-party Spider plugins, media or cloud-drive services.

The approved JVM contract in services/spider-runtime/jvm-spider/api adapts the
media-method signatures from FongMi/TV commit
123cc086159b0f13bf54bdf64bacbc259ca47c88 (GPL-3.0). Its provider fixtures are
original TV-Next-owned test sources, not redistributed external Spider packages.

The Web client uses qrcode-generator 2.0.4, copyright Kazuhiko Arase (MIT).
Its license is shipped with the Web build in public/licenses/qrcode-generator.txt.
