# TVBox / FongMi compatibility implementation

Reference source: [Kahen/TV release 0af3b31a1783b8fa4f0ce12e52ac9fad78ddfb1e](https://github.com/Kahen/TV/tree/0af3b31a1783b8fa4f0ce12e52ac9fad78ddfb1e). GPL-3.0 attribution is retained in NOTICE.md and LICENSE.md. These are implementation statuses, not physical-device acceptance.

| Original source | TV-Next implementation | Covered semantics |
| --- | --- | --- |
| api/Decoder.java | Subscriptions.kt | JSON, eight-character `**` Base64 wrapper, `2423` AES-CBC envelope, relative resource paths |
| api/config/VodConfig.java | Subscriptions.kt; SubscriptionBrowser/Section | `sites`, `urls` multi-depot selection, `spider`, unknown fields preserved |
| bean/Site.java; gson/ExtAdapter.java | Subscriptions.kt | default type 0; searchable/quickSearch/changeable defaults; hide; structured/string ext; per-site jar/global spider inheritance |
| api/SiteApi.java | SubscribedProvider.kt | type 0 XML `videolist`; type 1/2 JSON `detail`; type 4 `filter`, `extend`, category URL-safe base64 `ext`, `play`/`flag`; search `wd`/`quick`, page 1 omission; original query string retained |
| bean/Result.java; bean/Vod.java | XmlVodAdapter.kt; MediaProvider.kt | XML categories/video/dl/dd; JSON class/list/vod_*; lines and episodes; remote pagination is not applied twice |
| bean/Flag.java; gson/DanmakuAdapter.java | SubscribedProvider.kt | opaque type 4 playback IDs (including cloud share/file IDs); string/array/encoded-array danmaku sources; subtitles; playback headers |
| bean/DanmakuData.java | Web/Swift DanmakuParser | XML `p` fields in seconds, RGB color, modes 1/4/5/6, entity decoding; bounded dandanplay JSON extension |

Both clients have subscription URL/paste inputs and original site selection. Web also has bounded concurrent cross-site search with cancellation. iOS uses the same server contract. Cookie/Authorization and other private playback headers are excluded from local snapshots. Web may retain User-Agent, Referer and Origin; a restored channel that required private headers asks for subscription reload.

## Network behavior

The server pins a validated DNS answer to each socket, verifies TLS hostname/SNI, revalidates and pins up to three redirects (stripping custom headers across origins and denying cross-origin POST replay/HTTPS downgrade), limits concurrent calls to 8, connect/read timeouts to 3 seconds and response wall time to 8 seconds (DNS lookup is OS-managed). Bodies are limited to 1 MiB compressed and decoded UTF-8; gzip is bounded. Hop-by-hop headers, Host overrides and CR/LF injection are rejected. Streaming media bytes do not go through this text transport.

Private-address destinations are denied by default. For your own LAN OpenList/provider service, explicitly set `TV_NEXT_LAN_ORIGINS` to exact origins such as `http://192.168.2.10:5244`. Each socket remains DNS-pinned. Only site-local LAN addresses are permitted by this opt-in; loopback, link-local/metadata and multicast stay denied. Do not expose these development services publicly without authentication/TLS deployment controls.

## Cloud drives

Web and native iOS AList/OpenList browsing uses the project's native `POST api/fs/list` and `POST api/fs/get` operations with user-provided session/API token, folder password and page. Tokens are kept only in UI/request memory and can be cleared with Disconnect. The returned signed/raw URL is used for playback. `fs/get.header` is presentation HTML and is deliberately never interpreted as a media HTTP header. AList/OpenList upstream API reference: [OpenListTeam/OpenList server/handles/fsread.go](https://github.com/OpenListTeam/OpenList/blob/main/server/handles/fsread.go).

Aliyun/Alipan, Quark, UC, 115 and other original TVBox cloud providers commonly live in external type 3 Spider code, rather than this TV Android host. Their metadata and opaque IDs must be retained. This change supports their HTTP type 4 counterparts; it does **not** claim direct cloud login, QR/OAuth, share-password flows or Android type 3 execution. No fabricated successful provider compatibility results are recorded.

## Explicit pending compatibility

- Full Android type 3 JAR/QuickJS/Python compatibility and actual provider corpus. The Docker isolation harness remains fixture-only; a separate, default-off [Android Spider bridge](ANDROID_SPIDER_BRIDGE.md) now maps approved stateless `csp_*` media methods to the original Android test-session API, with real ARM-host acceptance pending.
- WebView/sniffing parser chains and non-HTTP protocols remain unsupported. The bounded, operator-approved JSON parser options are described below.
- Authenticated Web/iOS media relay supports header-dependent HTTP byte ranges and HLS child playlists/segments/AES-128 identity keys. See [MEDIA_RELAY.md](MEDIA_RELAY.md) for limits, including redirects, opaque resource IDs and credential scope. Cross-origin headers are intentionally stripped. DASH, DRM, continuous raw live transport and oversized non-range responses remain unsupported.
- Long-tail live replay templates and interactive login/QR action workflows. The authenticated timeshift Result and bounded programme catchup subset is implemented; see [LIVE_REPLAY.md](LIVE_REPLAY.md). Client category filters retain original key/name/init/value(n,v) semantics; single-object/list maps are normalized, defaults apply at category changes and selected values survive pagination. Live TXT/M3U/nested JSON and external references, per-channel headers and type 4 folder navigation are implemented; HTTP actions return data without executing arbitrary UI instructions.
- ASS styling, automatic danmaku search endpoints and native PiP subtitle/danmaku composition.

Synthetic protocol tests are derived from these source paths. Real cloud accounts, original external Spider artifacts and physical iPhone/iPad playback still require separate evidence. P1–P6 are not all complete.

Original player mapping: `player/exo/ExoMediaSourceFactory.java` calls `setDefaultRequestProperties` on its HTTP data source. TV-Next retains those playback-result headers and applies them on the server for original-origin media requests; Apple/browser players receive registered capability URLs instead of being given private HTTP headers. This is an HTTP/HLS subset, not a port of Android ExoPlayer.

Filter source mapping: original `gson/FilterAdapter.java`, `bean/Filter.java` and `bean/Value.java`. JVM normalization, Web controls and native Codable/default selections use a shared synthetic golden fixture. Category values remain opaque; type 1 uses JSON `f`, type 4 uses original URL-safe Base64 `ext`.

Live replay mapping (2026-10-28): original FongMi/TV `123cc086159b0f13bf54bdf64bacbc259ca47c88`, `bean/Timeshift.java`, `player/TimeshiftPlayback.java`, `bean/Catchup.java`, `bean/Channel.java`, `api/parser/LiveParser.java` → `LiveReplay.kt`, M3U/live normalization, Web/native replay controls and historical XMLTV. Timeshift RPC resolution is separate from Catchup media URL formatting; original millisecond bounds and zero sentinel are preserved. The explicit supported subset and exclusions are documented in LIVE_REPLAY.md.

### Explicit HLS playback format on Web

[Android Result and PlaySpec](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/media/PlaySpec.java#L61-L66)
carry the provider's format to the media engine. The TV-Next API exposes a
boolean hint for direct type 3/4 results with a recognized HLS MIME type
(`application/vnd.apple.mpegurl`, `application/x-mpegurl`, or either
`audio/` equivalent). Web can play these HLS manifests even without a
`.m3u8` path. Newly recognized extensionless streams that need custom
headers still require the authenticated relay. The hint is not stored in the
library, does not carry from parser or DRM results, and does not override the
format of a resolved replay. This does not add DASH or native format overrides.

### Approved JSON parsers (type 1)

An operator can set `TV_NEXT_SUBSCRIPTION_JSON_PARSERS` to a JSON array of up to 16 authorized HTTPS prefixes, with the last query parameter reserved for the page address, e.g. `["https://parser.example/resolve?url="]`. Nothing is enabled by default. A type 3/4 playback result with `parse: 1` or `jx: 1` and `playUrl: "parse:name"` can use exactly one matching subscription `parses` entry with numeric `type: 1` and an exactly approved URL. Alternatively, `playUrl: "json:<prefix>"` selects the exact same operator-approved prefix directly, still requiring the parse flag. The API encodes the HTTPS page address as one parameter, then accepts a direct HTTP(S) URL from the root `url` or `data.url`. The request uses bounded DNS-pinned transport without redirects or forwarding any site, playback, or parser headers. Only HTTPS page URLs on the exact parser origin are accepted. No parser/result headers reach the returned media URL. It is a single step, not chained parsers, DRM, or WebView sniffing.

For type 0 (XML) and types 1/2 (JSON), an explicit site-level `playUrl` of
`parse:name` or `json:<prefix>` uses the same approved type-1 parser. This
matches where [Android SiteApi reads the selector](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/api/SiteApi.java#L239-L246).
No extra player operation is sent to the legacy site, and no provider headers
are carried into the parser or the resolved media. Legacy sites without an
explicit selector keep direct playback; unknown selectors, WebView and other
parser types remain unsupported.

For a type 3/4 result that explicitly selects a named parser with declaration type 4,
`TV_NEXT_SUBSCRIPTION_JSON_FALLBACK=true` (default `false`) enables a JSON-only
subset of FongMi's [SuperParse](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/parse/ParseJob.java#L149-L177).
It prefers type-1 entries with the selected flag when any are declared, then
tries up to three distinct exact allowlisted same-origin prefixes in declaration
order and under the existing playback deadline. This is sequential rather than
FongMi's parallel race. It does not execute WebView, extension parsers, or
another selector from a response. Direct parsers are unchanged.

Separately, an operator can set `TV_NEXT_SUBSCRIPTION_JSON_DEFAULT=true` (default `false`). A type 3/4 result with no `playUrl` selector can then use the subscription’s **first** parser declaration if it has `jx: 1`, or if it has `parse: 1` and its result flag (falling back to the selected line when absent or empty) exactly matches a subscription `flags` entry. Matching a flag alone never sends a request to a parser. The first entry can be an approved same-origin type-1 prefix, or a type-4 group only when both default selection and JSON fallback are enabled. An unsupported first entry never falls through to a different default. Explicit selectors take precedence. This does not implement per-user parser selection, flag-only parsing, or the flag-based WebView path.

### Live subscription text files

The [original TV TXT reader](https://github.com/Kahen/TV/blob/018138e6b524e86033d6b9994264f87e8539539b/app/src/main/java/com/fongmi/android/tv/api/parser/LiveParser.java#L136-L156)
uses `name,#genre#` group rows and `#`-separated channel lines. TV-Next
accepts a leading UTF-8 BOM before selecting the format, including in a
playlist fetched from a live configuration. A group row must contain the
marker as the complete value (case-insensitive); URLs separated by `#`
remain in their current group. Existing transport and header validation apply.
