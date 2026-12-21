# Live timeshift and programme catchup

Reference: **FongMi/TV `123cc086159b0f13bf54bdf64bacbc259ca47c88`**, inspected on 2026-10-28:

- [bean/Timeshift.java](https://github.com/FongMi/TV/blob/123cc086159b0f13bf54bdf64bacbc259ca47c88/app/src/main/java/com/fongmi/android/tv/bean/Timeshift.java): `{url,start,window}`, case-insensitive `{time}`/`%7Btime%7D`, Unix **milliseconds**, lower bound `max(start, now-window)`.
- [player/TimeshiftPlayback.java](https://github.com/FongMi/TV/blob/123cc086159b0f13bf54bdf64bacbc259ca47c88/app/src/main/java/com/fongmi/android/tv/player/TimeshiftPlayback.java): seek fetches a **Result JSON**, validates direct playback, replaces the playing source only after resolution; zero is the return-to-live sentinel.
- [bean/Catchup.java](https://github.com/FongMi/TV/blob/123cc086159b0f13bf54bdf64bacbc259ca47c88/app/src/main/java/com/fongmi/android/tv/bean/Catchup.java): distinct programme start/end templates, default/append, optional URL replacement, epoch seconds and explicit UTC date formats.
- [bean/Channel.java](https://github.com/FongMi/TV/blob/123cc086159b0f13bf54bdf64bacbc259ca47c88/app/src/main/java/com/fongmi/android/tv/bean/Channel.java) and [api/parser/LiveParser.java](https://github.com/FongMi/TV/blob/123cc086159b0f13bf54bdf64bacbc259ca47c88/app/src/main/java/com/fongmi/android/tv/api/parser/LiveParser.java): live-to-channel and global-to-M3U-entry catchup inheritance; channel-local declaration takes priority.

## Usage

Reload the subscription or import M3U after updating. Replay metadata is deliberately memory-only. Log into the family server on the client.

On Web/iOS, a playing source with valid `timeshift` displays a local date/time picker, the provider's current range, **播放所选时间**, **回到直播**, cancellation and failure feedback. Each selection is revalidated using the server clock. An expired, future, negative or invalid selection never silently clamps into a different programme. New requests invalidate old ones; a late returned capability is closed. Provider resolution failures leave the current playback unchanged. A later media decode/transport failure is still a player error.

XMLTV guide requests accept `pastHours: 0..168` (default zero for existing callers). Both clients request seven days and render up to the latest **40 completed programmes per channel** already present in the imported/cached XML. A **回看** button appears for channels with catchup metadata; it sends programme start/end separately from generic timeshift. No archive is fabricated or downloaded by selecting the guide. Feed refresh preserves the original bounded XMLTV transport and cache limits.

## API and supported subset

`POST /api/v1/subscriptions/replay`, device Bearer authorization required **before any provider I/O**:

```json
{
  "channel": {
    "name": "Owned live fixture", "group": "Live", "url": "https://example.org/live.m3u8",
    "timeshift": {"url": "https://example.org/seek?time={time}", "start": 1792915200000, "window": 3600000}
  },
  "time": 0,
  "timezone": "Asia/Shanghai"
}
```

Timeshift requires a past positive provider start, positive window, valid HTTP(S) template and `time == 0` or `max(start,now-window) <= time <= now`. RPC responses support a direct HTTP(S) `url`, an optional object/JSON-string `header`, and no `parse`/`jx`/`playUrl`/DRM/provider-error requirements. In addition to strings, [FongMi's URL adapter](https://github.com/FongMi/TV/blob/8ab53f37d25cdd6307f28b5fc86a3f459d6e763e/app/src/main/java/com/fongmi/android/tv/gson/UrlAdapter.java#L15-L24) allows alternating name/URL arrays (select the first pair) and `{values:[{v:"https://..."}],position:0}` (select the explicit zero-based index, or zero when missing). Each collection is capped at 32 candidates. Invalid structures, indices and selected URLs fail without probing or falling back to other candidates. RPC calls do not inherit private media headers; response headers remain scoped by the existing relay. Parser chains remain unsupported.

The [Android timeshift player](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/TimeshiftPlayback.java#L185-L192)
passes the selected Result's `format` to its media engine. For both a seek and
the zero-time return-to-live response, TV-Next marks a recognized HLS MIME
as HLS even when the resolved URL has no `.m3u8` suffix. A replay with an
MP4 URL and no HLS hint does not inherit the original live channel's format.
Only the boolean indicator is returned with the short-lived capability;
the existing relay still validates and rewrites actual playlists.

To select **programme catchup**, send nonzero `time` and `stop`, and a channel `catchup: {type,days,source,regex,replace}`. Bounds: `1 <= days <= 30` (default seven), `now-days*86400000 <= time < stop <= now`. Modes: `default` (source is the complete URL), `append` (append to live URL, preserve existing query). Tokens:

| Token | Meaning |
| --- | --- |
| `{utc:...}` / `{utcend:...}` | Programme start/end in Unix seconds, matching original prefix semantics |
| `${(b)timestamp}` / `${(e)timestamp}` | Start/end in Unix seconds |
| `${(b)yyyyMMddHHmmss}` / `${(e)yyyyMMddHHmmss}` | Local format in the explicitly supplied IANA timezone |
| Same date token ending `\|UTC` | Format in UTC, independent of client/server timezone |

Both `${...}` and `{...}` forms work. The [original Catchup formatter](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/bean/Catchup.java#L109-L124) accepts Java time patterns. TV-Next also accepts minute precision: `yyyyMMddHHmm`, `HHmm`, `HH:mm`, `yyyy-MM-dd'T'HH:mm` and `yyyy-MM-dd HH:mm` (the date/time styles accept the same timezone suffixes as the respective second-precision styles). Seconds are omitted, not rounded up. It allows `yyyyMMddHHmmss`, `yyyyMMdd`, `yyyy-MM-dd`, `HHmmss`, `HH:mm:ss` and ISO-style `yyyy-MM-dd'T'HH:mm:ss` with optional `.SSS`, literal `'Z'`, or numeric offsets (`XX`, `XXX`, `xx`, `xxx`, `Z`). It also accepts `yyyy-MM-dd HH:mm:ss` with optional milliseconds and an optional RFC 822 offset (`Z` or ` Z`). Only generated values encode spaces as `%20` and positive signs as `%2B`; existing URL components are preserved. When an append template begins with `?` and the live URL already has a query, only that leading delimiter is adjusted; literal `?` inside a provider query value is retained. A literal `'Z'` requires a zero UTC offset at the instant; use `|UTC` when your guide uses local time. Arbitrary Java time patterns are not accepted. DST is determined from the programme instant and named zone. `regex` supports a literal substring only; `replace` supports bounded literal `from,to`. Arbitrary provider regular expressions, unknown tokens/modes, unresolved templates and cross-origin programme templates return explicit errors. When no channel, playlist or subscription catchup is set, a literal `/PLTV/` segment in a valid HTTP(S) media path enables the [FongMi PLTV preset](https://github.com/FongMi/TV/blob/8ab53f37d25cdd6307f28b5fc86a3f459d6e763e/app/src/main/java/com/fongmi/android/tv/bean/Catchup.java#L31-L38), with matching restricted to the path in TV-Next. It replaces that path segment with `/TVOD/`, retains the query as-is, and adds a `playseek` interval in the requested time zone. It does not probe providers or establish that a given server offers replay.

Successful response: `{path,expiresAt,hls,time}` with `Cache-Control: no-store, private`. The path is an already registered relay capability. It does not disclose provider playback URLs, private headers or the device token. Existing DNS-pinned transport, redirect revalidation, public/explicit-LAN policy, request/output/deadline bounds and relay revocation/quotas remain in force. Media DNS validation occurs when the relay opens the upstream socket. See [MEDIA_RELAY.md](MEDIA_RELAY.md).

Original live URLs retain library identity. Replay templates, replay capability URLs and replay playback positions are excluded from saved/synced libraries; reloading the subscription restores metadata after restart. Capabilities are closed when superseded or the player is disposed. A response lost because the client connection was cancelled expires under the existing bounded session quota/idle timeout.

## Verification

Shared synthetic contract: `fixtures/fongmi-live-replay-golden.json`. Kotlin checks actual Result resolution, secret isolation, window boundaries, unsupported modes, UTC/Hong Kong/DST, M3U/nested JSON metadata and bounded historical XMLTV. MockMvc checks authorize-before-I/O, capability registration, response redaction and device revocation. Vitest checks no-session, zero sentinel, errors, late-response cleanup, EPG bounds and persistence. Swift smoke checks range/inheritance/ephemeral capability encoding; XCTest checks snapshot sanitization and player preservation on rejected replay. The existing final-head integration gate builds both native simulator families and executes real browsers/Compose/NAS/isolation.

Only synthetic fixtures are used. This increment does not establish real-provider compatibility, physical device quality, a signed build or completion of P2/P3/P4.

## Replay retry and concurrent selections

- Native iOS replay retry requests a **new** server capability for the same ephemeral selected time, stop and timezone. The previous capability is closed; a replay without original selection metadata requires the user to choose a time again. The selection and capability are excluded from local snapshots.
- Web also offers **重试当前回放** when the selected replay reports a playback error. Under the same server device authentication, it requests a new capability with the original time, programme stop and timezone. The previous relay is retired by the player when switched; newer playback discards a late retry. Neither retry selection nor relay ticket is saved or synced. Web uses the resolved replay media type, so an MP4 archive can play even if its live channel URL is HLS.
- Web XMLTV programme buttons share a guide-scoped request owner. When a newer programme is selected, a slower previous response is discarded and its returned relay ticket is closed. Switching guides/channels or leaving the view invalidates pending selections. This does not assert real-provider or physical-device playback.

- Native iOS XMLTV programme buttons also share a guide-scoped selection owner; a later programme selection or guide change invalidates older in-flight responses, which close any returned capability instead of replacing playback.


## Multiple stream URLs under one M3U entry

Like [FongMi's LiveParser](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/api/parser/LiveParser.java#L114-L131),
the API import and native offline import keep consecutive valid stream URLs
under a single `#EXTINF` as alternate lines of the same channel. They share the
display name, group, guide metadata, number and declared catchup template, in
source order. The API consumes request headers per URL; it does not copy a
line's Cookie, Referer or other headers to its alternatives. Import remains
HTTP(S)-only; the native offline parser does not implement header directives.
The API also accepts [FongMi's bare M3U stream options](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/api/parser/LiveParser.java#L182-L194):
`ua=`, `referer=`, and `origin=`. These validated headers are consumed by the
next URL only, and are not used to fetch the playlist itself.

For clear streams, the API recognizes `format=hls` and
`#KODIPROP:inputstream.adaptive.manifest_type=hls` from
[FongMi's stream settings](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/api/parser/LiveParser.java#L266-L271).
The Web library preserves this HLS hint across reloads and synchronized
snapshots, so URLs without a file extension still use HLS playback.
The hint belongs to one URL and is never inherited by alternate lines or
catchup URLs. This does not add DASH, DRM or a native Apple MIME override.

JSON live groups also declare `ua`, `origin`, `referer` and `format` directly on
a channel. As in [FongMi Channel](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/bean/Channel.java#L378-L398),
channel request settings take precedence over matching source defaults.
TV-Next validates headers before retaining them, compares names
case-insensitively and never passes channel-only headers to the playlist-fetch
request. A clear JSON channel HLS format uses the same Web hint as M3U.
