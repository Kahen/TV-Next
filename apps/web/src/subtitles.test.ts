// @vitest-environment jsdom
import { describe, expect, it } from "vitest";
import { decodeCaptionFile, localPlaybackFiles, shiftWebVtt, toWebVtt } from "./subtitles";

describe("text subtitle conversion", () => {
  it("converts SRT with BOM and CRLF", () => {
    const source = "\uFEFF1\r\n00:00:01,250 --> 00:00:03,750\r\nHello\r\nWorld\r\n\r\n2\r\n00:01:01,000 --> 00:01:05,250\r\nSecond";
    const result = toWebVtt(source, "caption.srt");
    expect(result).toContain("00:00:01.250 --> 00:00:03.750");
    expect(result).toContain("Hello\nWorld");
    expect(result).toContain("00:01:01.000 --> 00:01:05.250");
  });
  it("converts formatted ASS/SSA Dialogue with text commas but without executable styling", () => {
    const source = "[Script Info]\nTitle: own fixture\n[Events]\nFormat: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text\nDialogue: 0,0:00:01.20,0:00:03.45,Default,,0,0,0,,{\\i1}Hello, <world>\\Nsecond line\nDialogue: 0,0:60:00.00,0:61:00.00,Default,,0,0,0,,bad";
    const converted=toWebVtt(source,"demo.ass");
    expect(converted).toContain("00:00:01.200 --> 00:00:03.450");
    expect(converted).toContain("<i>Hello, &lt;world&gt;\nsecond line</i>");
    expect(converted).not.toContain("i1");
    expect(converted).not.toContain("bad");
    expect(toWebVtt(source,"demo.ssa")).toBe(converted);
  });
  it("uses only the named style's bold, italic and underline with escaped text", () => {
    const source = [
      "[V4+ Styles]", "Format: Italic, Name, Fontname, Bold, Underline",
      "Style: -1,Caption,<script>,1,-1", "Style: 0,Plain,Arial,0,0",
      "[Events]", "Format: Start,End,Style,Text",
      "Dialogue: 0:00:01.00,0:00:02.00,Caption,{\\pos(10,20)}<b>text & symbols</b>",
      "Dialogue: 0:00:03.00,0:00:04.00,Plain,Second",
      "Dialogue: 0:00:05.00,0:00:06.00,Unknown,Third",
    ].join("\n");
    const vtt = toWebVtt(source, "styled.ass");
    expect(vtt).toContain("<b><i><u>&lt;b&gt;text &amp; symbols&lt;/b&gt;</u></i></b>");
    expect(vtt).not.toContain("<script>");
    expect(vtt).not.toContain("pos(");
    expect(vtt).toContain("00:00:04.000\nSecond");
    expect(vtt).toContain("00:00:06.000\nThird");
    expect(shiftWebVtt(vtt, 1)).toContain("00:00:02.000 --> 00:00:03.000\n<b><i><u>");
  });
  it("supports SSA style declarations once per document regardless of section order", () => {
    const source = "[Events]\nFormat: Start,End,Style,Text\nDialogue: 0:00:01.00,0:00:02.00,Legacy,SSA" +
      "\n[V4 Styles]\nFormat: Name, Bold, Italic\nStyle: Legacy,0,-1";
    expect(toWebVtt(source, "owned.ssa")).toContain("<i>SSA</i>");
    expect(toWebVtt(source.replace("Style: Legacy,0,-1", "Style: Legacy,0"), "owned.ssa"))
      .not.toContain("<i>");
  });
  it("applies only simple inline flags and resets to the dialogue's named style", () => {
    const source = [
      "[V4+ Styles]", "Format: Name,Bold,Italic,Underline", "Style: Owned,-1,0,0",
      "[Events]", "Format: Start,End,Style,Text",
      "Dialogue: 0:00:01.00,0:00:03.00,Owned,Base{\\b0\\i1\\u1}Emphasis{\\t(0,100,\\b1)}still{\\r}Restored",
      "Dialogue: 0:00:04.00,0:00:05.00,Owned,{\\pos(1,2)\\i1}<i>literal</i>",
    ].join("\n");
    const vtt = toWebVtt(source, "styled.ass");
    expect(vtt).toContain("<b>Base</b><i><u>Emphasis</u></i><i><u>still</u></i><b>Restored</b>");
    expect(vtt).toContain("<b>&lt;i&gt;literal&lt;/i&gt;</b>");
    expect(vtt).not.toContain("\\t(");
    expect(shiftWebVtt(vtt, 1)).toContain("00:00:02.000 --> 00:00:04.000\n<b>Base</b>");
  });
  it("maps all nine ASS alignments and preserves cue settings across timing offsets", () => {
    const rows = ["95%,end", "50%,center", "5%,start"];
    const columns = ["5%,line-left align:left", "50%,center align:center", "95%,line-right align:right"];
    const styles = Array.from({length: 9}, (_, i) => "Style: At" + i + "," + (i + 1));
    const cues = styles.map((_, i) => "Dialogue: 0:00:01.00,0:00:02.00,At" + i + ",Cue " + i);
    const source = ["[V4+ Styles]", "Format: Name,Alignment", ...styles,
      "[Events]", "Format: Start,End,Style,Text", ...cues].join("\n");
    const vtt = shiftWebVtt(toWebVtt(source, "aligned.ass"), 0.5);
    for (let i = 0; i < 9; i++) {
      expect(vtt).toContain("00:00:01.500 --> 00:00:02.500 line:" + rows[Math.floor(i / 3)] +
        " position:" + columns[i % 3] + "\nCue " + i);
    }
  });
  it("accepts bounded cue-wide alignment overrides but not coordinates, animations or malformed values", () => {
    const source = [
      "[V4 Styles]", "Format: Name,Alignment", "Style: Legacy,5",
      "[V4+ Styles]", "Format: Name,Alignment,Bold", "Style: Own,7,-1", "Style: Invalid,50,0",
      "[Events]", "Format: Start,End,Style,Text",
      "Dialogue: 0:00:01.00,0:00:02.00,Own,{\\an2}{\\an6\\i1}Text{\\r}Reset",
      "Dialogue: 0:00:03.00,0:00:04.00,Own,{\\t(0,5,\\an3)}{\\pos(1,2)\\an4}{\\an99}Unchanged",
      "Dialogue: 0:00:05.00,0:00:06.00,Invalid,Invalid style",
      "Dialogue: 0:00:07.00,0:00:08.00,Legacy,Legacy alignment",
    ].join("\n");
    const vtt = toWebVtt(source, "aligned.ass");
    expect(vtt).toContain("00:00:02.000 line:50%,center position:95%,line-right align:right\n<b><i>Text</i></b><b>Reset</b>");
    expect(vtt).toContain("00:00:04.000 line:5%,start position:5%,line-left align:left\n<b>Unchanged</b>");
    expect(vtt).toContain("00:00:06.000\nInvalid style");
    expect(vtt).toContain("00:00:08.000 line:5%,start position:5%,line-left align:left\nLegacy alignment");
  });
  it("renders bit-coded SSA style and inline anchors without treating animations as commands", () => {
    const codes = [1, 2, 3, 9, 10, 11, 5, 6, 7];
    const rows = ["95%,end", "50%,center", "5%,start"];
    const columns = ["5%,line-left align:left", "50%,center align:center", "95%,line-right align:right"];
    const source = [
      "[V4 Styles]", "Format: Name,Alignment", ...codes.map(n => "Style: S" + n + "," + n),
      "[Events]", "Format: Start,End,Style,Text",
      ...codes.flatMap(n => [
        "Dialogue: 0:00:01.00,0:00:02.00,S" + n + ",Style " + n,
        "Dialogue: 0:00:01.00,0:00:02.00,S2,{\\a" + n + "\\an9}Inline " + n
      ]),
      "Dialogue: 0:00:03.00,0:00:04.00,S2,{\\a8}Legacy quirk",
      "Dialogue: 0:00:05.00,0:00:06.00,S11,{\\a0\\i1}{\\t(0,5,\\a3)}Untouched",
    ].join("\n");
    const vtt = toWebVtt(source, "legacy.ssa");
    for (const [i, code] of codes.entries()) {
      const anchor = " line:" + rows[Math.floor(i / 3)] + " position:" + columns[i % 3];
      expect(vtt).toContain(anchor + "\nStyle " + code);
      expect(vtt).toContain(anchor + "\nInline " + code);
    }
    expect(vtt).toContain("00:00:04.000 line:5%,start position:5%,line-left align:left\nLegacy quirk");
    expect(vtt).toContain("00:00:06.000 line:50%,center position:95%,line-right align:right\nUntouched");
  });
  it("maps static ASS coordinates to percentages while retaining the cue's anchor and timing offset", () => {
    const source = [
      "[Script Info]", "PlayResX: 640", "PlayResY: 360",
      "[V4+ Styles]", "Format: Name,Alignment", "Style: Side,6",
      "[Events]", "Format: Start,End,Style,Text",
      "Dialogue: 0:00:01.00,0:00:02.00,Side,{\\pos(480.5, 90)\\i1}Label",
      "Dialogue: 0:00:03.00,0:00:04.00,Side,{\\an7\\pos(160,36)}Top",
      "Dialogue: 0:00:05.00,0:00:06.00,Unknown,{\\pos(320,270)}Default anchor",
    ].join("\n");
    const vtt = shiftWebVtt(toWebVtt(source, "positions.ass"), 0.5);
    expect(vtt).toContain("00:00:01.500 --> 00:00:02.500 line:25%,center position:75.08%,line-right align:right\n<i>Label</i>");
    expect(vtt).toContain("00:00:04.500 line:10%,start position:25%,line-left align:left\nTop");
    expect(vtt).toContain("00:00:06.500 line:75%,end position:50%,center align:center\nDefault anchor");
  });
  it("falls back when ASS viewport declarations or coordinate blocks are unsupported", () => {
    function convert(info: string, commands: string) {
      return toWebVtt("[Script Info]\n" + info + "\n[V4+ Styles]\nFormat: Name,Alignment\nStyle: Own,7" +
        "\n[Events]\nFormat: Start,End,Style,Text\nDialogue: 0:00:01.00,0:00:02.00,Own," + commands + "Literal", "safe.ass");
    }
    const dims = "PlayResX: 640\nPlayResY: 360";
    const expected = "00:00:02.000 line:5%,start position:5%,line-left align:left\nLiteral";
    for (const info of ["PlayResX: 640", dims + "\nPlayResY: 370", "PlayResX: 0\nPlayResY: 360",
       "PlayResX: 99999\nPlayResY: 360", "PlayResX: 640\n[Other]\nPlayResY: 360"]) {
      expect(convert(info, "{\\pos(20,36)}")).toContain(expected);
    }
    for (const commands of ["{\\pos(641,20)}", "{\\pos(-1,20)\\b1}", "{\\pos(1e2,30)}", "{\\move(1,2,3,4)}",
       "{\\t(0,100,\\pos(30,40))}", "{\\pos(1,2)\\pos(3,4)}", "{\\pos(1,2)\\clip(0,0,10,10)}"]) {
      expect(convert(dims, commands)).toContain(expected);
    }
  });
  it("keeps converted blank lines inside one cue and caps visible text across inline runs", () => {
    const source = "[Events]\nFormat: Start,End,Text\nDialogue: 0:00:01.00,0:00:03.00," +
      "A".repeat(1994) + "\\N\\Nnext{\\b1}unreachable";
    const vtt = toWebVtt(source, "limited.ass");
    expect(vtt.endsWith("AAAA\nnext\n")).toBe(true);
    expect(vtt).not.toContain("unreachable");
  });
  it("rejects malformed ASS records and UTF-8 multi-byte oversized files",()=>{
    expect(()=>toWebVtt("[Events]\nFormat: Start,End,Text\nDialogue: 0:00:02.00,0:00:01.00,invalid","demo.ass")).toThrow("ASS/SSA");
    expect(()=>toWebVtt("我".repeat(350_000),"demo.srt")).toThrow("1 MiB");
  });
  it("passes through valid VTT", () => {
    expect(toWebVtt("WEBVTT\n\n00:00:00.000 --> 00:00:01.000\nHi", "en.vtt")).toMatch(/^WEBVTT/);
  });
  it("converts media-time TTML and DFXP while preserving literal text and line breaks", () => {
    const input = '<t:tt xmlns:t="http://www.w3.org/ns/ttml"><t:body><t:div>' +
      '<t:p begin="5s" end="00:00:06.700">Second</t:p>' +
      '<t:p begin="1250ms" dur="1.5s" end="4s"> Hello <t:span>&lt;world&gt; &amp; sky</t:span>' +
      '<t:br/><t:br/>Second line</t:p></t:div></t:body></t:tt>';
    const expected = "WEBVTT\n\n00:00:01.250 --> 00:00:02.750\nHello &lt;world&gt; &amp; sky\nSecond line\n\n" +
      "00:00:05.000 --> 00:00:06.700\nSecond\n";
    for (const extension of ["ttml", "dfxp", "xml"]) {
      expect(toWebVtt(input, "owned." + extension)).toBe(expected);
    }
    expect(shiftWebVtt(expected, 1)).toContain("00:00:02.250 --> 00:00:03.750");
  });
  it("ignores non-text structures and unsupported inherited, frame and span timings", () => {
    const input = '<tt xmlns="http://www.w3.org/ns/ttml" xmlns:foreign="urn:owned">' +
      '<head><p begin="1s" end="2s">metadata</p></head><body>' +
      '<div begin="1s"><p begin="1s" end="2s">inherited</p></div>' +
      '<p begin="00:00:00:12" end="2s">frames</p>' +
      '<p begin="1s" end="2s"><span begin="1s">timed span</span></p>' +
      '<p begin="1s" end="2s">Owned<foreign:x>foreign content</foreign:x></p></body></tt>';
    expect(toWebVtt(input, "owned.ttml")).toBe("WEBVTT\n\n00:00:01.000 --> 00:00:02.000\nOwned\n");
    expect(() => toWebVtt('<tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttp="http://www.w3.org/ns/ttml#parameter" ttp:timeBase="smpte"/>', "owned.ttml")).toThrow("媒体时间");
    expect(() => toWebVtt("<settings/>", "owned.xml")).toThrow("TTML");
    expect(() => toWebVtt(input.replace("</body>", ""), "owned.ttml")).toThrow("TTML");
    expect(() => toWebVtt("<!DOCTYPE tt><tt/>", "owned.dfxp")).toThrow("DTD");
  });
  it("rejects unsupported or malformed captions", () => {
    expect(() => toWebVtt("broken", "broken.srt")).toThrow("时间轴");
    expect(() => toWebVtt("TEXT", "broken.ass")).toThrow("ASS/SSA");
    expect(() => toWebVtt("", "empty.srt")).toThrow("字幕");
    expect(() => toWebVtt("A".repeat(1_048_577), "big.srt")).toThrow("1 MiB");
  });
});


