# Native overlapping text captions

The native inline and fullscreen subtitle overlay shows up to four simultaneously active SRT/WebVTT/ASS/SSA text cues in parsed timeline order, separated by newlines. The combined display is capped at 2,000 characters. Previously only the first active cue was displayed, dropping a second language or another overlapping dialogue. The existing -10 to +10 second subtitle offset applies to the entire active set. Start is inclusive and end exclusive; one ending cue does not erase another still-active cue.

The [WebVTT specification](https://www.w3.org/TR/webvtt1/#webvtt-cue-timings) permits overlapping cues. This native text implementation does not reproduce WebVTT region/position layout or ASS layers, custom margins/fonts, animation or karaoke. ASS V4+ style alignment and simple inline keypad overrides place cues at one of nine screen anchors, without changing the four-cue budget or the default bottom-center position. A valid static point with an explicit script resolution can instead place a cue at a fractional location on the rendered video image, accounting for fit, stretch or crop in inline and fullscreen playback. More than four active cues and content beyond the combined display cap are deliberately omitted to bound the overlay. Parsing remains limited to 1 MiB, 5,000 cues and 2,000 characters per cue; markup is not executed. This applies to local and subscription external text captions through their existing shared overlay. Embedded/HLS AVPlayer track rendering remains system-controlled, and external overlays are not burned into PiP.

Swift smoke and native XCTest cover actual parsed overlapping WebVTT, SRT and ASS, double-language output, comma/line-break content, inclusive/exclusive boundaries, positive/negative offsets, nonfinite inputs and crowded/long display limits. Existing production player/fullscreen/lifecycle UI acceptance must pass on both iPhone/iPad in the final-head full gate. Physical subtitle layout/readability remains #5/#38.


### Basic named ASS/SSA styles

[Kahen/TV routes ASS and SSA to its SSA decoder](https://github.com/Kahen/TV/blob/962470cd468b9355cb8f43a0595bc80fd861bdc3/app/src/main/java/com/fongmi/android/tv/player/track/TrackUtil.java#L42-L49).
TV-Next iPhone/iPad preserves bold, italic and underline from bounded style tables
as per-cue display flags, including when different cues overlap. Text remains
literal. An unknown dialogue style starts as plain text. Supported inline on/off
flags for bold, italic and underline apply to subsequent text in that cue, with
a reset to the dialogue's style; other override blocks are ignored. This
does not implement animated ASS positioning, custom fonts or karaoke.
