import { useEffect, useRef, useState } from "react";
import type { FormEvent } from "react";
import { requestJson } from "./api";
import type { DanmakuSource } from "./danmaku";

export default function DanmakuSearch({ playback, onSelect }: { playback: AbortSignal; onSelect: (url: string) => void }) {
  const [name, setName] = useState("");
  const [episode, setEpisode] = useState("");
  const [matches, setMatches] = useState<DanmakuSource[]>([]);
  const [status, setStatus] = useState("");
  const [busy, setBusy] = useState(false);
  const request = useRef<AbortController | null>(null);

  useEffect(() => () => { request.current?.abort(); }, []);

  function clearResults() {
    request.current?.abort();
    setMatches([]);
    setStatus("");
    setBusy(false);
  }

  async function search(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const title = name.trim();
    if (!title || playback.aborted) return;
    clearResults();
    const controller = new AbortController();
    request.current = controller;
    const signal = AbortSignal.any([controller.signal, playback]);
    setBusy(true);
    try {
      const found = await requestJson<DanmakuSource[]>("/api/v1/danmaku/search", {name: title, episode: episode.trim()}, signal);
      if (!signal.aborted) {
        setMatches(found);
        if (!found.length) setStatus("没有找到可用的弹幕源。");
      }
    } catch (error) {
      if (!signal.aborted) {
        setStatus(error instanceof Error && /503|service unavailable|no danmaku api configured/i.test(error.message)
          ? "服务器尚未配置弹幕搜索接口。" : "搜索弹幕失败，请稍后重试。");
      }
    } finally {
      if (!signal.aborted) setBusy(false);
    }
  }

  return <details>
    <summary>按片名搜索弹幕</summary>
    <p className="hint">点击搜索时，片名和集数才会发给服务器配置的弹幕接口。搜索结果需手动选择。</p>
    <form onSubmit={event => void search(event)}>
      <label>弹幕片名<input required maxLength={160} value={name}
        onChange={e => { clearResults(); setName(e.target.value); }}/></label>
      <label>弹幕集数（可选）<input maxLength={160} value={episode}
        onChange={e => { clearResults(); setEpisode(e.target.value); }}/></label>
      <button type="submit" disabled={busy || !name.trim()}>搜索弹幕</button>
    </form>
    {busy && <p className="hint" role="status">正在搜索弹幕…</p>}
    {status && <p className="hint" role="status">{status}</p>}
    {matches.length > 0 && <ul aria-label="弹幕搜索结果">
      {matches.map(match => <li key={match.url}><button type="button"
        onClick={() => { if (!playback.aborted) onSelect(match.url); }}>加载 {match.name}</button></li>)}
    </ul>}
  </details>;
}