describe("external subtitle offset", () => {
  const input = "WEBVTT\n\nNOTE generated by user\n\n00:00:01.000 --> 00:00:02.500 align:start\nHello\n\n00:00:10.000 --> 00:00:11.000\nBye\n";
  it("delays cues while preserving settings and non-cue blocks", () => {
    const result = shiftWebVtt(input, 1.5);
    expect(result).toContain("NOTE generated by user");
    expect(result).toContain("00:00:02.500 --> 00:00:04.000 align:start");
    expect(result).toContain("00:00:11.500 --> 00:00:12.500");
  });
  it("advances captions, clamping partial cues and omitting expired cues", () => {
    const result = shiftWebVtt(input, -2);
    expect(result).toContain("00:00:00.000 --> 00:00:00.500 align:start");
    expect(result).toContain("00:00:08.000 --> 00:00:09.000");
    const expired = shiftWebVtt(input, -5);
    expect(expired).not.toContain("Hello");
    expect(expired).toContain("00:00:05.000 --> 00:00:06.000");
  });
  it("rejects nonfinite/out-of-bound offset and preserves unmodified input", () => {
    expect(shiftWebVtt(input, 0)).toBe(input);
    for (const offset of [NaN, Infinity, -11, 11]) {
      expect(() => shiftWebVtt(input, offset)).toThrow("范围");
    }
  });
});

