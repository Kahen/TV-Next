type CaptionTag = "b" | "i" | "u" | "s";
type AssPoint = {x: number; y: number};
type AssColour = {bgr: number; opacity: number};
type AssStyle = {tags: CaptionTag[]; alignment?: number; colour?: AssColour};
const defaultStyle: AssStyle = {tags: []};

/** Only bounded numbers and fixed vocabulary may become WebVTT settings. */
function alignmentSettings(alignment: number | undefined, point?: AssPoint): string {
  if (alignment === undefined && !point) return "";
  const keypad = alignment ?? 2;
  const column = (keypad - 1) % 3;
  const row = Math.floor((keypad - 1) / 3);
  const line = point ? point.y : [95, 50, 5][row];
  const position = point ? point.x : [5, 50, 95][column];
  const lineAlignment = ["end", "center", "start"][row];
  const positionAlignment = ["line-left", "center", "line-right"][column];
  const align = ["left", "center", "right"][column];
  return " line:" + line + "%," + lineAlignment + " position:" + position + "%," + positionAlignment + " align:" + align;
}

function assScriptResolution(lines: string[]): AssPoint | undefined {
  let inInfo = false;
  let x: number | undefined, y: number | undefined;
  for (const raw of lines) {
    const line = raw.trim();
    if (/^\[[^\]]+\]$/.test(line)) {
      if (inInfo || /^\[Events\]$/i.test(line)) break;
      inInfo = /^\[Script Info\]$/i.test(line);
      continue;
    }
    if (!inInfo) continue;
    const entry = /^PlayRes([XY])\s*:\s*(.*)$/i.exec(line);
    if (!entry) continue;
    const value = /^[0-9]{1,5}$/.test(entry[2]) ? Number(entry[2]) : NaN;
    if (!(value >= 1 && value <= 16384)) return undefined;
    if (entry[1].toLowerCase() === "x") {
      if (x !== undefined) return undefined;
      x = value;
    } else {
      if (y !== undefined) return undefined;
      y = value;
    }
  }
  return x !== undefined && y !== undefined ? {x, y} : undefined;
}

function assCuePoint(token: string, resolution: AssPoint | undefined): AssPoint | undefined {
  if (!resolution) return undefined;
  const match = /^pos\([ \t]*([0-9]{1,5}(?:\.[0-9]{1,4})?)[ \t]*,[ \t]*([0-9]{1,5}(?:\.[0-9]{1,4})?)[ \t]*\)$/.exec(token);
  if (!match) return undefined;
  const x = Number(match[1]), y = Number(match[2]);
  if (x > resolution.x || y > resolution.y) return undefined;
  return {x: Math.round(x / resolution.x * 10000) / 100, y: Math.round(y / resolution.y * 10000) / 100};
}
/** SSA uses bit-coded rows, not the ASS numeric keypad. */
function legacyAlignment(value: string | undefined): number | undefined {
  switch (value) {
    case "1": return 1;
    case "2": return 2;
    case "3": return 3;
    case "5": return 7;
    case "6": return 8;
    case "7": return 9;
    case "9": return 4;
    case "10": return 5;
    case "11": return 6;
  }
}

function inlineAlignment(token: string): number | undefined {
  if (/^an[1-9]$/.test(token)) return Number(token[2]);
  if (!token.startsWith("a")) return undefined;
  const legacy = token.slice(1);
  // libass follows VSFilter for the two otherwise invalid inline values.
  return legacy === "4" || legacy === "8" ? 7 : legacyAlignment(legacy);
}
const styleFlags: ReadonlyArray<readonly [string, CaptionTag]> = [
  ["bold", "b"], ["italic", "i"], ["underline", "u"], ["strikeout", "s"]
];

function assHex(value: string, allowAlpha: boolean): number | undefined {
  const match = (allowAlpha ? /^&[Hh]([0-9a-fA-F]{8}|[0-9a-fA-F]{6})&?$/ :
    /^&[Hh]([0-9a-fA-F]{6})&?$/).exec(value);
  return match ? Number.parseInt(match[1], 16) : undefined;
}
function styleColour(value: string): AssColour | undefined {
  const hex = assHex(value, true);
  return hex === undefined ? undefined : {bgr: hex & 0xffffff, opacity: 255 - (hex >>> 24)};
}
function inlineColour(token: string): number | undefined {
  if (token.startsWith("1c")) return assHex(token.slice(2), false);
  if (token.startsWith("c")) return assHex(token.slice(1), false);
  return undefined;
}

function inlinePrimaryAlpha(token: string): number | undefined {
  const match = /^(?:1a|alpha)&[Hh]([0-9a-fA-F]{2})&?$/.exec(token);
  return match ? Number.parseInt(match[1], 16) : undefined;
}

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
      alignment: modernStyles ? (/^[1-9]$/.test(value ?? "") ? Number(value) : undefined) : legacyAlignment(value),
      colour: modernStyles ? styleColour(cells[fields.indexOf("primarycolour")] ?? "") : undefined
    });
  }
  return styles;
}

