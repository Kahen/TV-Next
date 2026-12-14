import { useState } from "react";
import type { CrossSiteHit, CrossSiteSearchResult } from "./crossSiteSearch";

function searchableText(value: string): string {
  return value.toLowerCase().normalize("NFD").replace(/\p{M}/gu, "");
}

function emptySearchMessage(result: CrossSiteSearchResult): string {
  if (!result.batches.length) return "当前订阅没有可搜索的已授权站点。";
  if (result.failed.length === result.batches.length) return "所有已请求的站点搜索失败，请重试失败站点。";
  if (result.failed.length) return "已返回的结果中没有匹配项，失败站点可重试。";
  return "已加载的站点结果中未找到匹配项。";
}

export default function CrossSiteResults({result, busy, onSelect, title = "跨站搜索结果"}: {
  result: CrossSiteSearchResult;
  busy: boolean;
  title?: string;
  onSelect: (hit: CrossSiteHit) => void;
}) {
  const [providerKey, setProviderKey] = useState("");
  const [filter, setFilter] = useState("");
  if (!result.items.length) return <p role="status">{emptySearchMessage(result)}</p>;

  const providers = new Map(result.batches.map(({source}) => [source.key, source.name.trim() || source.key]));
  const selected = providers.has(providerKey) ? providerKey : "";
  const needle = searchableText(filter.trim());
  const visible = result.items.filter(({item, siteKey}) =>
    (!selected || selected === siteKey) &&
    (!needle || searchableText(item.name).includes(needle) ||
      searchableText(providers.get(siteKey) ?? siteKey).includes(needle))
  );
  return <section aria-label={title}>
    <h3>{title}</h3>
    <div className="inline-controls">
      <label>筛选已加载的跨站结果<input className="filter-input" type="search" value={filter}
        onChange={event => setFilter(event.target.value)} /></label>
      <label>结果站点<select value={selected} onChange={event => setProviderKey(event.target.value)}>
        <option value="">全部站点</option>
        {Array.from(providers, ([key, name]) => <option key={key} value={key}>{name} · {key}</option>)}
      </select></label>
    </div>
    <p role="status">显示 {visible.length} / {result.items.length} 条。{!visible.length && "没有符合当前筛选的已加载结果。"}</p>
    <div className="media-grid">
      {visible.map(hit => <button key={JSON.stringify([hit.siteKey, hit.item.id])} disabled={busy}
        className="media-tile" onClick={() => onSelect(hit)}>
        <strong>{hit.item.folder ? "📁 " : ""}{hit.item.name}</strong>
        <small>{providers.get(hit.siteKey) ?? hit.siteKey}</small>
      </button>)}
    </div>
  </section>;
}
