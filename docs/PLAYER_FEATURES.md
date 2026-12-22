# Player feature guide (P1)

## Local media on Web

Use the "从本机播放视频 / 音频" picker for authorized files. A temporary browser object URL is created; file bytes are not uploaded. Switching media or leaving the page releases the URL. Local media is not added to saved streams or history. Supported codecs vary by browser; local MKV and HLS manifests with relative segments are not supported by this feature.

## SRT, WebVTT and bounded ASS/SSA subtitles

Web also accepts decoded `.ttml`, `.dfxp` and TTML `.xml` via the external subtitle and media-with-sidecar pickers. It converts media-time paragraphs in untimed body/div containers into plain-text WebVTT cues, with line breaks and subtitle offset support. It does not implement TTML styling, regions, time inheritance, timed spans or frame/tick timing. It rejects DTDs and custom entity declarations and does not load external resources. Native iOS supports the same media-time text subset (see [IOS_CAPTION_FILES.md](IOS_CAPTION_FILES.md)).

Choose a UTF-8 SRT/VTT/ASS/SSA file under 1 MiB while a video is selected. Common SRT and ASS/SSA `[Events]` `Format`/`Dialogue` time cues are converted to a browser WebVTT track, including commas in the final `Text` field and `\\N` line breaks. Web and native iOS preserve bold, italic and underline from named ASS/SSA styles. Both also support inline on/off toggles for these three flags and reset to the dialogue style. Both also support the ASS `StrikeOut` style field and inline `\s0`/`\s1`; Web emits a fixed WebVTT cue style and iPhone/iPad applies it in the external-caption overlay. Both also support static `\1a` and `\alpha` overrides for foreground transparency. Web shares the existing bounded foreground palette; other ASS color channels, fades and animated transitions are not applied. Web and native iOS map ASS V4+ style alignment and simple inline \\an1–\\an9 overrides to the corresponding nine safe-margin screen positions. Both also map a simple inline `\pos(x,y)` to a static video-relative location when the subtitle declares valid `PlayResX` and `PlayResY`. Legacy SSA `[V4 Styles]` alignment and inline `\a` tags also map to the same nine anchors on Web and iOS, using SSA's row codes rather than the ASS keypad values. This is a static compatibility subset of the [original TV libass renderer](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/exo/ExoMediaSourceFactory.java#L149-L158). Custom margins/fonts, drawing, animation and karaoke effects are not implemented. A local -10 to +10 second subtitle timing offset is available on Web and iOS (positive values delay the captions); it does not change actual media time.

## Fullscreen and picture-in-picture

Controls use the browser's user-gesture APIs and display errors when unavailable. iOS Safari and other browsers can require native video controls or not support these methods. Passing Web CI does not prove physical-device playback.

## PWA shell (not offline streaming)