describe("local media and subtitle selection", () => {
  const file = (name: string) => new File(["x"], name);
  it("keeps exact and dotted matches in order, including tagged multilingual names", () => {
    const files = ["剧.S01E010.srt", "剧.s01e01.zh-Hans.ass", "剧.S01E01.MP4", "剧.s01e01.SRT", "剧.S01E01.en.vtt"].map(file);
    const picked = localPlaybackFiles(files);
    expect(picked.media).toBe(files[2]);
    expect(picked.subtitles).toEqual([files[3], files[4], files[1]]);
  });
  it("offers other selected subtitles when none matches and rejects ambiguous media", () => {
    const files = ["Movie.mov", "中文.ssa", "English.vtt"].map(file);
    expect(localPlaybackFiles(files).subtitles).toEqual([files[2], files[1]]);
    expect(localPlaybackFiles([files[0]]).subtitles).toEqual([]);
    for (const names of [["only.srt"], ["a.mp4", "b.mov"], ["a.mp4", "a.zip"]]) {
      expect(() => localPlaybackFiles(names.map(file))).toThrow();
    }
  });
  it("recognizes TTML extensions for matching media sidecars", () => {
    const files = ["Movie.mp4", "Other.ttml", "Movie.zh.dfxp", "Movie.XML"].map(file);
    expect(localPlaybackFiles(files).subtitles).toEqual([files[3], files[2]]);
  });
  it("decodes UTF-8, BOM UTF-16 and explicit GB18030 with strict error handling", () => {
    expect(decodeCaptionFile(new TextEncoder().encode("字幕"), "unicode")).toBe("字幕");
    for (const bytes of [[0xff, 0xfe, 0x57, 0x5b], [0xfe, 0xff, 0x5b, 0x57]]) {
      expect(decodeCaptionFile(Uint8Array.from(bytes), "unicode")).toBe("字");
      expect(() => decodeCaptionFile(Uint8Array.from(bytes), "gb18030")).toThrow();
    }
    const legacy = Uint8Array.of(0xd7, 0xd6, 0xc4, 0xbb);
    expect(decodeCaptionFile(legacy, "gb18030")).toBe("字幕");
    for (const bytes of [legacy, Uint8Array.of(0xff, 0xfe, 0x00, 0xd8), Uint8Array.of(0x61, 0x00)]) {
      expect(() => decodeCaptionFile(bytes, "unicode")).toThrow();
    }
  });
});

