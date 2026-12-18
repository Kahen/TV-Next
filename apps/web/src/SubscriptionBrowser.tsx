import { useEffect, useRef, useState } from "react";
import { hlsTitleKey, readTrackPreferences, saveTrackPreference } from "./hlsTrackPreferences";
import { RequestJsonError, requestJson, supportedSubscriptionSite } from "./api";
import type { Channel, MediaDetail, MediaItem, MediaPage, MediaPlayback, PlaybackQuality, SubscriptionDocument } from "./api";
import type { EpisodeContinuation } from "./subscriptionEpisodes";
import { adjacentSubscriptionEpisode, matchingSubscriptionEpisode, nextSubscriptionLine, restoredSubscriptionEpisode, restoredSubscriptionLine, subscriptionEpisodeDigest, subscriptionLineDigests, visibleSubscriptionEpisodes } from "./subscriptionEpisodes";
import { MAX_SUBSCRIPTION_PAGE, subscriptionPageNumber } from "./subscriptionPagination";
import { initialSiteFilters } from "./subscriptionFilters";
import { retryFailedSearchSites, searchAcrossSites, searchAlternateSites } from "./crossSiteSearch";
import type { CrossSiteSearchResult } from "./crossSiteSearch";
import { interpretSubscriptionAction } from "./subscriptionAction";
import SubscriptionActionQr from "./SubscriptionActionQr";
import CrossSiteResults from "./CrossSiteResults";
import type { SubscriptionActionResult } from "./subscriptionAction";
import type { SiteFilterMap } from "./subscriptionFilters";
import { validMediaUrl } from "./library";
import type { HomeSession } from "./homeApi";
type ActionRequest = {siteKey: string; action: string; content?: string; url?: string};

