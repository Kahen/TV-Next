type CaptionTag = "b" | "i" | "u";
type AssStyle = {tags: CaptionTag[]; alignment?: number};
const defaultStyle: AssStyle = {tags: []};

/** Emit only constant WebVTT settings, with the ASS keypad layout and a safe margin. */
function alignmentSettings(alignment: number | undefined): string {
  if (alignment === undefined) return "";
  const column = (alignment - 1) % 3;
  const row = Math.floor((alignment - 1) / 3);
  const line = ["95%,end", "50%,center", "5%,start"][row];
  const position = ["5%,line-left", "50%,center", "95%,line-right"][column];
  const align = ["left", "center", "right"][column];
  return " line:" + line + " position:" + position + " align:" + align;
}
const styleFlags: ReadonlyArray<readonly [string, CaptionTag]> = [
  ["bold", "b"], ["italic", "i"], ["underline", "u"]
];

function namedAssStyles(lines: string[]): Map<string, AssStyle> {
  const styles = new Map<string, AssStyle>();
  let inStyles = false;
  let modernStyles = false;
  let fields: string[] = [];
  for (const raw of lines) {
    const line = raw.trim();
    if (/^\[[^\]]+\]$/.test(line)) {
      modernStyles = /^\[V4\+ Styles\]$/i.test(line);
      inStyles = /^\[V4\+? Styles\]$/i.test(line);
      fields = [];
      continue;
    }
    if (!inStyles) continue;
    const format = /^Format:\s*(.*)$/i.exec(line);
    if (format) {
      fields = format[1].split(",").map(field => field.trim().toLowerCase());
      continue;
    }
    if (fields.length === 0 || fields.length > 32) continue;
    const style = /^Style:\s*(.*)$/i.exec(line);
    if (!style) continue;
    const cells = style[1].split(",").map(cell => cell.trim());
    const name = cells[fields.indexOf("name")];
    if (cells.length !== fields.length || !name || name.length > 120 ||
        (!styles.has(name) && styles.size >= 128)) continue;
    const value = cells[fields.indexOf("alignment")];
    styles.set(name, {
      tags: styleFlags.flatMap(([key, tag]) => ["-1", "1"].includes(cells[fields.indexOf(key)]) ? [tag] : []),
      alignment: modernStyles && /^[1-9]$/.test(value ?? "") ? Number(value) : undefined
    });
  }
  return styles;
}

/** Convert bounded ASS/SSA Dialogue to WebVTT, with fixed markup and cue settings. */
export function assToWebVtt(input: string): string {
  let events = false;
  let fields: string[] = [];
  const cues: string[] = [];
  const lines = input.replace(/\r\n?/g, "\n").split("\n");
  const styles = namedAssStyles(lines);
  for (const raw of lines) {
    const line = raw.trim();
    if (/^\[[^\]]+\]$/.test(line)) {
      events = /^\[Events\]$/i.test(line);
      fields = [];
      continue;
    }
    if (!events) continue;
    const fmt = /^Format:\s*(.*)$/i.exec(line);
    if (fmt) { fields = fmt[1].split(",").map(field => field.trim().toLowerCase()); continue; }
    const dialogue = /^Dialogue:\s*(.*)$/i.exec(line);
    if (!dialogue || fields.length < 3 || fields.length > 32 || fields.at(-1) !== "text") continue;
    const startIndex = fields.indexOf("start"), endIndex = fields.indexOf("end");
    if (startIndex < 0 || endIndex < 0 || startIndex === endIndex) continue;
    let rest = dialogue[1];
    const cells: string[] = [];
    for (let i = 0; i < fields.length - 1; i++) {
      const comma = rest.indexOf(",");
      if (comma < 0) break;
      cells.push(rest.slice(0, comma).trim());
      rest = rest.slice(comma + 1);
    }
    if (cells.length !== fields.length - 1) continue;
    cells.push(rest);
    const start = parseAssTime(cells[startIndex]), end = parseAssTime(cells[endIndex]);
    if (start === null || end === null || end <= start) continue;
    const {payload, alignment} = renderAssText(cells[fields.length - 1],
      styles.get(cells[fields.indexOf("style")]) ?? defaultStyle);
    if (!payload) continue;
    cues.push(formatAssTime(start) + " --> " + formatAssTime(end) + alignmentSettings(alignment) + "\n" + payload);
    if (cues.length === 5000) break;
  }
  if (!cues.length) throw new Error("未找到可识别的 ASS/SSA 时间轴。");
  return "WEBVTT\n\n" + cues.join("\n\n") + "\n";
}
function renderAssText(value: string, namedStyle: AssStyle): {payload: string; alignment?: number} {
  const active = new Set(namedStyle.tags);
  let alignment = namedStyle.alignment;
  let offset = 0, budget = 2000, changes = 0;
  let visible = false;
  const segments: string[] = [];
  const append = (raw: string) => {
    let chunk = raw.replace(/\\[Nn]/g, "\n").replace(/\\h/g, "\u00a0");
    if (!visible) chunk = chunk.trimStart();
    chunk = chunk.slice(0, budget);
    if (!chunk) return;
    budget -= chunk.length;
    visible ||= chunk.trim().length > 0;
    const escaped = chunk.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    const tags = styleFlags.map(([, tag]) => tag).filter(tag => active.has(tag));
    segments.push(tags.map(tag => `<${tag}>`).join("") + escaped +
      tags.reverse().map(tag => `</${tag}>`).join(""));
  };
  for (const block of value.matchAll(/\{(\\[^{}]*)\}/g)) {
    append(value.slice(offset, block.index));
    if (budget === 0) break;
    offset = block.index + block[0].length;
    const command = block[1];
    // Do not interpret animation arguments or similarly named tags such as \blur.
    if (changes >= 128 || !/^(?:\\(?:[biu][01]|r|an[1-9])){1,12}$/.test(command)) continue;
    changes++;
    let blockAlignmentSeen = false;
    for (const token of command.split("\\").slice(1)) {
      if (token === "r") {
        active.clear();
        namedStyle.tags.forEach(tag => active.add(tag));
      } else if (token.startsWith("an")) {
        if (!blockAlignmentSeen) alignment = Number(token[2]);
        blockAlignmentSeen = true;
      } else {
        const tag = token[0] as CaptionTag;
        if (token[1] === "1") active.add(tag);
        else active.delete(tag);
      }
    }
  }
  if (budget > 0) append(value.slice(offset).trimEnd());
  // Blank lines delimit WebVTT cues, so do not let ASS line breaks end a cue.
  const payload = visible ? segments.join("").trim().replace(/\n(?:[ \t]*\n)+/g, "\n") : "";
  return {payload, alignment};
}
function parseAssTime(value: string): number | null {
  const match = /^(\d{1,2}):(\d{2}):(\d{2})\.(\d{1,2})$/.exec(value);
  if (!match) return null;
  const hour = Number(match[1]), minute = Number(match[2]), second = Number(match[3]);
  if (minute >= 60 || second >= 60) return null;
  const centiseconds = Number(match[4].padEnd(2, "0"));
  return ((hour * 60 + minute) * 60 + second) * 1000 + centiseconds * 10;
}
function formatAssTime(ms: number): string {
  const h = Math.floor(ms / 3_600_000), m = Math.floor(ms / 60_000) % 60;
  const s = Math.floor(ms / 1000) % 60, fraction = ms % 1000;
  return [h, m, s].map(n => String(n).padStart(2, "0")).join(":") + "." + String(fraction).padStart(3, "0");
}
