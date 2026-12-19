import { hlsTitleKey } from "./hlsTrackPreferences";

export type EpisodeDanmakuQuery = {name: string; episode: string; providerId?: string};

export type EpisodeContinuation = {
  startAutomatically: boolean;
  skipSavedPosition?: boolean;
  resumeAt?: number;
  danmakuQuery?: EpisodeDanmakuQuery;
  onEnded: (signal: AbortSignal) => void;
};

type Episode = {name: string; playable: boolean};

/** Visual order and filtering never change an episode's provider index. */
export function visibleSubscriptionEpisodes(episodes: readonly Episode[], query: string, reversed: boolean) {
  const term = query.trim().toLowerCase();
  const entries = episodes.map((episode, index) => ({...episode, index}))
    .filter(episode => episode.name.toLowerCase().includes(term));
  return reversed ? entries.reverse() : entries;
}

export function adjacentSubscriptionEpisode(episodes: readonly Episode[], current: number | null, direction: -1 | 1) {
  if (current === null || !episodes[current]) return null;
  for (let index = current + direction; index >= 0 && index < episodes.length; index += direction) {
    if (episodes[index].playable) return index;
  }
  return null;
}

/** Provider order can vary between lines, so only switch to an unambiguous playable match. */
export function matchingSubscriptionEpisode(episodes: readonly Episode[], name: string): number | null {
  const title = name.trim();
  if (!title) return null;
  let match: number | null = null;
  for (let index = 0; index < episodes.length; index++) {
    if (!episodes[index].playable || episodes[index].name.trim() !== title) continue;
    if (match !== null) return null;
    match = index;
  }
  return match;
}

/** One later in-site line, never wrap, retry the original, or guess an episode. */
export function nextSubscriptionLine(
  lines: readonly {episodes: readonly Episode[]}[], currentLine: number, name: string
): {lineIndex: number; episodeIndex: number} | undefined {
  for (let lineIndex = currentLine + 1; lineIndex < lines.length; lineIndex++) {
    const episodeIndex = matchingSubscriptionEpisode(lines[lineIndex].episodes, name);
    if (episodeIndex !== null) return {lineIndex, episodeIndex};
  }
}

/** Keep only unique playable labels, never persisted strings or provider indices. */
export async function subscriptionLineDigests(title: string | undefined,
  lines: readonly {name: string; episodes: readonly Episode[]}[]): Promise<ReadonlyMap<number, string>> {
  if (!title || lines.length > 64) return new Map();
  const encoder = new TextEncoder();
  const names = lines.map(line => {
    if (typeof line.name !== "string" || line.name.length > 160) return "";
    const name = line.name.normalize("NFC");
    return name.trim() && encoder.encode(name).length <= 160 && !/[\x00-\x1f\x7f-\x9f]/.test(name) ? name : "";
  });
  const counts = new Map<string, number>();
  for (const name of names) counts.set(name, (counts.get(name) ?? 0) + 1);
  const matches = await Promise.all(names.map(async (name, index) => {
    if (!name || counts.get(name) !== 1 || !lines[index].episodes.some(episode => episode.playable)) return;
    const digest = await hlsTitleKey(title, "subscription-line-v1", name);
    if (digest) return [index, digest] as const;
  }));
  return new Map(matches.filter(match => match !== undefined));
}

export function restoredSubscriptionLine(digests: ReadonlyMap<number, string>, saved: string | undefined): number {
  if (saved) for (const [index, digest] of digests) if (digest === saved) return index;
  return 0;
}


function resumableEpisodeNames(episodes: readonly Episode[]) {
  if (episodes.length > 512) return [];
  const encoder = new TextEncoder();
  const names = episodes.map(episode => {
    if (typeof episode.name !== "string" || episode.name.length > 160) return "";
    const name = episode.name.normalize("NFC").trim();
    return encoder.encode(name).length <= 160 && !/[\x00-\x1f\x7f-\x9f]/.test(name) ? name : "";
  });
  const count = new Map<string, number>();
  for (const name of names) count.set(name, (count.get(name) ?? 0) + 1);
  return names.map((name, index) => episodes[index].playable && count.get(name) === 1 ? name : "");
}

/** Match by a unique usable label scoped to the exact title and stable line. */
export async function subscriptionEpisodeDigest(lineDigest: string | undefined, episodes: readonly Episode[], index: number) {
  if (!lineDigest || !episodes[index]?.playable) return;
  const name = resumableEpisodeNames(episodes)[index];
  if (name) return hlsTitleKey(lineDigest, "subscription-episode-v1", name);
}

export async function restoredSubscriptionEpisode(lineDigest: string | undefined, episodes: readonly Episode[], saved: string | undefined) {
  if (!lineDigest || !saved) return null;
  const names = resumableEpisodeNames(episodes);
  const candidates = await Promise.all(names.map(name => name ? hlsTitleKey(lineDigest, "subscription-episode-v1", name) : undefined));
  const index = candidates.indexOf(saved);
  return index < 0 ? null : index;
}

/** Some native players report ended before the ended property reflects an EOF seek. */
export function isTrustedNativeSubscriptionEnd(event: Pick<Event, "isTrusted">,
  media: Pick<HTMLMediaElement, "currentSrc" | "duration" | "currentTime" | "error" | "loop">,
  expectedURL: string) {
  return event.isTrusted && !media.error && !media.loop && media.currentSrc === expectedURL &&
    Number.isFinite(media.duration) && media.duration > 0.5 && Number.isFinite(media.currentTime) &&
    Math.abs(media.duration - media.currentTime) <= 0.25;
}