export default function SubscriptionBrowser({onPlay, onImport, session, getPlaybackOwner, getPlaybackSignal}: {
  session?: HomeSession | null;
  onPlay: (channel: Channel, titleKey?: string, continuation?: EpisodeContinuation) => void;
  onImport?: (channels: Channel[], epgSuggestion?: string, epgTimeZoneSuggestion?: string) => void;
  getPlaybackSignal?: () => AbortSignal;
  getPlaybackOwner?: (continuation: EpisodeContinuation) => {signal: AbortSignal; playing: boolean; position?: number} | undefined;
}) {
  const [url, setUrl] = useState("");
  const [text, setText] = useState("");
  const [doc, setDoc] = useState<SubscriptionDocument | null>(null);
  const [siteKey, setSite] = useState("");
  const [page, setPage] = useState<MediaPage | null>(null);
  const [category, setCategory] = useState("");
  const [filterCatalog,setFilterCatalog]=useState<SiteFilterMap>({});
  const [filters,setFilters]=useState<Record<string,string>>({});
  const [appliedFilters,setAppliedFilters]=useState<Record<string,string>>({});
  const [query, setQuery] = useState("");
  const [appliedSearchQuery, setAppliedSearchQuery] = useState<string | null>(null);
  const [pageDraft, setPageDraft] = useState("");
  const [mode, setMode] = useState("home");
  const [detail, setDetail] = useState<MediaDetail | null>(null);
  const [line, setLine] = useState(0);
  const [autoLineFallback, setAutoLineFallback] = useState(false);
  const autoLineFallbackRef = useRef(false);
  function updateAutoLineFallback(enabled: boolean) {
    // onEnded can outlive the render that installed it.
    autoLineFallbackRef.current = enabled;
    setAutoLineFallback(enabled);
  }
  const [lineFallbackNotice, setLineFallbackNotice] = useState("");
  const [episodeQuery, setEpisodeQuery] = useState("");
  const [episodeOrderKey, setEpisodeOrderKey] = useState<string>();
  const [lineDigests, setLineDigests] = useState<ReadonlyMap<number, string>>(() => new Map());
  const [reverseEpisodeList, setReverseEpisodeList] = useState(false);
  const [reverseEpisodePlayback, setReverseEpisodePlayback] = useState(false);
  const reversePlaybackRef = useRef(false);
  reversePlaybackRef.current = reverseEpisodePlayback;
  function updateEpisodeOrder(kind: "reverseEpisodeList" | "reverseEpisodePlayback", reversed: boolean) {
    if (kind === "reverseEpisodeList") setReverseEpisodeList(reversed);
    else { reversePlaybackRef.current = reversed; setReverseEpisodePlayback(reversed); }
    saveTrackPreference(episodeOrderKey, kind, reversed || undefined);
  }
  const [lastEpisode, setLastEpisode] = useState<number | null>(null);
  const [savedEpisode, setSavedEpisode] = useState<{line: number; index: number} | null>(null);
  const [qualityState, setQualityState] = useState<{options: PlaybackQuality[]; selected: number | null; owner: EpisodeContinuation} | null>(null);
  const [qualityBusy, setQualityBusy] = useState(false);
  const qualityRequest = useRef<AbortController | null>(null);
  const activeQuality = qualityState && detail && lastEpisode !== null && getPlaybackOwner?.(qualityState.owner) ? qualityState : null;
  const latestContinuation = useRef<EpisodeContinuation | null>(null);
  const episodes = detail?.lines[line]?.episodes ?? [];
  const visibleEpisodes = visibleSubscriptionEpisodes(episodes, episodeQuery, reverseEpisodeList);
  const previousEpisode = adjacentSubscriptionEpisode(episodes, lastEpisode, reverseEpisodePlayback ? 1 : -1);
  const nextEpisode = adjacentSubscriptionEpisode(episodes, lastEpisode, reverseEpisodePlayback ? -1 : 1);
  const [currentAction, setCurrentAction] = useState<{id: number; result: SubscriptionActionResult; request: ActionRequest} | null>(null);
  const actionResult = currentAction?.result;
  const [crossSiteSearch, setCrossSiteSearch] = useState<{keyword: string; result: CrossSiteSearchResult} | null>(null);
  const searchMessage = crossSiteSearch && [
    ...(crossSiteSearch.result.failed.length ? ["以下站点未完整返回结果：" + crossSiteSearch.result.failed.join("、")] : []),
    ...crossSiteSearch.result.warnings
  ].join(" · ");
  const alternateRequest = useRef<AbortController | null>(null);
  const [alternates, setAlternates] = useState<CrossSiteSearchResult | null>(null);
  const [alternateBusy, setAlternateBusy] = useState(false);
  const [alternateError, setAlternateError] = useState(false);
  function clearAlternates() {
    alternateRequest.current?.abort(); alternateRequest.current = null;
    setAlternates(null); setAlternateBusy(false); setAlternateError(false);
  }
  useEffect(() => {
    clearAlternates();
    return () => { alternateRequest.current?.abort(); alternateRequest.current = null; };
  }, [doc, siteKey, detail, session?.token]);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const active = useRef<AbortController | null>(null);
  const requestId = useRef(0);
  useEffect(() => () => { active.current?.abort(); qualityRequest.current?.abort(); }, []);
  useEffect(()=>{active.current?.abort();qualityRequest.current?.abort();qualityRequest.current=null;requestId.current++;setBusy(false);setQualityBusy(false);setQualityState(null);setCurrentAction(null);setCrossSiteSearch(null);},[session?.token]);
  function cancelQualityRequest() { qualityRequest.current?.abort(); qualityRequest.current = null; setQualityBusy(false); }
  function start() { cancelQualityRequest(); setQualityState(null); active.current?.abort(); const controller = new AbortController(); active.current = controller; const id = ++requestId.current; setBusy(true); setError(""); setCurrentAction(null); setLineFallbackNotice(""); return { controller, id }; }
  const sourceRequest=<T,>(path:string,data:unknown,signal?:AbortSignal)=>requestJson<T>(path,data,signal,session?.token);
  const body = (key = siteKey) => ({content: doc?.content, url: doc?.url, siteKey: key});
  async function load(content = text, address = url) {
    clearAlternates();
    updateAutoLineFallback(false);
    const {controller, id} = start();
    setCrossSiteSearch(null);
    try {
      const result = await sourceRequest<SubscriptionDocument>("/api/v1/subscriptions/load", { content, url: address }, controller.signal);
      if (id !== requestId.current) return;
      setCurrentAction(null); setDoc(result); setPage(null); setPageDraft(""); setAppliedSearchQuery(null); setDetail(null); setCrossSiteSearch(null); setSite("");setFilterCatalog({});setFilters({});setAppliedFilters({});setCategory("");
    } catch (e) { if (id === requestId.current && !controller.signal.aborted) setError(e instanceof Error ? e.message : "订阅加载失败"); }
    finally { if (id === requestId.current) setBusy(false); }
  }
  async function browse(key: string, op = "home", nextPage = 1, type = category, selectedFilters?:Record<string,string>,
    {bypassCache = false, reuseContext = false}: {bypassCache?: boolean; reuseContext?: boolean} = {}) {
    const same=key===siteKey;
    const keyword = op === "search"
      ? (reuseContext && same && mode === "search" ? appliedSearchQuery : query)?.trim()
      : undefined;
    if (op === "search" && !keyword) return;
    const choices=op!=="category"?{}:selectedFilters??(same&&type===category&&mode==="category"?appliedFilters:initialSiteFilters((same?filterCatalog:{})[type]||[]));
    const {controller, id} = start();
    setCurrentAction(null); setDetail(null); setCrossSiteSearch(null);
    try {
      const result = await sourceRequest<MediaPage>("/api/v1/subscriptions/" + op, {...body(key), page: nextPage, categoryId: type, query: keyword,filters:choices,bypassCache}, controller.signal);
      if (id !== requestId.current) return;
      setPage(result); setPageDraft(String(result.page)); setSite(key); setMode(op); setCategory(op==="home"?"":type);
      setAppliedSearchQuery(keyword ?? null);
      setFilterCatalog(same?{...filterCatalog,...result.filters}:result.filters||{});
      setAppliedFilters(op==="category"?choices:{});
      // Paging must never submit unsaved dropdown edits. Keep drafts for explicit Apply/Reset.
      if (op!=="category" || (nextPage===1 && !reuseContext) || !same || type!==category || mode!=="category") setFilters(op==="category"?choices:{});
    } catch (e) { if (id === requestId.current && !controller.signal.aborted) setError(e instanceof Error ? e.message : "站点请求失败"); }
    finally { if (id === requestId.current) setBusy(false); }
  }
  const targetPage = subscriptionPageNumber(pageDraft);
  const canJump = !!page && (mode === "category" || mode === "search") &&
    !busy && targetPage !== null && targetPage !== page.page;
  function moveToPage(target: number, bypassCache = false) {
    return browse(siteKey, mode, target, category, undefined, {bypassCache, reuseContext: true});
  }
  async function performAction(request: ActionRequest, fallback?: SubscriptionActionResult) {
    const {controller, id} = start();
    try {
      const response = await sourceRequest<unknown>("/api/v1/subscriptions/action", request, controller.signal);
      if (id === requestId.current && !controller.signal.aborted)
        setCurrentAction({id, result: interpretSubscriptionAction(response), request});
    } catch (e) {
      if (id === requestId.current && !controller.signal.aborted) {
        if (fallback?.web) setCurrentAction({id, result: fallback, request});
        setError(e instanceof Error ? e.message : "站点操作失败");
      }
    } finally { if (id === requestId.current) setBusy(false); }
  }
  async function inspect(item: MediaItem, key = siteKey) {
    if (item.folder) { await browse(key,"category",1,item.id); return; }
    if (item.action) { await performAction({...body(key), action: item.action}); return; }
    const {controller, id} = start();
    // A pending title must not expose the previous title's episode buttons.
    setDetail(null);
    try {
      const result = await sourceRequest<MediaDetail>("/api/v1/subscriptions/detail", {...body(key), vodId: item.id}, controller.signal);
      if (id !== requestId.current || controller.signal.aborted) return;
      const orderKey = await hlsTitleKey(doc?.content || doc?.url || "", key, result.item.id);
      if (id !== requestId.current || controller.signal.aborted) return;
      const digests = await subscriptionLineDigests(orderKey, result.lines);
      if (id !== requestId.current || controller.signal.aborted) return;
      const saved = readTrackPreferences(orderKey);
      const restoredLine = restoredSubscriptionLine(digests, saved.lastLineDigest);
      const restoredEpisode = await restoredSubscriptionEpisode(digests.get(restoredLine), result.lines[restoredLine]?.episodes ?? [], saved.lastEpisodeDigest);
      if (id !== requestId.current || controller.signal.aborted) return;
      setSavedEpisode(restoredEpisode === null ? null : {line: restoredLine, index: restoredEpisode});
      setDetail(result); setLine(restoredLine); setSite(key);
      setEpisodeOrderKey(orderKey); setLineDigests(digests);
      setEpisodeQuery(""); setLastEpisode(null);
      setReverseEpisodeList(saved.reverseEpisodeList === true);
      setReverseEpisodePlayback(saved.reverseEpisodePlayback === true);
    } catch (e) { if (id === requestId.current && !controller.signal.aborted) setError(e instanceof Error ? e.message : "详情加载失败"); }
    finally { if (id === requestId.current) setBusy(false); }
  }
  type PlaybackOptions = {lineIndex?: number; playbackSignal?: AbortSignal; startAutomatically?: boolean; skipSavedPosition?: boolean; resumeAt?: number; fromOwner?: EpisodeContinuation; quality?: PlaybackQuality};
  function acceptPlayback(p: MediaPlayback, index: number, lineIndex: number, titleKey: string | undefined,
    id: number, controller: AbortController, options: PlaybackOptions) {
    const lineEpisodes = detail?.lines[lineIndex]?.episodes ?? [];
    if (!detail || !validMediaUrl(p.url)) throw new Error("站点返回的媒体地址无效。");
    const continuation: EpisodeContinuation = {
      startAutomatically: options.startAutomatically ?? false,
      skipSavedPosition: options.skipSavedPosition,
      resumeAt: options.resumeAt,
      danmakuQuery: doc?.sites.find(site => site.key === siteKey)?.danmakuSearch === true
        ? {name: detail.item.name, episode: lineEpisodes[index].name, providerId: doc?.danmakuProviderId} : undefined,
      onEnded: ownerSignal => {
        if (id !== requestId.current || controller.signal.aborted || ownerSignal.aborted) return;
        const next = adjacentSubscriptionEpisode(lineEpisodes, index, reversePlaybackRef.current ? -1 : 1);
        if (next !== null) void play(next, {lineIndex, playbackSignal: ownerSignal, startAutomatically: true});
      }
    };
    const choices = Array.isArray(p.qualities) && p.qualities.length <= 32 ? p.qualities
      .filter(option => option && Number.isInteger(option.index) && option.index >= 0 && option.index < 32 &&
        typeof option.name === "string" && option.name.trim() === option.name && option.name.length > 0 && option.name.length <= 80) : [];
    const unique = choices.filter(option => choices.filter(other => other.index === option.index || other.name === option.name).length === 1);
    setQualityState(unique.length > 1 ? {
      options: unique,
      selected: unique.some(q => q.index === p.selectedQualityIndex) ? p.selectedQualityIndex ?? null : null,
      owner: continuation
    } : null);
    latestContinuation.current = continuation;
    onPlay({name: detail.item.name + " · " + p.name, url: p.url, group: p.lineName, hlsHint: p.hlsHint === true || undefined, headers: p.headers, subtitles: p.subtitles, danmaku: p.danmaku, timeshift: p.timeshift, skipSegments: p.skipSegments}, titleKey, continuation);
    const lineDigest = lineDigests.get(lineIndex);
    if (readTrackPreferences(titleKey).lastLineDigest !== lineDigest)
      saveTrackPreference(titleKey, "lastLineDigest", lineDigest);
    setLastEpisode(index);
  }
  async function play(index: number, options: PlaybackOptions = {}) {
    const {lineIndex = line, playbackSignal = getPlaybackSignal?.()} = options;
    if (!detail || !detail.lines[lineIndex]?.episodes[index]?.playable || playbackSignal?.aborted) return;
    const {controller, id} = start();
    const signal = playbackSignal ? AbortSignal.any([controller.signal, playbackSignal]) : controller.signal;
    try {
      const resolve = (lineIndex: number, episodeIndex: number) => sourceRequest<MediaPlayback>(
        "/api/v1/subscriptions/play", {...body(), vodId: detail.item.id, lineIndex, episodeIndex, ...(options.quality && {quality: options.quality})}, signal);
      let destination = {lineIndex, episodeIndex: index};
      let switched = false;
      let p: MediaPlayback;
      try {
        p = await resolve(lineIndex, index);
      } catch (error) {
        if (options.quality || !autoLineFallbackRef.current || doc?.sites.find(site => site.key === siteKey)?.changeable === false ||
            signal.aborted || id !== requestId.current || !(error instanceof RequestJsonError) ||
            ![502, 504].includes(error.status)) throw error;
        const fallback = nextSubscriptionLine(detail.lines, lineIndex, detail.lines[lineIndex].episodes[index].name);
        if (!fallback) throw error;
        p = await resolve(fallback.lineIndex, fallback.episodeIndex);
        destination = fallback;
        switched = true;
      }
      if (id !== requestId.current || signal.aborted) return;
      if (options.quality && p.selectedQualityIndex !== options.quality.index) throw new Error("站点未返回所选清晰度。");
      const titleKey = await hlsTitleKey(doc?.content || doc?.url || "", siteKey, detail.item.id);
      if (id !== requestId.current || signal.aborted) return;
      const episodeDigest = await subscriptionEpisodeDigest(lineDigests.get(destination.lineIndex),
        detail.lines[destination.lineIndex].episodes, destination.episodeIndex);
      if (id !== requestId.current || signal.aborted) return;
      if (options.fromOwner) {
        // Resolution can take seconds. Take the old video's clock and paused
        // state at handoff, not at the instant the user clicked the line.
        const current = getPlaybackOwner?.(options.fromOwner);
        if (!current || current.signal !== playbackSignal || current.signal.aborted) return;
        const position = current.position;
        acceptPlayback(p, destination.episodeIndex, destination.lineIndex, titleKey, id, controller, {
          ...options, startAutomatically: current.playing,
          resumeAt: position !== undefined && Number.isFinite(position) && position >= 0 ? position : undefined
        });
      } else {
        acceptPlayback(p, destination.episodeIndex, destination.lineIndex, titleKey, id, controller, options);
      }
      if (readTrackPreferences(titleKey).lastEpisodeDigest !== episodeDigest)
        saveTrackPreference(titleKey, "lastEpisodeDigest", episodeDigest);
      setSavedEpisode(episodeDigest ? {line: destination.lineIndex, index: destination.episodeIndex} : null);
      if (switched) {
        setLine(destination.lineIndex);
        setLineFallbackNotice("原线路解析失败，已切换到：" + detail.lines[destination.lineIndex].name);
      }
    } catch (e) { if (id === requestId.current && !signal.aborted) setError(e instanceof Error ? e.message : "播放解析失败"); }
    finally { if (id === requestId.current) setBusy(false); }
  }
  async function changeQuality(quality: PlaybackQuality) {
    if (!detail || lastEpisode === null || busy || !activeQuality || qualityRequest.current ||
        activeQuality.selected === quality.index) return;
    const owner = getPlaybackOwner?.(activeQuality.owner);
    if (!owner || owner.signal.aborted) return;
    const controller = new AbortController();
    qualityRequest.current = controller;
    const signal = AbortSignal.any([controller.signal, owner.signal]);
    const id = requestId.current;
    setQualityBusy(true);
    setError("");
    try {
      const p = await sourceRequest<MediaPlayback>("/api/v1/subscriptions/play",
        {...body(), vodId: detail.item.id, lineIndex: line, episodeIndex: lastEpisode, quality}, signal);
      if (id !== requestId.current || signal.aborted) return;
      if (p.selectedQualityIndex !== quality.index) throw new Error("站点未返回所选清晰度。");
      const titleKey = await hlsTitleKey(doc?.content || doc?.url || "", siteKey, detail.item.id);
      const current = getPlaybackOwner?.(activeQuality.owner);
      if (id !== requestId.current || signal.aborted || current?.signal !== owner.signal) return;
      acceptPlayback(p, lastEpisode, line, titleKey, id, controller, {
        startAutomatically: current.playing, skipSavedPosition: true, resumeAt: current.position
      });
    } catch (e) {
      if (id === requestId.current && !signal.aborted) setError(e instanceof Error ? e.message : "清晰度切换失败");
    } finally {
      if (qualityRequest.current === controller) {
        qualityRequest.current = null;
        setQualityBusy(false);
      }
    }
  }
  function replayCurrentEpisode() {
    const continuation = latestContinuation.current;
    const owner = continuation ? getPlaybackOwner?.(continuation) : undefined;
    if (busy || qualityBusy || lastEpisode === null || !owner || owner.signal.aborted) return;
    const quality = activeQuality?.options.find(choice => choice.index === activeQuality.selected);
    void play(lastEpisode, {playbackSignal: owner.signal, startAutomatically: true, skipSavedPosition: true, resumeAt: 0, quality});
  }
  function changeLine(lineIndex: number) {
    if (!detail || busy || lineIndex === line) return;
    const continuation = latestContinuation.current;
    const owner = continuation ? getPlaybackOwner?.(continuation) : undefined;
    const current = lastEpisode === null ? undefined : episodes[lastEpisode];
    const match = owner && current
      ? matchingSubscriptionEpisode(detail.lines[lineIndex].episodes, current.name) : null;
    cancelQualityRequest();
    setQualityState(null);
    active.current?.abort();
    requestId.current++;
    latestContinuation.current = null;
    setCurrentAction(null);
    setLine(lineIndex);
    setLastEpisode(null);
    if (continuation && owner && match !== null) {
      void play(match, {lineIndex, playbackSignal: owner.signal, fromOwner: continuation, skipSavedPosition: true});
    }
  }
  async function loadLive(index: number) {
    const {controller,id}=start();
    try { const result=await sourceRequest<{channels:Channel[];warnings:string[];epgSuggestion?:string;epgTimeZoneSuggestion?:string}>("/api/v1/subscriptions/live",{content:doc?.content,url:doc?.url,liveIndex:index},controller.signal);
      if(id===requestId.current){onImport?.(result.channels,result.epgSuggestion,result.epgTimeZoneSuggestion);if(result.warnings.length)setError(result.warnings.join(" · "));}
    }catch(e){if(id===requestId.current&&!controller.signal.aborted)setError(e instanceof Error?e.message:"直播加载失败");}
    finally{if(id===requestId.current)setBusy(false);}
  }
  async function searchAll(retry = false) {
    const previous = retry ? crossSiteSearch : null;
    const keyword = previous?.keyword ?? query.trim();
    if (!doc || !keyword || (retry && !previous?.result.failed.length)) return;
    const { controller, id } = start();
    if (!retry) { setCrossSiteSearch(null); setDetail(null); setPage(null); }
    const fetchPage = (site: SubscriptionDocument["sites"][number], page: number, signal: AbortSignal) =>
      sourceRequest<MediaPage>("/api/v1/subscriptions/search",
        { ...body(site.key), query: keyword, page, pageSize: 40 }, signal);
    try {
      const result = previous
        ? await retryFailedSearchSites(previous.result, fetchPage, controller.signal)
        : await searchAcrossSites(doc.sites.filter(site => site.type !== 3 || session?.token), fetchPage, controller.signal);
      if (id === requestId.current && !controller.signal.aborted) setCrossSiteSearch({keyword, result});
    } catch (e) {
      if (id === requestId.current && !controller.signal.aborted)
        setError(e instanceof Error ? e.message : "跨站搜索失败");
    } finally { if (id === requestId.current) setBusy(false); }
  }
  async function findAlternates() {
    const title = detail?.item.name;
    if (!doc || !title?.trim() || doc.sites.find(site => site.key === siteKey)?.changeable === false) return;
    clearAlternates();
    const controller = new AbortController();
    alternateRequest.current = controller;
    setAlternateBusy(true);
    try {
      const result = await searchAlternateSites(doc.sites, siteKey, title, !!session?.token,
        (site, page, signal) => sourceRequest<MediaPage>("/api/v1/subscriptions/search",
          {...body(site.key), query: title, page, pageSize: 40}, signal), controller.signal);
      if (alternateRequest.current === controller) setAlternates(result);
    } catch {
      if (alternateRequest.current === controller && !controller.signal.aborted) setAlternateError(true);
    } finally {
      if (alternateRequest.current === controller) {
        alternateRequest.current = null;
        setAlternateBusy(false);
      }
    }
  }
  return <section className="results media-browser">
    <div className="section-heading"><h2>TVBox / FongMi 订阅</h2><span>原版协议</span></div>
    <label>订阅地址（也可作为粘贴内容的相对路径基准）<input className="filter-input" type="url" value={url} onChange={e=>setUrl(e.target.value)} placeholder="https://your-server/config.json"/></label>
    <textarea aria-label="订阅配置" rows={4} value={text} onChange={e=>setText(e.target.value)} placeholder="粘贴原版配置，或留空后加载订阅地址"/>
    <div className="panel-actions"><button className="primary" disabled={busy} onClick={()=>void load()}>加载订阅</button>
      <label className="file-picker">导入配置文件<input type="file" accept=".json,.txt" onChange={e=>{const file=e.target.files?.[0]; if(file) {if(file.size>1048576)setError("配置最多 1 MiB");else void file.text().then(value=>{setText(value);void load(value);});} e.target.value="";}}/></label>
      {busy && <button className="secondary" onClick={()=>{active.current?.abort();requestId.current++;setBusy(false);setCurrentAction(null);}}>取消请求</button>}</div>
    {actionResult && <div className="action-result" role="status">
      {actionResult.message && <p>{actionResult.message}</p>}
      {actionResult.web && currentAction && <>
        <p><a href={actionResult.web.url} target="_blank" rel="noopener noreferrer">在外部浏览器打开站点网页</a></p>
        <SubscriptionActionQr key={currentAction.id} href={actionResult.web.url} />
        <button disabled={busy} onClick={() => void performAction(currentAction.request, currentAction.result)}>完成网页操作后重新请求</button>
        <p className="hint">只重试当前站点操作，不会读取浏览器 Cookie 或提交登录信息。</p>
      </>}
      {actionResult.web?.hasUnsupportedBrowserFeatures && <p className="hint">原版内嵌视图或 Cookie 自动关闭尚未支持；可手动打开网页，不同步凭据。</p>}
      {actionResult.unsupported && <p className="hint">站点返回了未支持的操作指令或不安全的网址，未执行。</p>}
    </div>}
    {(error || searchMessage) && <p role="alert" className="alert">{error || searchMessage}</p>}
    {doc && <>
      {Array.from({length:Math.min(doc.liveCount,50)},(_,i)=><button key={i} disabled={busy} onClick={()=>void loadLive(i)}>导入直播源 {i+1}</button>)}
      {doc.warnings.map((w,i)=><p className="hint" key={i}>{w}</p>)}
      {doc.depots.length>0 && <div className="media-controls">{doc.depots.map(d=><button key={d.url} disabled={busy} onClick={()=>{setUrl(d.url);setText("");void load("",d.url);}}>{d.name}</button>)}</div>}
      <div className="media-controls">{doc.sites.filter(s=>!s.hidden).map(s=><button className={siteKey===s.key?"secondary media-selected":"secondary"} key={s.key} disabled={busy||!supportedSubscriptionSite(s)||s.type===3&&!session?.token} title={s.support} onClick={()=>void browse(s.key)}>{s.name}{s.type===3?(s.support==="android-spider"?(session?.token?"":" · 请先登录"):" · 需 Spider 适配"):""}</button>)}</div>
      <div className="inline-controls"><input className="filter-input" aria-label="搜索订阅站点" value={query} onChange={e=>setQuery(e.target.value)}/><button disabled={busy||!query.trim()||!siteKey} onClick={()=>void browse(siteKey,"search")}>当前站点搜索</button><button disabled={busy||!query.trim()} onClick={()=>void searchAll()}>跨站搜索</button></div>
    </>}
    {page && <>
      <div className="media-controls">{page.categories.map(c=><button key={c.id} disabled={busy} onClick={()=>void browse(siteKey,"category",1,c.id)}>{c.name}</button>)}</div>
      {mode==="category"&&(filterCatalog[category]||[]).length>0&&<div className="media-controls">
        {(filterCatalog[category]||[]).map(filter=><label key={filter.key}>{filter.name||filter.key}<select aria-label={"筛选："+(filter.name||filter.key)} disabled={busy} value={filters[filter.key]??filter.init??""} onChange={e=>setFilters(value=>({...value,[filter.key]:e.target.value}))}>
          {!filter.value.some(v=>v.v===(filters[filter.key]??filter.init??""))&&<option value={filters[filter.key]??filter.init??""}>默认</option>}
          {filter.value.map(value=><option key={value.v} value={value.v}>{value.n||value.v||"全部"}</option>)}
        </select></label>)}
        {(filterCatalog[category]||[]).some(f=>(filters[f.key]??f.init??"")!==(appliedFilters[f.key]??f.init??""))&&<span role="status">筛选尚未应用，翻页仍使用已应用条件</span>}
        <button disabled={busy} onClick={()=>void browse(siteKey,"category",1,category,{...initialSiteFilters(filterCatalog[category]||[]),...filters})}>应用筛选</button>
        <button disabled={busy} onClick={()=>void browse(siteKey,"category",1,category,initialSiteFilters(filterCatalog[category]||[]))}>重置筛选</button>
      </div>}
      <div className="media-grid">{page.items.map(item=><button key={item.id} disabled={busy} className="media-tile" onClick={()=>void inspect(item)}><strong>{item.folder?"📁 ":""}{item.name}</strong><small>{item.remarks}</small></button>)}</div>
      {mode==="search"&&session&&<button disabled={busy} onClick={()=>void moveToPage(page.page, true)}>刷新搜索结果</button>}
      {(mode === "category" || mode === "search") && <>
        <div className="media-pagination">
          <button disabled={busy || page.page <= 1} onClick={() => void moveToPage(page.page - 1)}>上一页</button>
          <span>第 {page.page} 页</span>
          <button disabled={busy || !page.hasMore || page.page >= MAX_SUBSCRIPTION_PAGE}
            onClick={() => void moveToPage(page.page + 1)}>下一页</button>
        </div>
        <form className="inline-controls" onSubmit={event => {
          event.preventDefault();
          if (canJump && targetPage !== null) void moveToPage(targetPage);
        }}>
          <input className="filter-input" aria-label="跳转页码" placeholder="跳转页码"
            type="text" inputMode="numeric" value={pageDraft} onChange={event => setPageDraft(event.target.value)} disabled={busy} />
          <button type="submit" disabled={!canJump}>跳转</button>
        </form>
      </>}
    </>}
    {!!crossSiteSearch?.result.failed.length && <button disabled={busy} onClick={() => void searchAll(true)}>重试失败站点</button>}
    {crossSiteSearch && <CrossSiteResults result={crossSiteSearch.result} busy={busy}
      onSelect={hit => void inspect(hit.item, hit.siteKey)} />}
    {detail && <div className="media-detail"><h3>{detail.item.name}</h3><p>{detail.description}</p>
      {doc?.sites.find(site => site.key === siteKey)?.changeable !== false &&
        <button disabled={busy || alternateBusy} onClick={() => void findAlternates()}>查找其他同名站源</button>}
      {alternateBusy && <p role="status">正在查找其他同名站源… <button onClick={clearAlternates}>取消查找站源</button></p>}
      {alternateError && <p role="alert">未能查找其他站源，可重新查找。</p>}
      {alternates && <>
        {!!alternates.failed.length && <p role="alert">以下站点未完整返回结果：{alternates.failed.join("、")}</p>}
        {alternates.warnings.map(warning => <p key={warning} className="hint">{warning}</p>)}
        <CrossSiteResults result={alternates} busy={busy} title="其他同名站源" onSelect={hit => void inspect(hit.item, hit.siteKey)} />
      </>}

      {detail.lines.length > 1 && doc?.sites.find(site => site.key === siteKey)?.changeable !== false &&
        <label><input type="checkbox" checked={autoLineFallback} disabled={busy}
          onChange={event => updateAutoLineFallback(event.target.checked)} /> 解析失败时尝试下一条线路</label>}
      {lineFallbackNotice && <p role="status">{lineFallbackNotice}</p>}
      <div className="media-controls">{detail.lines.map((l,i)=><button key={i} disabled={busy}
        onClick={()=>changeLine(i)} aria-pressed={line===i}>{l.name}</button>)}</div>
      {savedEpisode?.line === line && lastEpisode === null && episodes[savedEpisode.index]?.playable &&
        <button disabled={busy} onClick={() => void play(savedEpisode.index)}>
          打开上次选集：{episodes[savedEpisode.index].name}
        </button>}
      {lastEpisode !== null && latestContinuation.current && getPlaybackOwner?.(latestContinuation.current) &&
        <button disabled={busy || qualityBusy} onClick={replayCurrentEpisode}>从头重播当前集</button>}
      {(episodes.length > 1 || episodeQuery !== "") && <div className="media-controls">
        <label>筛选剧集 <input type="search" value={episodeQuery} onChange={e=>setEpisodeQuery(e.target.value)} /></label>
        {episodes.length > 1 && <>
          <label><input type="checkbox" checked={reverseEpisodeList} onChange={e=>updateEpisodeOrder("reverseEpisodeList", e.target.checked)} /> 倒序显示剧集</label>
          <label><input type="checkbox" checked={reverseEpisodePlayback} onChange={e=>updateEpisodeOrder("reverseEpisodePlayback", e.target.checked)} /> 按倒序播放剧集</label>
          <button disabled={busy || previousEpisode===null} onClick={()=>{if(previousEpisode!==null) void play(previousEpisode);}}>上一集</button>
          <button disabled={busy || nextEpisode===null} onClick={()=>{if(nextEpisode!==null) void play(nextEpisode);}}>下一集</button>
        </>}
      </div>}
      {activeQuality && <div className="media-controls"><label>站点清晰度 <select
        value={activeQuality.selected ?? ""} disabled={busy || qualityBusy}
        onChange={event => {
          const choice = activeQuality.options.find(option => String(option.index) === event.target.value);
          if (choice) void changeQuality(choice);
        }}>
        {activeQuality.selected === null && <option value="" disabled>站点默认清晰度</option>}
        {activeQuality.options.map(option => <option key={option.index} value={option.index}>{option.name}</option>)}
      </select></label></div>}
      <div className="media-episodes">{visibleEpisodes.map(e=><button key={e.index} disabled={busy||!e.playable}
        aria-pressed={lastEpisode===e.index} onClick={()=>void play(e.index)}>{e.name}</button>)}</div>
      {episodes.length > 0 && visibleEpisodes.length === 0 && <p role="status">没有符合筛选条件的剧集。</p>}
    </div>}
  </section>;
}
