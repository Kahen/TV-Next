import {useMemo, useState} from "react";
import {filterDanmaku} from "./danmaku";
import type {DanmakuComment} from "./danmaku";

const pageSize = 50;
const maxComments = 20_000;

type TranscriptRow = {position: number; text: string};

export function danmakuTranscriptRows(
  comments: DanmakuComment[], offset: number, modeMask: number, blocked: string,
): TranscriptRow[] {
  const rows = filterDanmaku(comments.slice(0, maxComments), modeMask, blocked).flatMap(comment => {
    const position = comment.time + offset;
    return Number.isFinite(position) && position >= 0 ? [{position, text: comment.text}] : [];
  }).sort((a, b) => a.position - b.position);
  // Same text in the same adjusted second appears once, at its earliest exact time.
  let second = -1;
  const seen = new Set<string>();
  return rows.filter(row => {
    const currentSecond = Math.floor(row.position);
    if (currentSecond !== second) {
      second = currentSecond;
      seen.clear();
    }
    if (seen.has(row.text)) return false;
    seen.add(row.text);
    return true;
  });
}

export default function DanmakuTranscript({comments, offset, modeMask, blocked, seek}: {
  comments: DanmakuComment[];
  offset: number;
  modeMask: number;
  blocked: string;
  seek: (seconds: number) => boolean;
}) {
  const [open, setOpen] = useState(false);
  const [query, setQuery] = useState("");
  const [page, setPage] = useState(0);
  const [seekFailed, setSeekFailed] = useState(false);
  const visible = useMemo(() => open ? danmakuTranscriptRows(comments, offset, modeMask, blocked) : [],
    [open, comments, modeMask, blocked, offset]);
  const term = query.trim().toLowerCase();
  const matches = useMemo(() => visible.filter(comment => !term || comment.text.toLowerCase().includes(term)), [visible, term]);
  const lastPage = Math.max(0, Math.ceil(matches.length / pageSize) - 1);
  const currentPage = Math.min(page, lastPage);
  const first = currentPage * pageSize;
  return <section aria-label="弹幕文本">
    <button aria-expanded={open} onClick={() => {setOpen(!open);setSeekFailed(false);}}>
      {open ? "收起弹幕文本" : "展开弹幕文本"}
    </button>
    {open && <>
      <label>搜索已加载弹幕 <input type="search" maxLength={120} value={query}
        onChange={event => {setQuery(event.target.value);setPage(0);setSeekFailed(false);}} /></label>
      <p role="status">{matches.length ? `匹配 ${matches.length} 条弹幕` : "没有匹配的弹幕。"}</p>
      {seekFailed && <p role="alert">播放器当前无法跳到这条弹幕。</p>}
      {!!matches.length && <ul>
        {matches.slice(first, first + pageSize).map(({position, text}, index) =>
          <li key={first + index}>
            <button onClick={() => setSeekFailed(!seek(position))}>{position.toFixed(1)} 秒 · {text}</button>
          </li>)}
      </ul>}
      {lastPage > 0 && <>
        <button disabled={currentPage === 0} onClick={() => {setPage(currentPage - 1);setSeekFailed(false);}}>上一页弹幕</button>
        <button disabled={currentPage === lastPage} onClick={() => {setPage(currentPage + 1);setSeekFailed(false);}}>下一页弹幕</button>
      </>}
    </>}
  </section>;
}
