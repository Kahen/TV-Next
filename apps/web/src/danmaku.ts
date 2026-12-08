export interface DanmakuComment { time: number; mode: 1 | 4 | 5 | 6; color: string; size: number; text: string }
export interface DanmakuSource { name: string; url: string }
const LIMIT = 20_000;
/** FongMi DanmakuData: XML p=time(seconds),mode,size,color,...; dandanplay comments are accepted too. */
export function parseDanmaku(text: string): DanmakuComment[] {
  if (new TextEncoder().encode(text).length > 2_097_152) throw new Error("弹幕文件最多 2 MiB");
  const output: DanmakuComment[] = [];
  function add(p: string, message: unknown, dandan = false) {
    if (output.length >= LIMIT || typeof message !== "string") return;
    const values = p.split(",");
    const time = Number(values[0]), mode = Number(values[1]);
    const color = Number(values[dandan ? 2 : 3]), size = dandan ? 25 : Number(values[2]);
    if (!Number.isFinite(time) || time < 0 || time > 604800 || ![1, 4, 5, 6].includes(mode) ||
      !Number.isInteger(color) || color < 0 || color > 0xffffff || !Number.isFinite(size)) return;
    const content = message.replace(/[\x00-\x08\x0b-\x1f\x7f]/g, "").trim().slice(0, 300);
    if (content) output.push({ time, mode: mode as DanmakuComment["mode"], color: "#" + color.toString(16).padStart(6, "0"), size: Math.max(12, Math.min(48, size)), text: content });
  }
  if (text.trim().startsWith("<")) {
    if (/<!DOCTYPE|<!ENTITY/i.test(text)) throw new Error("弹幕 XML 不允许 DTD 或外部实体");
    const doc = new DOMParser().parseFromString(text, "application/xml");
    if (doc.querySelector("parsererror")) throw new Error("弹幕 XML 无效");
    const nodes = doc.querySelectorAll("d[p]");
    if (nodes.length > LIMIT) throw new Error("弹幕数量最多 20000 条");
    nodes.forEach(node => add(node.getAttribute("p") || "", node.textContent));
  } else {
    const root: unknown = JSON.parse(text);
    const comments = Array.isArray(root) ? root : root && typeof root === "object" && "comments" in root ? (root as {comments: unknown}).comments : null;
    if (!Array.isArray(comments) || comments.length > LIMIT) throw new Error("弹幕 JSON 需要 comments 数组，最多 20000 条");
    for (const row of comments) {
      if (row && typeof row === "object" && typeof row.p === "string") add(row.p, row.m ?? row.text, true);
    }
  }
  return output.sort((a, b) => a.time - b.time);
}
/** Keep the attached source first when the combined count hits the display budget. */
export function combineDanmaku(attached: DanmakuComment[], searched: DanmakuComment[]): DanmakuComment[] {
  return [...attached, ...searched.slice(0, Math.max(0, LIMIT - attached.length))]
    .sort((a, b) => a.time - b.time);
}
export const danmakuModeChoices = [
  {mode: 1, bit: 1, label: "普通滚动弹幕"},
  {mode: 5, bit: 2, label: "顶部固定弹幕"},
  {mode: 4, bit: 4, label: "底部固定弹幕"},
  {mode: 6, bit: 8, label: "反向滚动弹幕"},
] as const;
const danmakuModesKey = "tv-next-danmaku-mode-mask-v1";
const allDanmakuModes = 15;
const modeBits = Object.fromEntries(danmakuModeChoices.map(({mode, bit}) => [mode, bit])) as Record<DanmakuComment["mode"], number>;

export function loadDanmakuModes(): number {
  try {
    const stored = localStorage.getItem(danmakuModesKey);
    const mask = Number(stored);
    if (String(mask) === stored && Number.isInteger(mask) && mask >= 0 && mask <= allDanmakuModes) return mask;
  } catch { /* session only */ }
  return allDanmakuModes;
}

export function saveDanmakuModes(mask: number) {
  try { localStorage.setItem(danmakuModesKey, String(mask)); } catch { /* session only */ }
}

/** Filter before lane allocation so hidden comments never displace visible ones. */
export function filterDanmaku(comments: DanmakuComment[], mask: number, blocked: string): DanmakuComment[] {
  const words = blocked.split(/[,，\n]/).map(s => s.trim()).filter(Boolean);
  return comments.filter(c => (mask & modeBits[c.mode]) !== 0 && !words.some(word => c.text.includes(word)));
}

const timingKey = "tv-next-danmaku-timing-v1";
export const danmakuTimingLimits = {
  fixedDuration: {min: 2, max: 10, defaultValue: 5},
  maxOnScreen: {min: 10, max: 500, defaultValue: 150},
} as const;
export type DanmakuTiming = {[K in keyof typeof danmakuTimingLimits]: number};

