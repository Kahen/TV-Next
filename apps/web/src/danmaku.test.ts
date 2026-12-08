// @vitest-environment jsdom
import { describe, it, expect } from "vitest";
import { combineDanmaku, danmakuModeChoices, filterDanmaku, loadDanmakuLineLimits, loadDanmakuModes, loadDanmakuTiming, parseDanmaku, saveDanmakuModes, scheduleDanmaku } from "./danmaku";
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
  it("uses separate fixed lifetimes for lane reuse", () => {
    const comments = parseDanmaku('<i><d p="0,5,25,0">Top</d><d p="0,1,25,0">Scroll</d><d p="1,5,25,0">Pending</d><d p="2,5,25,0">Next</d></i>');
    const scheduled = scheduleDanmaku(comments, 800, 1, 8, () => 120, {fixedDuration:2,maxOnScreen:150});
    expect(scheduled.map(c=>[c.text,c.end])).toEqual([["Top",2],["Scroll",8],["Next",4]]);
  });
  it("caps all modes together and frees exactly the comments that have expired", () => {
    const fixed = '<d p="0,5,25,0">Top</d>'.repeat(9);
    const comments = parseDanmaku('<i>'+fixed+'<d p="0,1,25,0">Scroll</d><d p="1,4,25,0">Capped</d>'+
      '<d p="2,6,25,0">Freed</d><d p="3,4,25,0">Bottom</d></i>');
    const scheduled = scheduleDanmaku(comments, 800, 20, 8, () => 120, {fixedDuration:2,maxOnScreen:10});
    expect(scheduled.map(c=>c.text)).not.toContain("Capped");
    expect(scheduled.slice(-3).map(c=>[c.text,c.end])).toEqual([["Scroll",8],["Freed",10],["Bottom",5]]);
  });
  it("limits scroll and reverse together and fixed top and bottom independently", () => {
    const modes = [1,6,5,5,4,4,4];
    const comments = parseDanmaku("<i>"+modes.map((mode,index)=>`<d p="0,${mode},25,0">${index}</d>`).join("")+"</i>");
    const timing = {fixedDuration:5,maxOnScreen:150};
    const normal = scheduleDanmaku(comments, 800, 3, 8, () => 120, timing, {scroll:1,top:1,bottom:2});
    expect(normal.map(c=>c.text)).toEqual(["0","2","4","5"]);
    expect(normal.map(c=>c.lane)).toEqual([0,0,0,1]);
    const automatic = scheduleDanmaku(comments, 800, 3, 8, () => 120, timing, {scroll:0,top:0,bottom:0});
    expect(automatic).toHaveLength(7);
    const small = scheduleDanmaku(comments, 800, 1, 8, () => 120, timing, {scroll:20,top:10,bottom:10});
    expect(small.map(c=>c.lane)).toEqual([0,0,0]);
  });
  it("sanitizes stored line limits and preserves zero as automatic", () => {
    const key = "tv-next-danmaku-line-limits-v1";
    try {
      localStorage.setItem(key, '{"scroll":22,"top":"7","bottom":-2}');
      expect(loadDanmakuLineLimits()).toEqual({scroll:20,top:0,bottom:0});
      localStorage.setItem(key, '{');
      expect(loadDanmakuLineLimits()).toEqual({scroll:0,top:0,bottom:0});
    } finally { localStorage.removeItem(key); }
  });
  it("clamps only supported timing fields and ignores corrupt storage", () => {
    const key = "tv-next-danmaku-timing-v1";
    try {
      localStorage.setItem(key, '{"fixedDuration":100,"maxOnScreen":-1}');
      expect(loadDanmakuTiming()).toEqual({fixedDuration:10,maxOnScreen:10});
      localStorage.setItem(key, '{"fixedDuration":"2","maxOnScreen":null}');
      expect(loadDanmakuTiming()).toEqual({fixedDuration:5,maxOnScreen:150});
      localStorage.setItem(key, '{');
      expect(loadDanmakuTiming()).toEqual({fixedDuration:5,maxOnScreen:150});
    } finally { localStorage.removeItem(key); }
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