/** Convert bounded ASS/SSA Dialogue to WebVTT, with fixed markup and cue settings. */
export function assToWebVtt(input: string): string {
  let events = false;
  let fields: string[] = [];
  const cues: string[] = [];
  const classes = new Map<number, string>();
  let usesStrikeout = false;
  function colourClass(colour: AssColour): string | undefined {
    const key = colour.bgr * 256 + colour.opacity;
    const existing = classes.get(key);
    if (existing) return existing;
    // One bounded, generated palette per track. Extra colours use the browser default.
    if (classes.size >= 128) return undefined;
    const name = "assfg" + classes.size;
    classes.set(key, name);
    return name;
  }
  const lines = input.replace(/\r\n?/g, "\n").split("\n");
  const styles = namedAssStyles(lines);
  const resolution = assScriptResolution(lines);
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
    const {payload, alignment, point, strikeout} = renderAssText(cells[fields.length - 1],
      styles.get(cells[fields.indexOf("style")]) ?? defaultStyle, colourClass, resolution);
    if (!payload) continue;
    usesStrikeout ||= strikeout;
    cues.push(formatAssTime(start) + " --> " + formatAssTime(end) + alignmentSettings(alignment, point) + "\n" + payload);
    if (cues.length === 5000) break;
  }
  if (!cues.length) throw new Error("未找到可识别的 ASS/SSA 时间轴。");
  // Names and declaration values are generated solely from bounded integers.
  const rules = Array.from(classes, ([key, name]) => {
    const opacity = ((key & 255) / 255).toFixed(5);
    return "::cue(." + name + ") { color: rgba(" + ((key >>> 8) & 255) + ", " + ((key >>> 16) & 255) +
      ", " + (key >>> 24) + ", " + opacity + "); }";
  });
  // A fixed WebVTT cue class (there is no <s> cue tag). It composes with the colour palette.
  if (usesStrikeout) rules.push("::cue(.assstrike) { text-decoration: line-through; }");
  return "WEBVTT\n\n" + (rules.length ? "STYLE\n" + rules.join("\n") + "\n\n" : "") + cues.join("\n\n") + "\n";
}
function renderAssText(value: string, namedStyle: AssStyle, colourClass: (colour: AssColour) => string | undefined,
                       resolution?: AssPoint):
    {payload: string; alignment?: number; point?: AssPoint; strikeout: boolean} {
  const active = new Set(namedStyle.tags);
  let colour = namedStyle.colour;
  let alphaOverride: number | undefined;
  let alignment = namedStyle.alignment;
  let point: AssPoint | undefined;
  let offset = 0, budget = 2000, changes = 0;
  let visible = false, strikeout = false;
  const segments: string[] = [];
  const append = (raw: string) => {
    let chunk = raw.replace(/\\[Nn]/g, "\n").replace(/\\h/g, "\u00a0");
    if (!visible) chunk = chunk.trimStart();
    chunk = chunk.slice(0, budget);
    if (!chunk) return;
    budget -= chunk.length;
    visible ||= chunk.trim().length > 0;
    const escaped = chunk.replace(/&/g, "&amp;").replace(/</g, "&lt;").replace(/>/g, "&gt;");
    const tags = styleFlags.map(([, tag]) => tag).filter(tag => tag !== "s" && active.has(tag));
    const marked = active.has("s");
    strikeout ||= marked;
    // ASS stores transparency, not opacity. Keep the foreground override independent of RGB.
    const effective = alphaOverride === undefined ? colour :
      {bgr: colour?.bgr ?? 0xffffff, opacity: 255 - alphaOverride};
    const className = [effective && colourClass(effective), marked && "assstrike"].filter(Boolean).join(".");
    const styled = tags.map(tag => `<${tag}>`).join("") + escaped +
      tags.reverse().map(tag => `</${tag}>`).join("");
    segments.push(className ? "<c." + className + ">" + styled + "</c>" : styled);
  };
  blocks: for (const block of value.matchAll(/\{(\\[^{}]*)\}/g)) {
    append(value.slice(offset, block.index));
    if (budget === 0) break;
    offset = block.index + block[0].length;
    const command = block[1];
    // Do not interpret animation arguments or similarly named tags such as \blur.
    if (changes >= 128 || command.length > 192) continue;
    const tokens = command.split("\\").slice(1);
    if (tokens.length > 12) continue;
    let nextPoint: AssPoint | undefined;
    for (const token of tokens) {
      if (/^(?:[bius][01]|r|1?c|1a|alpha)$/.test(token) || inlineAlignment(token) !== undefined ||
          inlineColour(token) !== undefined || inlinePrimaryAlpha(token) !== undefined) continue;
      if (nextPoint) continue blocks;
      nextPoint = assCuePoint(token, resolution);
      if (!nextPoint) continue blocks;
    }
    changes++;
    if (nextPoint) point = nextPoint;
    let blockAlignmentSeen = false;
    for (const token of tokens) {
      if (token === "r") {
        active.clear();
        namedStyle.tags.forEach(tag => active.add(tag));
        colour = namedStyle.colour;
        alphaOverride = undefined;
      } else if (token === "1a" || token === "alpha") {
        alphaOverride = undefined;
      } else if (token.startsWith("1a") || token.startsWith("alpha")) {
        alphaOverride = inlinePrimaryAlpha(token);
      } else if (token === "c" || token === "1c") {
        colour = namedStyle.colour;
      } else if (token.startsWith("c") || token.startsWith("1c")) {
        const bgr = inlineColour(token);
        if (bgr !== undefined) colour = {bgr, opacity: colour?.opacity ?? 255};
      } else if (token.startsWith("a")) {
        if (!blockAlignmentSeen) alignment = inlineAlignment(token);
        blockAlignmentSeen = true;
      } else if (!token.startsWith("pos")) {
        const tag = token[0] as CaptionTag;
        if (token[1] === "1") active.add(tag);
        else active.delete(tag);
      }
    }
  }
  if (budget > 0) append(value.slice(offset).trimEnd());
  // Blank lines delimit WebVTT cues, so do not let ASS line breaks end a cue.
  const payload = visible ? segments.join("").trim().replace(/\n(?:[ \t]*\n)+/g, "\n") : "";
  return {payload, alignment, point, strikeout};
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