it("carries named and inline ASS strikeout through WebVTT and timing offsets", () => {
  const source = String.raw`[V4+ Styles]
Format: Name,StrikeOut,PrimaryColour
Style: Marked,-1,&H00112233
[Events]
Format: Start,End,Style,Text
Dialogue: 0:00:01.00,0:00:02.00,Marked,Old{\s0}New{\s1\u1}<Both>{\r}Reset
Dialogue: 0:00:03.00,0:00:04.00,Unknown,Plain{\s1\unsupported} still plain`;
  const vtt = toWebVtt(source, "strike.ass");
  const rule = "::cue(.assstrike) { text-decoration: line-through; }";
  const cue = "<c.assfg0.assstrike>Old</c><c.assfg0>New</c>" +
    "<c.assfg0.assstrike><u>&lt;Both&gt;</u></c><c.assfg0.assstrike>Reset</c>";
  expect(vtt).toContain(rule);
  expect(vtt).toContain(cue);
  expect(vtt).toContain("00:00:03.000 --> 00:00:04.000\nPlain still plain");
  expect(vtt).not.toContain("<s>");
  const shifted = shiftWebVtt(vtt, 0.5);
  expect(shifted).toContain(rule);
  expect(shifted).toContain("00:00:01.500 --> 00:00:02.500\n" + cue);
  expect(toWebVtt(source.replace("Marked,-1", "Marked,0").replace("{\\s1\\u1}", "{\\u1}"), "strike.ass"))
    .not.toContain("assstrike");
});

