import {useMemo, useState} from "react";
import {shiftWebVtt} from "./subtitles";

type TranscriptEntry = {seconds: number; text: string};
const entriesPerPage = 50;
const maxEntries = 5000;
const timestamp = /^(([0-9]{2,6}:)?[0-5][0-9]:[0-5][0-9]\.[0-9]{3})[ \t]+-->[ \t]+(([0-9]{2,6}:)?[0-5][0-9]:[0-5][0-9]\.[0-9]{3})(?:[ \t].*)?$/;

function seconds(value: string): number {
  return value.split(":").reduce((total, part) => total * 60 + Number(part), 0);
}

const entities: Record<string, string> = {amp: "&", lt: "<", gt: ">", nbsp: " ", lrm: "", rlm: ""};
export function captionTranscript(vtt: string, offset: number): {entries: TranscriptEntry[]; truncated: boolean} {
  const entries: TranscriptEntry[] = [];
  if (!vtt || vtt.length > 1_048_576) return {entries, truncated: false};
  for (const block of shiftWebVtt(vtt, offset).split(/\n[ \t]*\n+/)) {
    const lines = block.split("\n");
    if (/^(?:WEBVTT|NOTE|STYLE|REGION)(?:[ \t]|$)/.test(lines[0])) continue;
    const index = lines[0].includes("-->") ? 0 : 1;
    const timing = timestamp.exec(lines[index]?.trim() ?? "");
    if (!timing) continue;
    const start = seconds(timing[1]);
    if (seconds(timing[3]) <= start) continue;
    // Strip WebVTT formatting before decoding entities so a literal escaped
    // angle bracket stays text. Render with React text, never as HTML.
    const text = lines.slice(index + 1).join(" ")
      .replace(/<[^<>\r\n]*>/g, "")
      .replace(/&(amp|lt|gt|nbsp|lrm|rlm);/g, (_, name) => entities[name])
      .replace(/\s+/g, " ").trim().slice(0, 1000);
    if (!text) continue;
    if (entries.length === maxEntries) return {entries, truncated: true};
    entries.push({seconds: start, text});
  }
  return {entries, truncated: false};
}

export function seekToTranscriptCue(video: HTMLVideoElement, position: number): boolean {
  if (!Number.isFinite(position) || position < 0 || video.readyState < 1 ||
      !Number.isFinite(video.duration) || position >= video.duration) return false;
  for (let i = 0; i < video.seekable.length; i++) {
    if (position >= video.seekable.start(i) && position <= video.seekable.end(i)) {
      try { video.currentTime = position; return true; } catch { return false; }
    }
  }
  return false;
}

function timeLabel(seconds: number) {
  const whole = Math.floor(seconds);
  return [Math.floor(whole / 3600), Math.floor(whole / 60) % 60, whole % 60]
    .map(value => String(value).padStart(2, "0")).join(":");
}

export default function CaptionTranscript({vtt, offset, seek}: {
  vtt: string; offset: number; seek: (seconds: number) => boolean;
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  const [page, setPage] = useState(0);
  const [seekFailed, setSeekFailed] = useState(false);
  const result = useMemo(() => open ? captionTranscript(vtt, offset) : null, [open, vtt, offset]);
  const needle = query.trim().toLowerCase();
  const matching = result?.entries.filter(entry => !needle || entry.text.toLowerCase().includes(needle)) ?? [];
  const last = Math.max(0, Math.ceil(matching.length / entriesPerPage) - 1);
  const current = Math.min(last, page);
  const start = current * entriesPerPage;
  return <section aria-label="外挂字幕文本">
    <button aria-expanded={open} onClick={() => {setOpen(!open);setSeekFailed(false);}}>
      {open ? "收起外挂字幕文本" : "展开外挂字幕文本"}
    </button>
    {open && <>
      <label>搜索外挂字幕 <input type="search" maxLength={120} value={query}
        onChange={event => {setQuery(event.target.value);setPage(0);setSeekFailed(false);}} /></label>
      <p role="status">{matching.length ? `匹配 ${matching.length} 条` : "没有匹配的外挂字幕。"}
        {result?.truncated && " 仅显示前 5000 条字幕。"}</p>
      {seekFailed && <p role="alert">播放器当前无法跳到这条字幕。</p>}
      {matching.length > 0 && <ul>
        {matching.slice(start, start + entriesPerPage).map((entry, index) =>
          <li key={start + index}><button onClick={() => setSeekFailed(!seek(entry.seconds))}>
            {timeLabel(entry.seconds)} {entry.text}
          </button></li>)}
      </ul>}
      {last > 0 && <>
        <button disabled={current === 0} onClick={() => setPage(current - 1)}>上一页字幕</button>
        <button disabled={current === last} onClick={() => setPage(current + 1)}>下一页字幕</button>
      </>}
    </>}
  </section>;
}
