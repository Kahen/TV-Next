const storageKey = "tv-next-hls-track-preferences-v1";
const maxEntries = 100;

type Track = {name?: string; lang?: string};
type Identity = {name: string; lang: string};
export const playbackSpeeds = [0.75, 1, 1.25, 1.5, 2] as const;
export type PlaybackSpeed = typeof playbackSpeeds[number];
export function isPlaybackSpeed(value: unknown): value is PlaybackSpeed {
  return typeof value === "number" && playbackSpeeds.some(speed => speed === value);
}
type Choices = {audio?: Identity; subtitle?: Identity | "off"; speed?: PlaybackSpeed; reverseEpisodeList?: boolean; reverseEpisodePlayback?: boolean; lastLineDigest?: string; lastEpisodeDigest?: string; openingMark?: number; automaticOpening?: boolean; endingMark?: number; automaticEnding?: boolean};
type Kind = keyof Choices;

export function validOpeningMark(value: unknown): value is number {
  return typeof value === "number" && Number.isFinite(value) && value >= 1 && value <= 900;
}

// A title's opening never rewinds a later saved position.
export function subscriptionOpeningStart(duration: number, saved: number | undefined, opening: unknown) {
  return Number.isFinite(duration) && validOpeningMark(opening) && opening < duration
    ? Math.max(saved ?? 0, opening) : saved;
}

// Native HLS has no verified availability of playlist-type information here.
export function ownedHlsVod(source: {url: string; objectURL: string; live: boolean | null} | null,
                            expectedURL: string, currentSrc: string) {
  return source?.live === false && source.url === expectedURL &&
    currentSrc.startsWith("blob:") && source.objectURL === currentSrc;
}

export function validEndingMark(value: unknown): value is number {
  return validOpeningMark(value) && Number.isInteger(value);
}

export async function hlsTitleKey(config: string, site: string, id: string): Promise<string | undefined> {
  if (!config || !site || !id || !globalThis.crypto?.subtle) return;
  try {
    const bytes = new TextEncoder().encode(JSON.stringify([config, site, id]));
    const hash = await crypto.subtle.digest("SHA-256", bytes);
    return Array.from(new Uint8Array(hash), byte => byte.toString(16).padStart(2, "0")).join("");
  } catch { /* Insecure browser context: playback still works without saved preferences. */ }
}

export function trackIdentity(track: Track | undefined): Identity | undefined {
  const name = track?.name?.trim() ?? "";
  const lang = track?.lang?.trim().toLowerCase() ?? "";
  return (name || lang) && name.length <= 160 && lang.length <= 40 ? {name, lang} : undefined;
}

function readIdentity(value: unknown): Identity | undefined {
  if (!value || typeof value !== "object") return;
  const {name, lang} = value as Partial<Identity>;
  if (typeof name === "string" && typeof lang === "string") return trackIdentity({name, lang});
}

function entries(): [string, Choices][] {
  try {
    const raw = localStorage.getItem(storageKey);
    if (!raw || raw.length > 150_000) return [];
    const data: unknown = JSON.parse(raw);
    if (!Array.isArray(data)) return [];
    return data.slice(-maxEntries).flatMap(entry => {
      if (!Array.isArray(entry) || !/^[a-f0-9]{64}$/.test(entry[0]) ||
          !entry[1] || typeof entry[1] !== "object") return [];
      const {audio, subtitle, speed, reverseEpisodeList, reverseEpisodePlayback, lastLineDigest, lastEpisodeDigest, openingMark, automaticOpening, endingMark, automaticEnding} = entry[1];
      return [[entry[0], {audio: readIdentity(audio), subtitle: subtitle === "off" ? subtitle : readIdentity(subtitle),
        ...(isPlaybackSpeed(speed) ? {speed} : {}),
        ...(reverseEpisodeList === true ? {reverseEpisodeList} : {}),
        ...(reverseEpisodePlayback === true ? {reverseEpisodePlayback} : {}),
        ...(typeof lastLineDigest === "string" && /^[a-f0-9]{64}$/.test(lastLineDigest) ? {lastLineDigest} : {}),
        ...(typeof lastEpisodeDigest === "string" && /^[a-f0-9]{64}$/.test(lastEpisodeDigest) ? {lastEpisodeDigest} : {}),
        ...(validOpeningMark(openingMark) ? {openingMark} : {}),
        ...(validOpeningMark(openingMark) && automaticOpening === true ? {automaticOpening} : {}),
        ...(validEndingMark(endingMark) ? {endingMark} : {}),
        ...(validEndingMark(endingMark) && automaticEnding === true ? {automaticEnding} : {})}]];
    });
  } catch { return []; }
}

export function readTrackPreferences(key: string | undefined): Choices {
  return key ? entries().reverse().find(([id]) => id === key)?.[1] ?? {} : {};
}

export function saveTrackPreference<K extends Kind>(key: string | undefined, kind: K, choice: Choices[K]) {
  if (!key || !/^[a-f0-9]{64}$/.test(key)) return;
  try {
    const all = entries();
    const previous = all.slice().reverse().find(([id]) => id === key)?.[1] ?? {};
    const next = all.filter(([id]) => id !== key);
    next.push([key, {...previous, [kind]: choice}]);
    localStorage.setItem(storageKey, JSON.stringify(next.slice(-maxEntries)));
  } catch { /* Playback must not depend on storage availability. */ }
}

export function matchingTrack(tracks: readonly Track[], choice: Identity | undefined): number {
  if (!choice) return -1;
  let match = -1;
  for (let index = 0; index < tracks.length; index++) {
    const identity = trackIdentity(tracks[index]);
    if (identity?.name !== choice.name || identity.lang !== choice.lang) continue;
    if (match !== -1) return -1;
    match = index;
  }
  return match;
}
