export type EpisodeContinuation = {
  startAutomatically: boolean;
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