it("renders bounded ASS primary colours, preserves style opacity, and shifts styled cues", () => {
  const input = [
    "[V4+ Styles]", "Format: Name, PrimaryColour, Bold", "Style: Named,&H80223344,-1",
    "[Events]", "Format: Start, End, Style, Text",
    String.raw`Dialogue: 0:00:01.00,0:00:04.00,Named,Base{\c&H112233&\b0}Changed{\1c&HFF0000&}Blue{\1c}Colour reset{\r}Style reset`
  ].join("\n");
  const captions = toWebVtt(input, "fixture.ass");
  const [header, style, cue] = captions.trimEnd().split("\n\n");
  expect(header).toBe("WEBVTT");
  expect(style).toBe([
    "STYLE", "::cue(.assfg0) { color: rgba(68, 51, 34, 0.49804); }",
    "::cue(.assfg1) { color: rgba(51, 34, 17, 0.49804); }",
    "::cue(.assfg2) { color: rgba(0, 0, 255, 0.49804); }"
  ].join("\n"));
  expect(cue).toContain("<c.assfg0><b>Base</b></c><c.assfg1>Changed</c><c.assfg2>Blue</c>" +
    "<c.assfg0>Colour reset</c><c.assfg0><b>Style reset</b></c>");
  const shifted = shiftWebVtt(captions, 1.5);
  expect(shifted).toContain(style + "\n\n00:00:02.500 --> 00:00:05.500");
  expect(shifted).toContain("<c.assfg1>Changed</c>");
});

