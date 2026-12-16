# Native Files/SMB subtitle import (P4, #134)

## User-visible path

In **本机文件与字幕**, select **导入 SRT / VTT / ASS / SSA / TTML 字幕**. The system Files picker can open a provider document, including a user-authorized SMB share connected through the iOS Files app. TV-Next reads the selected subtitle in the background and applies parsed cues to the current AVPlayer overlay. The selected provider path, SMB credentials and caption contents are not stored in the media library, synced or uploaded. This is not a native SMB client or a guarantee of provider compatibility.

The import button is disabled while the read is in progress. **取消字幕导入** cancels the worker and invalidates its completion; changing playback, selecting a newer subscription subtitle, clearing the library, removing captions, backgrounding the app or leaving the view also invalidates the read. A failed or cancelled import retains the existing cues rather than replacing them with partial data. Only actual user cancellation is silent; Files picker/provider errors are shown to the user. Only a successful, still-current result replaces captions and resets the offset.

The media picker also accepts one media file and multiple subtitles in one
selection. **选择随片字幕** ranks their names using FongMi’s
[LocalSubtitleScanner](https://github.com/FongMi/TV/blob/5bf18d6ae8b0ccd9b753ef98f932838de2eb7254/app/src/main/java/com/fongmi/android/tv/player/media/LocalSubtitleScanner.java)
rules. Exact stems come first, dotted language or edition variants follow,
and all selected subtitles are offered when none matches. Only the chosen
subtitle is read. Switching playback clears the choices. The Web local media
picker follows the same rules and also offers Unicode or explicit GB18030/GBK
decoding for local subtitle files.

## Safety and resource limits

- Only user-selected **file:** URLs with SRT/VTT/ASS/SSA/TTML/DFXP/XML extensions are eligible. Directories and other formats are rejected; no scripts, plugins or remote URLs execute.
- TTML/DFXP supports explicit media-time paragraphs with text spans, line breaks and the existing subtitle offset. Non-TTML XML, DTDs and custom entities are rejected, and the parser does not fetch external resources. Styling, regions, inherited timing, timed spans and frame/tick clocks are not supported.
- A detached worker obtains security-scoped access and, on Apple platforms, performs a coordinated read using NSFileCoordinator. No blocking Files hydration is performed on the main SwiftUI actor.
- The reader checks the provider's declared length when available, then reads in 64 KiB chunks with a strict **1,048,576-byte** actual-data cap (including an extra-byte check at the limit). UTF-8 (with or without BOM) and explicitly BOM-marked UTF-16LE/UTF-16BE are supported. BOM-only, odd-byte, malformed-surrogate, empty, unsupported legacy encoding and invalid-timeline inputs are rejected by CaptionParser; BOM-less UTF-16 is not guessed.
- Cancellation is checked between reads and before parsing; NSFileCoordinator itself may not stop immediately while a provider is hydrating, but stale completion cannot change playback state. The worker does not create persistent temporary files.
- The parser retains basic bold, italic and underline from ASS/SSA named styles. The iPhone/iPad AVPlayer-synchronized overlay keeps those flags per overlapping cue. Simple inline on/off overrides for these three flags and reset to the dialogue style are supported. ASS V4+ named styles and simple inline keypad alignment can place each cue at one of nine anchors; overlapping cues that share an anchor stack. A simple inline static position is retained when both script dimensions are valid and the point is within them. Other overrides are ignored: custom margins/fonts, motion, animation, karaoke, legacy SSA style alignment, WebVTT layout and DRM/codec conversion are not supported.

## Automated and physical acceptance

Positive and negative Swift smoke/XCTest cover SRT/VTT, exact byte limit, oversized sparse files, empty/invalid-encoding input, unsupported extensions, directories, pre-cancellation and picker cancellation versus provider errors. Production SwiftUI XCUI checks the native entry's idle state on both iPhone and iPad simulators; the full final-HEAD integration gate also runs Web/API, PostgreSQL, Compose, NAS and Spider isolation.

**Simulator and local file fixtures do not prove an actual SMB File Provider works on a physical iPhone/iPad.** Verify authentication, provider hydration, cancellation, errors and playback overlay against a permitted NAS share on both device families as a separate physical acceptance item. Parent P4 #5 and P6 #7 remain open. No Apple signing, TestFlight, IPA or release is implied.

## UTF-16 subtitle compatibility increment (#136)

The same bounded Files/SMB import path now decodes explicitly BOM-marked UTF-16LE and UTF-16BE SRT/VTT/ASS/SSA as text, including Chinese subtitles. This is a parser change only; it does not increase the 1 MiB raw-byte limit, add GBK/GB18030 heuristics, change File Provider hydration, or imply real NAS verification. Swift smoke, Files smoke, XCTest and the full iPhone/iPad simulator gate must pass on the final PR head before merge.

## Choose media from a folder

On iPhone/iPad, **从文件夹选媒体并查找字幕** opens the system folder picker.
Pick one media file from the returned in-memory list, then optionally select a
ranked sibling caption in **选择随片字幕**. This follows the original
[local sibling scanner](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/media/LocalSubtitleScanner.java#L19-L43).
Only immediate regular, non-symlink children are eligible, and folders over
512 visible entries are rejected rather than showing incomplete results.
Listing does not read media or captions. Existing staged media and caption
readers open only the files selected for use. Each selected child read reopens
the original directory grant for the duration of that read. No folder path or
bookmark is saved to disk;
the normal Files multi-select and separate-caption paths are unchanged.

## External caption size

**外挂字幕大小** adjusts native external text captions from 50% to 400% in
5% steps and saves the setting on the current device. The same setting applies
to local, WebDAV and provider-supplied external captions in both inline and
fullscreen playback; **恢复字幕默认大小** restores 100%. It preserves Dynamic Type
and does not change ASS placement, timing, embedded AVKit captions, or PiP.
This covers the original [caption size control](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/ui/dialog/SubtitleSettingPanel.java#L132-L138)
for native external text, not its bitmap or other appearance controls.

After loading an external caption, open **外挂字幕文本** to search its text. Each row seeks to that caption's adjusted start on the current seekable item without changing play/pause state. The list is limited to 5,000 cues and 50 per page. It does not read native subtitle tracks or support live replay/timeshift. Search and captions are not saved. **定位当前字幕** clears the search and scrolls to the currently active cue without seeking. **跟随当前字幕** tracks the active cue inside the text list without moving the player or changing focus. It is off by default and stops on manual navigation, search, cue selection, or dismissal.
