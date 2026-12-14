import type { MediaItem, MediaPage, SubscriptionSite } from "./api";
import { supportedSubscriptionSite } from "./api";

/** Bounded source search; approved Android providers execute only on the separate server-selected host. */
export interface CrossSiteHit { siteKey: string; item: MediaItem }
interface SearchBatch {
  source: SubscriptionSite;
  hits: CrossSiteHit[];
  failed: boolean;
  truncated: boolean;
}

export interface CrossSiteSearchResult {
  items: CrossSiteHit[];
  failed: string[];
  warnings: string[];
  batches: SearchBatch[];
  omittedSites: number;
}

const MAX_SITES = 16;
const MAX_CONCURRENT = 4;
const MAX_PAGES_PER_SITE = 2;
const MAX_ITEMS_PER_PAGE = 40;
const MAX_RESULTS = 600;

function canceled(): DOMException { return new DOMException("Search canceled", "AbortError"); }

export async function searchAcrossSites(
  sites: SubscriptionSite[],
  fetchPage: (site: SubscriptionSite, page: number, signal: AbortSignal) => Promise<MediaPage>,
  signal: AbortSignal
): Promise<CrossSiteSearchResult> {
  if (signal.aborted) throw canceled();
  const seenSites = new Set<string>();
  const eligible = sites.filter(site => {
    if (!site.searchable || site.hidden || !supportedSubscriptionSite(site) || seenSites.has(site.key)) return false;
    seenSites.add(site.key);
    return true;
  });
  const selected = eligible.slice(0, MAX_SITES);
  const grouped: CrossSiteHit[][] = Array.from({ length: selected.length }, () => []);
  const failures = new Set<number>();
  const truncated = new Set<number>();
  let cursor = 0;

  await Promise.all(Array.from({ length: Math.min(selected.some(site => site.type === 3) ? 2 : MAX_CONCURRENT, selected.length) }, async () => {
    while (cursor < selected.length) {
      if (signal.aborted) throw canceled();
      const index = cursor++;
      const site = selected[index];
      const seenItems = new Set<string>();
      try {
        for (let page = 1; page <= MAX_PAGES_PER_SITE; page++) {
          if (signal.aborted) throw canceled();
          const response = await fetchPage(site, page, signal);
          if (signal.aborted) throw canceled();
          for (const item of response.items.slice(0, MAX_ITEMS_PER_PAGE)) {
            if (!item || typeof item.id !== "string" || typeof item.name !== "string" || seenItems.has(item.id)) continue;
            seenItems.add(item.id);
            grouped[index].push({ siteKey: site.key, item });
          }
          if (!response.hasMore) break;
          if (page === MAX_PAGES_PER_SITE) truncated.add(index);
        }
      } catch (error) {
        if (signal.aborted) throw canceled();
        failures.add(index);
      }
    }
  }));
  if (signal.aborted) throw canceled();
  return summarize(selected.map((source, index) => ({
    source, hits: grouped[index], failed: failures.has(index), truncated: truncated.has(index)
  })), eligible.length - selected.length);
}

function summarize(batches: SearchBatch[], omittedSites: number): CrossSiteSearchResult {
  const all = batches.flatMap(batch => batch.hits);
  const truncated = batches.filter(batch => batch.truncated).length;
  const warnings: string[] = [];
  if (omittedSites) warnings.push(`仅搜索前 ${MAX_SITES} 个可用站点，其余 ${omittedSites} 个未请求。`);
  if (truncated) warnings.push(`${truncated} 个站点仍有更多结果；每站最多检索 ${MAX_PAGES_PER_SITE} 页。`);
  if (all.length > MAX_RESULTS) warnings.push(`仅显示前 ${MAX_RESULTS} 条结果。`);
  return {items: all.slice(0, MAX_RESULTS), failed: batches.filter(batch => batch.failed).map(batch => batch.source.name),
    warnings, batches, omittedSites};
}

export async function retryFailedSearchSites(
  original: CrossSiteSearchResult,
  fetchPage: Parameters<typeof searchAcrossSites>[1],
  signal: AbortSignal
): Promise<CrossSiteSearchResult> {
  // Retry by the exact original provider keys, not by display name.
  const retry = await searchAcrossSites(original.batches.filter(batch => batch.failed).map(batch => batch.source), fetchPage, signal);
  const recovered = new Map(retry.batches.filter(batch => !batch.failed).map(batch => [batch.source.key, batch]));
  // Recoveries replace the old partial batch in-place; failures keep previously visible results.
  return summarize(original.batches.map(batch => recovered.get(batch.source.key) ?? batch), original.omittedSites);
}

/** Explicit fallback lookup: exact title, other eligible sites, no automatic playback. */
export function searchAlternateSites(
  sites: SubscriptionSite[], currentSiteKey: string, title: string, signedIn: boolean,
  fetchPage: Parameters<typeof searchAcrossSites>[1], signal: AbortSignal
): Promise<CrossSiteSearchResult> {
  const candidates = sites.filter(site => site.key !== currentSiteKey && site.quickSearch !== false &&
    site.changeable !== false && (site.type !== 3 || signedIn));
  return searchAcrossSites(candidates, async (site, page, signal) => {
    const result = await fetchPage(site, page, signal);
    return {...result, items: result.items.slice(0, MAX_ITEMS_PER_PAGE).filter(
      item => item && item.name === title && !item.folder && !item.action)};
  }, signal);
}
