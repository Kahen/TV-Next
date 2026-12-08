// @vitest-environment jsdom
import { describe, it, expect } from "vitest";
import { combineDanmaku, danmakuModeChoices, filterDanmaku, loadDanmakuModes, parseDanmaku, saveDanmakuModes, scheduleDanmaku } from "./danmaku";
describe("upstream danmaku compatibility", () => {
  it("uses seconds, mode, size, integer RGB and XML entity decoding", () => {
    expect(parseDanmaku('<i><d p="1.5,1,25,16711680,0">A &amp; B</d><d p="2,5,25,16777215">顶部</d></i>'))
      .toEqual([{time:1.5,mode:1,size:25,color:"#ff0000",text:"A & B"},{time:2,mode:5,size:25,color:"#ffffff",text:"顶部"}]);
  });
  it("accepts dandanplay and rejects script modes, bad colors, DTDs and oversized input", () => {
    expect(parseDanmaku('{"comments":[{"p":"2,1,16777215,uid","m":"hello"}]}')).toHaveLength(1);
    expect(parseDanmaku('<i><d p="1,7,25,0">code</d><d p="NaN,1,25,0">bad</d></i>')).toEqual([]);
    expect(() => parseDanmaku('<!DOCTYPE i [<!ENTITY a SYSTEM "file:///etc/passwd">]><i/>')).toThrow();
    expect(() => parseDanmaku('😀'.repeat(524289))).toThrow();
  });
  it("sorts combined tracks with attached priority within a bounded comment budget", () => {
    const attached = parseDanmaku('<i><d p="2,1,25,0">Attached</d></i>');
    const searched = parseDanmaku('<i><d p="1,1,25,0">Match</d></i>');
    expect(combineDanmaku(attached, searched).map(c=>c.text)).toEqual(["Match","Attached"]);
    const full = combineDanmaku(attached, Array(20_000).fill(searched[0]));
    expect(full).toHaveLength(20_000);
    expect(full.at(-1)?.text).toBe("Attached");
    expect(attached).toHaveLength(1);
  });
  it("filters each supported mode independently before allocating lanes", () => {
    const comments = parseDanmaku('<i><d p="0,1,25,0">right to left</d><d p="0,6,25,0">reverse</d><d p="0,5,25,0">top</d><d p="0,4,25,0">bottom</d></i>');
    for (const {mode, bit} of danmakuModeChoices) {
      expect(filterDanmaku(comments, bit, "").map(comment => comment.mode)).toEqual([mode]);
    }
    expect(filterDanmaku(comments, 0, "")).toEqual([]);
    expect(filterDanmaku(comments, 15, "top，bottom").map(comment => comment.mode)).toEqual([1, 6]);
    const visible = filterDanmaku(comments, 8, "");
    expect(scheduleDanmaku(visible, 800, 1, 8, () => 100).map(comment => comment.text)).toEqual(["reverse"]);
    expect(comments).toHaveLength(4);
  });
  it("stores only a valid mode mask and preserves the all-hidden choice", () => {
    const key = "tv-next-danmaku-mode-mask-v1";
    try {
      expect(loadDanmakuModes()).toBe(15);
      saveDanmakuModes(0);
      expect(loadDanmakuModes()).toBe(0);
      for (const invalid of ["", "01", "16", "-1", "7.5", "1\n", "{}"]) {
        localStorage.setItem(key, invalid);
        expect(loadDanmakuModes()).toBe(15);
      }
    } finally {
      localStorage.removeItem(key);
    }
  });
  it("drops colliding comments, permits free lanes and deterministic seek reconstruction", () => {
    const c = parseDanmaku('<i><d p="0,1,25,0">one</d><d p="0,1,25,0">two</d><d p="9,1,25,0">three</d></i>');
    const scheduled = scheduleDanmaku(c, 800, 1, 8, () => 100);
    expect(scheduled.map(c => c.text)).toEqual(["one", "three"]);
    expect(scheduleDanmaku(c,800,2,8,()=>100)).toHaveLength(3);
    expect(scheduleDanmaku(c,800,1,8,()=>100)).toEqual(scheduled);
  });
});
