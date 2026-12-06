const ttmlNamespaces = new Set(["http://www.w3.org/ns/ttml", "http://www.w3.org/2006/10/ttaf1"]);
const parameterNamespaces = ["http://www.w3.org/ns/ttml#parameter", "http://www.w3.org/2006/10/ttaf1#parameter"];

function parseTime(value: string): number | null {
  const clock = /^(\d{2,4}):([0-5]\d):([0-5]\d)(\.\d{1,6})?$/.exec(value);
  const offset = /^(\d{1,8}(?:\.\d{1,6})?)(ms|h|m|s)$/.exec(value);
  const units = { h: 3_600_000, m: 60_000, s: 1_000, ms: 1 };
  const time = clock ? (Number(clock[1]) * 3600 + Number(clock[2]) * 60 +
    Number(clock[3]) + Number(clock[4] ?? 0)) * 1000
    : offset ? Number(offset[1]) * units[offset[2] as keyof typeof units] : NaN;
  return Number.isFinite(time) && time < 36_000_000_000 ? Math.round(time) : null;
}

function clock(ms: number): string {
  const parts = [Math.floor(ms / 3_600_000), Math.floor(ms / 60_000) % 60, Math.floor(ms / 1000) % 60];
  return parts.map(part => String(part).padStart(2, "0")).join(":") + "." + String(ms % 1000).padStart(3, "0");
}

function isTimed(node: Element): boolean {
  return ["begin", "end", "dur"].some(attribute => node.hasAttribute(attribute)) ||
    (node.hasAttribute("timeContainer") && node.getAttribute("timeContainer") !== "par");
}

function cueText(paragraph: Element, namespace: string): string | null {
  const lines: string[] = [""];
  let chars = 0;
  let nodes = 0;
  function read(parent: Element, depth: number): boolean {
    if (depth > 16) return false;
    for (let item = parent.firstChild; item; item = item.nextSibling) {
      if (++nodes > 1024) return false;
      if (item.nodeType === 3 || item.nodeType === 4) {
        const text = (item.nodeValue ?? "").slice(0, 2000 - chars).replace(/[\t\n\r ]+/g, " ");
        lines[lines.length - 1] += text;
        chars += text.length;
      } else if (item.nodeType === 1) {
        const element = item as Element;
        if (element.namespaceURI !== namespace) continue;
        if (isTimed(element)) return false;
        if (element.localName === "br" && chars < 2000) { lines.push(""); chars++; }
        if (element.localName === "span" && !read(element, depth + 1)) return false;
      }
    }
    return true;
  }
  if (!read(paragraph, 0)) return null;
  return lines.map(line => line.replace(/ +/g, " ").trim()).filter(Boolean).join("\n")
    .replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
}

/** Decode a bounded, media-time text subset. Never attach source XML to the DOM. */
export function ttmlToWebVtt(source: string): string {
  if (/<!\s*(?:DOCTYPE|ENTITY)\b/i.test(source)) throw new Error("TTML 字幕不接受 DTD 或 XML 实体声明。");
  const document = new DOMParser().parseFromString(source, "application/xml");
  const root = document.documentElement;
  const namespace = root?.namespaceURI ?? "";
  if (root?.localName !== "tt" || !ttmlNamespaces.has(namespace) || document.doctype ||
      document.getElementsByTagNameNS("*", "parsererror").length > 0 || isTimed(root) ||
      parameterNamespaces.some(ns => (root.getAttributeNS(ns, "timeBase") ?? "media") !== "media")) {
    throw new Error("仅支持使用媒体时间的 TTML/DFXP 文本字幕。");
  }
  const cues: {start: number; end: number; text: string}[] = [];
  const paragraphs = root.getElementsByTagNameNS(namespace, "p");
  for (let i = 0; i < Math.min(paragraphs.length, 12_000) && cues.length < 5_000; i++) {
    const paragraph = paragraphs[i];
    // Only direct body/div structure with untimed ancestors: no inherited or
    // sequential timing, metadata text, or foreign XML enters the track.
    let parent = paragraph.parentElement, depth = 0;
    while (parent?.namespaceURI === namespace && parent.localName === "div" && depth++ < 16 && !isTimed(parent)) {
      parent = parent.parentElement;
    }
    if (parent?.parentElement !== root || parent.localName !== "body" ||
        parent.namespaceURI !== namespace || isTimed(parent) ||
        (paragraph.getAttribute("timeContainer") ?? "par") !== "par") continue;
    const start = parseTime(paragraph.getAttribute("begin") ?? "");
    const endValue = paragraph.getAttribute("end"), durationValue = paragraph.getAttribute("dur");
    const absoluteEnd = endValue === null ? Infinity : parseTime(endValue);
    const duration = durationValue === null ? Infinity : parseTime(durationValue);
    if (start === null || absoluteEnd === null || duration === null) continue;
    const end = Math.min(absoluteEnd, start + duration);
    if (end <= start || end >= 36_000_000_000) continue;
    const text = cueText(paragraph, namespace);
    if (text) cues.push({start, end, text});
  }
  if (!cues.length) throw new Error("未找到可识别的 TTML/DFXP 时间轴。");
  cues.sort((a, b) => a.start - b.start);
  return "WEBVTT\n\n" + cues.map(cue => clock(cue.start) + " --> " + clock(cue.end) + "\n" + cue.text).join("\n\n") + "\n";
}
