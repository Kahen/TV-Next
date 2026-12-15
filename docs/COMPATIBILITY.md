# Compatibility matrix — 2026-11-04

“Implemented subset” means source and owned-fixture automation exist. It does not mean every provider, codec or physical Apple device is supported. Current source inventory and exact automated evidence: [IMPLEMENTATION_STATUS.md](IMPLEMENTATION_STATUS.md). P1 physical/installed-PWA acceptance remains [#38](https://github.com/Kahen/TV-Next/issues/38); P2–P6 remain open.

| Feature | Web/PWA | iPhone/iPad | Server/runtime |
| --- | --- | --- | --- |
| MP4/HLS and local media | Browser native/MSE/hls.js; CORS/codec dependent; ephemeral local blob | AVPlayer; coordinated Files import into bounded private staging cache | Optional authenticated HTTP/HLS relay |
| Favorites/history/resume/import/export | Implemented subset | Implemented subset | Opt-in account-scoped revision-CAS library sync |
| Fullscreen/PiP/speed | Browser APIs with unsupported feedback | Native fullscreen, AVKit PiP and rate selection | N/A |
| Background/AirPlay | Browser/platform dependent | Opt-in background audio, system controls and AirPlay route picker; physical behavior pending | N/A |
| PWA offline | Installed shell/static resources only; no offline streaming | Native app | No API/media service-worker cache |
| FongMi subscriptions/catalogs | Type 0/1/2/4 home/category/filters/search/detail/episodes/lines | Same protocol subset; optional subscription URL in device-only Keychain | Bounded source-derived decoding/HTTP provider operations; not arbitrary Spider execution |
| Cross-site search | Bounded concurrent search, cancellation and partial failure | Additionally failed-only retry preserving original query/provider boundary, clipping and empty-result feedback | Per-device provider health/search cache |
| Live and XMLTV | M3U/TXT/JSON live channels, guide/feeds and bounded replay | Native live/guide/feed/replay controls | XXE-safe bounded XMLTV/XMLTV.gz feeds, scheduler/cache and replay resolution |
| Audio/embedded subtitles | Platform-native controls; explicit per-title preference parity remains | AVPlayer track/off selection, unique full-identity preferences and per-title forget | N/A |
| External SRT/VTT/ASS/SSA | Text-only cues with -10..+10 s offset | Text overlay, up to four overlapping cues; Files UTF-8/UTF-16 and explicit GB18030; subscription captions | Bounded subscription text-resource retrieval |
| Styled ASS/fonts/karaoke | Not implemented | Not implemented; external overlays are not composited into system PiP | N/A |
| Danmaku | Bounded parser/timeline overlay and settings | Bounded XML/JSON parser/overlay, persisted display settings and nested-XML ownership regression | Subscription resource retrieval |
| Intro/outro | No equivalent saved-marker feature | Manual provider opening/middle/ending skips and per-title user markers with opt-in automatic skipping; source-driven automatic policy/detection remains pending | N/A |
| Playback diagnostics | Browser error reporting | Private codec/dimensions/audio/buffer/timeline/error metadata; actual hardware-decoder selection not exposed | Private diagnostics/metrics |
| AList/OpenList | Read-only listing/folder/media selection | Read-only listing/folder/media selection | Bounded adapter/opaque IDs; no direct cloud QR/OAuth login |
| WebDAV | No dedicated client | Bounded read-only Depth:1, root/parent/refresh/filter/sort, size/date metadata; in-memory HTTPS Basic credentials | Existing authenticated relay used for protected media |
| DLNA | No dedicated controller | Manual private-LAN AVTransport/UPnP-description subset: play/pause/resume/stop/state/position/seek; physical renderer matrix pending | No renderer discovery service |
| SSDP discovery | Not implemented | Dormant parser/UDP/resolver with owned fixtures; production UI stays manual pending multicast entitlement/provisioning/discovery UI/device verification | N/A |
| SMB | No dedicated client | User-selected media/caption import from shares connected in Apple Files; no native directory browser or direct remote streaming | No SMB adapter |
| Offline media | Shell only | Foreground direct unauthenticated files, persistent completed copies and deletion; no HLS/DRM/background/resume | No offline/transcoding job service |
| Java/JAR Spider | Never executed in client | Never executed in client | Actual owned pure-JVM JAR loader with original media signatures in OS sandbox; external registry/dispatcher/corpus/egress remain pending |
| JS/QuickJS/Python Spider | Never executed in client | Never executed in client | Bundled Node/Python fixture workers only; real adapters/dependencies remain pending |
| Android DEX/JNI Spider | Optional bridge capability UI | Optional bridge capability UI | Administrator-bound separate Android host bridge; actual ARM plugin/media validation pending |
| Accounts/remote/sync | Pairing and opt-in sync/remote controls | Pairing and opt-in sync/remote controls | Hashed device tokens/revocation, ACL, WebSocket tickets, bounded relay; real remote-NAS review pending |
| Transcoding | Not implemented | Not implemented | Resource-limited sidecar remains planned |
| Distribution | Unsigned candidate build | Unsigned simulator tests; no signed IPA/TestFlight acceptance | Linux amd64 candidate images/JAR, source/checksums/SBOM and host/Docker JAR equality; no full signed release claim |

For original Android semantics and exact references, see [UPSTREAM_COMPATIBILITY.md](UPSTREAM_COMPATIBILITY.md), [LIVE_REPLAY.md](LIVE_REPLAY.md) and [PURE_JVM_SPIDER.md](PURE_JVM_SPIDER.md). Importing a subscription or passing an owned fixture is not proof that its external Spider/streams execute successfully.

### Other sources for the same title (Web, iPhone and iPad)
From a title's detail page, **查找其他同名站源** performs a bounded, explicit
search of other eligible subscription sites. Hidden, unsupported,
non-searchable, quick-search-disabled and non-changeable sites are excluded;
approved Android sites still require a signed-in device. Only exact title
matches that are neither folders nor actions appear. Discovery leaves playback alone; the user explicitly opens a result and chooses an episode. This is the
manual discovery portion of [the original fallback policy](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/playback/vod/VodFallbackPolicy.java#L75-L105),
with the [original site quick-search eligibility](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/model/SiteViewModel.java#L125-L131).
This uses the existing search API, not the Spider quick-call argument or
automatic switch-on-error behavior.

### Try the next subscription line after resolver failure (Web, iPhone and iPad)
The explicit **解析失败时尝试下一条线路** switch is off initially and resets
when loading a subscription. It tries at most one later line of the same
site when the playback resolver returns HTTP 502 or 504 and the site permits
switching. Only a unique playable same-name episode is eligible. Cancellation,
HTTP authorization errors and browser decoding errors do not trigger a retry.
This is a limited port of the original [line-first fallback policy](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/playback/vod/VodFallbackPolicy.java#L60-L73),
not automatic cross-site switching.