The manifest and SVG icon support PWA installation groundwork. A service worker registers only in production, with static shell and compiled JS/CSS caching; API endpoints, source URLs, videos and HLS segments are never cached. Offline stream playback or browsing is NOT implemented. Deterministic 192/512 PNG icons and a 180 PNG Apple touch icon are generated before each production build. Offline shell reload is browser-tested; installed behavior and prompts still need platform testing (#38).

## Playlist export (Web / iOS)

Use "导出 M3U" on Web or "导出当前播放列表 (.m3u)" on iOS to export current channels. Exports contain their original URL and potentially sensitive query tokens. They do not include favorites, history or saved positions.

## Picture sizing

Web and iPhone/iPad offer the original TV's Fit, Fill and Zoom modes via **画面比例**. Fit preserves the full frame, Fill stretches to the player, and Zoom preserves proportions and crops to fill. The preference is saved locally and shared by inline and in-app fullscreen playback, without replacing the media. Native iOS uses AVKit video gravity; the setting does not control OS picture-in-picture, AirPlay, or per-title or Live-specific preferences.

## iOS playback speed

Native AVPlayer speed controls provide 0.75x, 1x, 1.25x, 1.5x and 2x. Some streams cannot change rate. Actual-device and App Store distribution testing remain pending.

## Out of scope

Full FongMi compatibility, styled ASS, PWA offline media, transcoding and signed IPA distribution remain unfinished. Native embedded/HLS track selection, AirPlay and manual LAN DLNA are implemented subsets; see [NATIVE_EMBEDDED_SUBTITLES.md](NATIVE_EMBEDDED_SUBTITLES.md), [IOS_AIRPLAY.md](IOS_AIRPLAY.md) and [IOS_DLNA.md](IOS_DLNA.md). Real external Spider compatibility remains separate from the owned JVM loader and optional Android bridge.

## iOS local Files media and external captions

Files picker accepts an item only if its extension is one of MP4, M4V, MOV, MP3, M4A or AAC. After checking the 2 GiB upper bound, the app copies it into a private temporary cache before playback with AVPlayer, avoiding reliance on long-lived Files security scope permissions. The content is never uploaded or put into the persistent media library. Playback may fail for unsupported codecs or insufficient local storage.

An external SRT/VTT/ASS/SSA file up to 1 MiB is read through coordinated Files access and parsed on-device into bounded text cues. Native decoding supports UTF-8, UTF-16 and explicit GB18030. Up to four overlapping cues share the AVPlayer-synchronized overlay; basic named ASS/SSA styles are preserved independently for overlapping cues. Positioning, custom fonts and other native inline overrides are not included. Embedded/HLS AVPlayer track selection is a separate control. See [IOS_CAPTION_FILES.md](IOS_CAPTION_FILES.md) and [NATIVE_OVERLAPPING_CAPTIONS.md](NATIVE_OVERLAPPING_CAPTIONS.md). The external-caption timing offset is described below.

Native simulator compilation and caption fixtures do not prove that a specific iPhone/iPad decodes any arbitrary video. Physical-device tests are mandatory before an Apple distribution milestone.

## P4 external-caption synchronization

Both Web and iOS offer an external-caption offset slider from **-10 to +10 seconds** in 0.5-second steps. Positive means captions appear later, negative means earlier. The Web client regenerates an ephemeral WebVTT text-track URL from the original source text, without accumulating offsets; iOS evaluates cue timing against the AVPlayer clock using the offset. Changing videos or importing new subtitles resets the offset. Automated TypeScript and Swift boundary tests cover positive/negative offset, zero and out-of-range inputs. This is **text cue synchronization**, including basic ASS/SSA Dialogue text but not full ASS styling or proven real-device playback. Native embedded/HLS track switching is implemented separately.

## Native P1 navigation and lifecycle

Use the “功能导航” toolbar menu to jump to the player, quick URL, Files/subtitles, playlist import, JSON preview or library. Library collection menus and labeled 44-point favorite buttons support large Dynamic Type. “全屏播放” retains the current AVPlayer and subtitle/danmaku state, with an explicit exit control and portrait/landscape support. Native item failures show a retry control. Standard AVKit controls offer user-initiated PiP on supported devices, with playback audio/background capability and UI restoration. Ordinary backgrounding saves progress and pauses; returning does not automatically resume audio. Explicit PiP remains playing, while audio interruption/headphone removal pauses. The SwiftUI external-caption/danmaku overlay is not composited into the system PiP window. P4 also implements explicit opt-in background audio/system media controls and an AirPlay route picker; actual-device behavior remains unverified.

Web pagehide/hidden events synchronously save the latest finite-VOD position before unload. PWA cache includes only static application resources, never API responses, source URLs or media. See [P1_IMPLEMENTATION.md](P1_IMPLEMENTATION.md) for automated evidence and [#38](https://github.com/Kahen/TV-Next/issues/38) for deferred physical acceptance.

### Web and iPhone/iPad: automatically load subscription-provided danmaku

Turn on **自动加载站点附带弹幕** in the player (Web or iPhone/iPad) to request the first danmaku source returned with the next subscription episode (matching [original TV first-source selection](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/media/PlaySpec.java#L53-L57)). The default is off; only this preference is stored, not source URLs or comments. The existing bounded resource endpoint receives only the resource URL, not playback headers. No request is made for local files, saved channels without fresh subscription metadata, replay, or while the display is off. Changing media, clearing comments, choosing a manual source, or switching off automatic loading cancels a pending automatic request. This is not title-based search, a built-in source, or Spider runtime support.

### Web and iPhone/iPad: filter displayed danmaku by type

The **弹幕类型** controls independently show or hide regular scrolling, reverse scrolling, fixed top, and fixed bottom comments, corresponding to the four supported modes in the [original TV display panel](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/ui/dialog/DanmakuSettingPanel.java#L99-L107). The choices are remembered on each device or browser and apply immediately to loaded comments without downloading them again. Hidden comments do not use display lanes. Positioned, subtitle-style and special/script modes are not implemented.

### Web and iPhone/iPad: fixed-comment duration and simultaneous-comment cap

Top and bottom fixed comments can stay for 2–10 seconds (default 5), independently of scrolling duration. The same-screen limit applies across all enabled types (10–500, default 150), matching the [original TV limits and defaults](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/setting/DanmakuSetting.java#L185-L202). Browser- or device-local choices apply to already loaded comments without refetching. The schedule uses media time, so expired fixed comments stop using their lanes when seeking and playing.

### Web and iPhone/iPad: independent danmaku line limits

Set a separate line cap for scrolling (shared by normal and reverse scrolling), top fixed and bottom fixed comments. Zero means automatic, preserving the current available area; explicit caps can only reduce the available lines. The ranges match the [original TV line-limit settings](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/setting/DanmakuSetting.java#L210-L231). The same-screen cap still applies across types, and settings are browser- or device-local.

### Web and iPhone/iPad: manually search for danmaku by title

Use **按片名搜索弹幕** while a video is selected, enter a title and optional episode, then explicitly select a result to load it. TV-Next ships no endpoint. An administrator can set `TV_NEXT_DANMAKU_API` on the API service (both Compose files pass through this environment variable), using only an authorized provider:
- Set an exact HTTP(S) endpoint with query placeholders, e.g. `https://comments.example/search?name={name}&episode={episode}`, for a GET.
- Set an HTTP(S) endpoint without placeholders for a form POST with `name` and `episode`.

The endpoint must return a JSON array of `{"name":"…","url":"https://…"}` choices. A search sends only what the user typed, not media URLs, account tokens, or playback headers. The server uses a fixed configured route, existing bounded transport with no redirects, and offers at most 50 distinct HTTP(S) links; the manual control does not run on selecting an episode. [Original TV's GET/form POST protocol](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/api/DanmakuApi.java#L52-L67) also supports subscription defaults, more template placements, and simplified-Chinese conversion. Those are not part of the manual control. Switching media discards the current search, matching the [original TV player ownership check](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/ui/dialog/DanmakuSearchDialog.java#L111-L115); on iPhone/iPad, switching servers also resets it.

### API: operator-approved subscription danmaku providers

To permit exact subscription-declared search templates, set `TV_NEXT_DANMAKU_SUBSCRIPTION_APIS` to a JSON array of up to 16 authorized absolute HTTP(S) templates; for example `["https://comments.example.invalid/search?title={name}&episode={episode}"]`. No template is approved by default. An exact top-level `danmaku` declaration in a subscription then yields a `danmakuProviderId` on load. An API caller may explicitly send that ID as `providerId` on `POST /api/v1/danmaku/search`; an unknown or stale ID is rejected without transmitting the title. Omitting the ID uses the established `TV_NEXT_DANMAKU_API` default. Request escaping, bounded transport and no-redirect behavior are unchanged. Loading a subscription alone does not contact the provider. Web's default-off **优先使用获准的订阅弹幕接口** option sends the ID for a fresh eligible automatic search. Without an approved ID, Web uses the same operator default as before. A stale ID is not retried against the default. Manual search continues using the operator default. Only the switch is saved, never the ID. iPhone/iPad offers the same automatic selection option. The original personal API override remains separate work.

### Web and iPhone/iPad: automatically search when a subscription episode has no attached danmaku

The separate, default-off **无附带弹幕时自动搜索** option sends the title and episode to the same administrator-configured API when starting a fresh subscription video with no attached source. This is limited to sites whose API metadata confirms that search is allowed; the original `danmaku: 0` flag disables it. It never searches for a local file, live/time-shift or replay, while display is off, or when the episode already supplies a source unless the separate option below permits it. Only the first match may be loaded. Manual choice, media changes, clear and disabling automatic search cancel both phases. The browser or device remembers the switch, not the search terms or results.

This covers the [original TV's opt-in and per-site search gate](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/playback/vod/VodPlaybackMedia.java#L31-L38) for episodes with no attached danmaku; the original personal API override is not included.

Web and iPhone/iPad additionally support **已有站点弹幕时**: keep the default (no search), merge with the attached track, or prefer successful search comments over the attached track. The attached auto-load still requires its own opt-in. The two sources share playback ownership, so manual selection or a media change cancels both. A missing or failed search preserves attached comments, and merging retains up to 20,000 comments with attached comments counted first. The [original TV](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/playback/vod/VodPlaybackMedia.java#L31-L38) adds when Spider-first is on, otherwise replaces. iPhone/iPad loads the attached track before searching; Web can load them independently within the same playback request.

On iPhone/iPad, **优先使用获准的订阅弹幕接口** is a separate default-off option for automatic episode search. It selects only a server-approved ID and saves the switch, not the ID. Without an approved ID it uses the server default; a refused ID is not retried. Manual search still uses the server default.

### Web: remember subscription playback speed per title

Selecting an existing browser playback speed keeps it for that subscription title across episodes, including a media reload. Choosing 1× clears the saved choice. Another title, a direct or local file, live playback and replay start at 1×. As with Web audio/subtitle track preferences, only a bounded browser-local map keyed by the subscription/site/title SHA-256 digest is saved, not stream URLs or titles. This matches [the original TV's per-title history behavior](https://github.com/FongMi/TV/blob/cdc311120b03c310f8b475ae89108b6e178a052d/app/src/main/java/com/fongmi/android/tv/playback/vod/VodPlaybackController.java#L578-L583), not its full range of speeds or long-press controls.

### iPhone/iPad: remember subscription playback speed per title

The app and system playback controls save supported rates for the selected subscription title; episode/line changes and subscription retry restore that rate before playback. Choosing 1× clears the choice. Other titles, local files, direct channels, live time-shift, and replay do not inherit it. The device stores at most 100 title digests and rates, not media URLs, subscription text, or title names. This matches [the original TV's per-title history behavior](https://github.com/FongMi/TV/blob/cdc311120b03c310f8b475ae89108b6e178a052d/app/src/main/java/com/fongmi/android/tv/playback/vod/VodPlaybackController.java#L578-L583) for TV-Next's existing speed choices.

### Resume the same episode across subscription lines

Changing the line during a subscription episode retains its current position and
paused/playing state if the target line has exactly one playable same-name
episode. Web and iPhone/iPad take the position when resolution finishes and seek
only if it fits the new on-demand media. It does not reuse history from a
different stream, guess an ambiguous match, seek a live stream, or replace a
newer playback selection. This extends the original [same-episode line selection](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/playback/vod/VodPlaybackController.java#L762-L775)
behavior; it is not automatic cross-site fallback.

### Search and seek in Web external captions
After loading a local or provider-supplied external subtitle, expand
**外挂字幕文本** to search the loaded cue text and click a result to seek. The
list uses the current subtitle offset and only seeks within the active
media's advertised seekable ranges. It doesn't pause/start playback or save
the transcript. **定位当前字幕** clears the search and focuses the cue active at the current playback time without seeking. **跟随当前字幕** optionally follows the active cue in the list without changing playback or focus; searching, manually paging, or focusing a subtitle row stops following. This ports the searchable, seekable subtitle panel of
[original TV](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/ui/dialog/PlaybackContentPanel.java#L234-L273)
for Web external text only, not embedded/bitmap tracks or live/replay.

### Search loaded Web danmaku
Open **展开弹幕文本** to search already-loaded comments without an additional provider request. The list respects mode choices and blocked words, uses the current danmaku offset, and seeks only within the active player's seekable range. Identical comments in the same offset-adjusted second are listed once at their earliest timestamp. The list is paginated and resets across media; it does not change play/pause or support live replay/timeshift.