it("composes static ASS transparency independently of colour and preserves it across offsets", () => {
  const source = String.raw`[V4+ Styles]
Format: Name,PrimaryColour
Style: Tinted,&H80112233
[Events]
Format: Start,End,Style,Text
Dialogue: 0:00:01.00,0:00:03.00,Tinted,Base{\alpha&HFF&}Hidden{\c&H0000ff&}Red hidden{\1a&H00&}Red opaque{\1a}Red default{\alpha&H40\c}Tint reduced{\r}Base again
Dialogue: 0:00:04.00,0:00:06.00,Unknown,Plain{\b1\1a&Hzz&} still plain{\1a&h80}White{\alpha}Plain again`;
  const vtt = toWebVtt(source, "alpha.ass");
  const expected = [
    "rgba(51, 34, 17, 0.49804)", "rgba(51, 34, 17, 0.00000)", "rgba(255, 0, 0, 0.00000)",
    "rgba(255, 0, 0, 1.00000)", "rgba(255, 0, 0, 0.49804)", "rgba(51, 34, 17, 0.74902)",
    "rgba(255, 255, 255, 0.49804)"
  ];
  expected.forEach((rgba, index) => expect(vtt).toContain("::cue(.assfg" + index + ") { color: " + rgba + "; }"));
  const cue = "<c.assfg0>Base</c><c.assfg1>Hidden</c><c.assfg2>Red hidden</c>" +
    "<c.assfg3>Red opaque</c><c.assfg4>Red default</c><c.assfg5>Tint reduced</c><c.assfg0>Base again</c>";
  expect(vtt).toContain(cue);
  expect(vtt).toContain("Plain still plain<c.assfg6>White</c>Plain again");
  expect(vtt).not.toContain("<b>");
  const shifted = shiftWebVtt(vtt, 0.5);
  expect(shifted).toContain("00:00:01.500 --> 00:00:03.500\n" + cue);
  expect(shifted).toContain(expected[1]);
});

it("rejects malformed mixed ASS colour blocks without injecting style or dropping cue text", () => {
  const captions = toWebVtt([
    "[V4+ Styles]", "Format: Name, PrimaryColour", "Style: Bad,&H12345g",
    "[Events]", "Format: Start, End, Style, Text",
    String.raw`Dialogue: 0:00:01.00,0:00:03.00,Bad,Plain{\b1\c&H0000ZZ&}<o>{\c&H0000ff&}Red{\c}Default`
  ].join("\n"), "fixture.ass");
  expect(captions).toContain("Plain&lt;o&gt;<c.assfg0>Red</c>Default");
  expect(captions).not.toContain("<b>");
  expect(captions.match(/::cue\(/g)).toHaveLength(1);
});

it("keeps text past the ASS colour palette limit and reuses earlier colours", () => {
  const rows = Array.from({length: 130}, (_, id) =>
    "Dialogue: 0:00:01.00,0:00:03.00,{\\c&H" + id.toString(16).padStart(6, "0") + "&}Cue " + id);
  rows.push("Dialogue: 0:00:01.00,0:00:03.00,{\\c&H000000&}Known colour");
  const captions = toWebVtt(["[Events]", "Format: Start, End, Text", ...rows].join("\n"), "fixture.ass");
  expect(captions.match(/::cue\(/g)).toHaveLength(128);
  expect(captions).toContain("\nCue 129\n");
  expect(captions).toContain("<c.assfg0>Known colour</c>");
});