export function boundedDanmakuTiming(key: keyof DanmakuTiming, value: unknown): number {
  const limits = danmakuTimingLimits[key];
  return typeof value === "number" && Number.isFinite(value)
    ? Math.max(limits.min, Math.min(limits.max, Math.round(value))) : limits.defaultValue;
}

export function loadDanmakuTiming(): DanmakuTiming {
  let saved: Partial<DanmakuTiming> | null = null;
  try { saved = JSON.parse(localStorage.getItem(timingKey) ?? "null"); } catch { /* defaults */ }
  return {
    fixedDuration: boundedDanmakuTiming("fixedDuration", saved?.fixedDuration),
    maxOnScreen: boundedDanmakuTiming("maxOnScreen", saved?.maxOnScreen),
  };
}

export function saveDanmakuTiming(timing: DanmakuTiming) {
  try { localStorage.setItem(timingKey, JSON.stringify({
    fixedDuration: boundedDanmakuTiming("fixedDuration", timing.fixedDuration),
    maxOnScreen: boundedDanmakuTiming("maxOnScreen", timing.maxOnScreen),
  })); } catch { /* session only */ }
}

const lineLimitsKey = "tv-next-danmaku-line-limits-v1";
export const danmakuLineChoices = [
  {key: "scroll", max: 20, label: "滚动弹幕行数上限"},
  {key: "top", max: 10, label: "顶部弹幕行数上限"},
  {key: "bottom", max: 10, label: "底部弹幕行数上限"},
] as const;
export type DanmakuLineLimits = Record<(typeof danmakuLineChoices)[number]["key"], number>;

function normalizeLineLimits(value: unknown): DanmakuLineLimits {
  const input = value && typeof value === "object" ? value as Partial<DanmakuLineLimits> : {};
  const limits: DanmakuLineLimits = {scroll: 0, top: 0, bottom: 0};
  for (const {key, max} of danmakuLineChoices) {
    const number = input[key];
    if (typeof number === "number" && Number.isFinite(number)) limits[key] = Math.max(0, Math.min(max, Math.round(number)));
  }
  return limits;
}

export function loadDanmakuLineLimits(): DanmakuLineLimits {
  try { return normalizeLineLimits(JSON.parse(localStorage.getItem(lineLimitsKey) ?? "null")); }
  catch { return normalizeLineLimits(null); }
}

export function saveDanmakuLineLimits(limits: DanmakuLineLimits) {
  try { localStorage.setItem(lineLimitsKey, JSON.stringify(normalizeLineLimits(limits))); } catch { /* session only */ }
}

export interface ScheduledComment extends DanmakuComment { lane: number; width: number; end: number }
/** Lane placement is computed from media timestamps, so pause, seek and speed changes stay synchronized. */
export function scheduleDanmaku(comments: DanmakuComment[], width: number, lanes: number, duration: number,
  measure: (text: string) => number, timing?: DanmakuTiming, lineLimits?: DanmakuLineLimits): ScheduledComment[] {
  const available = (limit?: number) => limit ? Math.min(lanes, limit) : lanes;
  const scrolling: (ScheduledComment | undefined)[] = Array(available(lineLimits?.scroll));
  const fixedTop: number[] = Array(available(lineLimits?.top)).fill(-Infinity);
  const fixedBottom: number[] = Array(available(lineLimits?.bottom)).fill(-Infinity);
  const output: ScheduledComment[] = [];
  // Each duration class expires in start order; the combined active count is
  // independent of lane availability and can be advanced in amortized O(1).
  const fixedEnds: number[] = [], scrollingEnds: number[] = [];
  let fixedHead = 0, scrollingHead = 0;
  for (const item of comments) {
    const fixed = item.mode === 4 || item.mode === 5;
    if (timing) {
      while (fixedHead < fixedEnds.length && fixedEnds[fixedHead] <= item.time) fixedHead++;
      while (scrollingHead < scrollingEnds.length && scrollingEnds[scrollingHead] <= item.time) scrollingHead++;
      if (fixedEnds.length - fixedHead + scrollingEnds.length - scrollingHead >= timing.maxOnScreen) continue;
    }
    const lifetime = fixed ? (timing?.fixedDuration ?? duration) : duration;
    const end = item.time + lifetime;
    const textWidth = Math.max(1, measure(item.text));
    let lane = -1;
    if (fixed) {
      const available = item.mode === 4 ? fixedBottom : fixedTop;
      lane = available.findIndex(end => end <= item.time);
      if (lane >= 0) available[lane] = end;
    } else {
      lane = scrolling.findIndex(prev => !prev || prev.end <= item.time || prev.mode === item.mode &&
        item.time - prev.time >= Math.max(prev.width / ((width + prev.width) / duration), duration - width / ((width + textWidth) / duration)));
    }
    if (lane < 0) continue;
    const scheduled = { ...item, width: textWidth, lane, end };
    output.push(scheduled);
    if (timing) (fixed ? fixedEnds : scrollingEnds).push(end);
    if (!fixed) scrolling[lane] = scheduled;
  }
  return output;
}
