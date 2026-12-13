import type { Channel } from "./api";

export interface RecentChannel {
  channel: Channel;
  openedAt: number;
}

export interface LibraryState {
  version: 1;
  channels: Channel[];
  favorites: string[];
  recent: RecentChannel[];
  positions: Record<string, number>;
}

export interface StorageLike {
  getItem(key: string): string | null;
  setItem(key: string, value: string): void;
  removeItem(key: string): void;
}

export const STORAGE_KEY = "tv-next-library-v1";
const MAX_CHANNELS = 1500;
const MAX_FAVORITES = 300;
const MAX_RECENT = 100;
const MAX_POSITIONS = 250;
const MAX_STORED_BYTES = 2_000_000;

/** Browser storage quotas are measured in UTF-8 bytes, not UTF-16 code units. */
function withinStorageBudget(text: string): boolean {
  return text.length <= MAX_STORED_BYTES &&
    new TextEncoder().encode(text).byteLength <= MAX_STORED_BYTES;
}

export function emptyLibrary(): LibraryState {
  return { version: 1, channels: [], favorites: [], recent: [], positions: {} };
}

export function validMediaUrl(value: string): boolean {
  if (typeof value !== "string" || value.length > 2048 || value !== value.trim() || /[\x00-\x1f\x7f]/.test(value)) return false;
  try {
    const parsed = new URL(value);
    return (parsed.protocol === "http:" || parsed.protocol === "https:")
      && Boolean(parsed.hostname) && !parsed.username && !parsed.password;
  } catch {
    return false;
  }
}

function asChannel(input: unknown): Channel | null {
  if (!input || typeof input !== "object") return null;
  const value = input as Partial<Channel>;
  if (!validMediaUrl(value.url ?? "") || typeof value.name !== "string" ||
      typeof value.group !== "string") return null;
  const channel: Channel = {
    url: value.url!,
    name: value.name.slice(0, 200),
    group: value.group.slice(0, 100)
  };
  if (value.logo === null || (typeof value.logo === "string" && validMediaUrl(value.logo))) {
    channel.logo = value.logo;
  }
  if (value.tvgId === null || typeof value.tvgId === "string") {
    channel.tvgId = typeof value.tvgId === "string" ? value.tvgId.slice(0, 150) : null;
  }
  if (typeof value.tvgName === "string" && value.tvgName.trim() && !/[\u0000-\u001f\u007f-\u009f]/.test(value.tvgName)) {
    channel.tvgName = value.tvgName.trim().slice(0, 150);
  }
  if (value.hlsHint === true) channel.hlsHint = true;
  const number = declaredChannelNumber(value.channelNumber);
  if (number) channel.channelNumber = number;
  const allowed = ["user-agent", "referer", "origin"];
  if (value.headers && typeof value.headers === "object") {
    channel.headers = Object.fromEntries(Object.entries(value.headers).filter(([key, val]) => allowed.includes(key.toLowerCase()) && typeof val === "string" && val.length <= 8192 && !/[\x00-\x1f\x7f]/.test(val)));
    channel.headersRequired = value.headersRequired === true || Object.keys(value.headers).some(key => !allowed.includes(key.toLowerCase()));
  } else if (value.headersRequired === true) channel.headersRequired = true;
  return channel;
}

function normalizedChannels(value: unknown, limit: number): Channel[] {
  if (!Array.isArray(value)) return [];
  const seen = new Set<string>();
  const result: Channel[] = [];
  for (const raw of value.slice(0, 5_000)) {
    const channel = asChannel(raw);
    if (!channel || seen.has(channel.url)) continue;
    seen.add(channel.url);
    result.push(channel);
    if (result.length >= limit) break;
  }
  return result;
}

function normalizedUrlList(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return [...new Set(value.filter((item): item is string =>
    typeof item === "string" && validMediaUrl(item)))].slice(0, MAX_FAVORITES);
}

export function normalizeLibrary(value: unknown): LibraryState {
  if (!value || typeof value !== "object" || (value as { version?: unknown }).version !== 1) {
    return emptyLibrary();
  }
  const raw = value as Partial<LibraryState>;
  const recent: RecentChannel[] = [];
  const recentUrls = new Set<string>();
  if (Array.isArray(raw.recent)) {
    for (const item of raw.recent.slice(0, MAX_RECENT * 3)) {
      if (!item || typeof item !== "object") continue;
      const entry = item as Partial<RecentChannel>;
      const channel = asChannel(entry.channel);
      if (!channel || recentUrls.has(channel.url)) continue;
      if (typeof entry.openedAt !== "number" || !Number.isFinite(entry.openedAt)) continue;
      recentUrls.add(channel.url);
      recent.push({ channel, openedAt: entry.openedAt });
      if (recent.length === MAX_RECENT) break;
    }
  }
  const positions: Record<string, number> = Object.create(null) as Record<string, number>;
  if (raw.positions && typeof raw.positions === "object" && !Array.isArray(raw.positions)) {
    for (const [url, position] of Object.entries(raw.positions).slice(0, MAX_POSITIONS * 3)) {
      if (validMediaUrl(url) && typeof position === "number" &&
          Number.isFinite(position) && position >= 0 && position < 604800) {
        positions[url] = position;
        if (Object.keys(positions).length === MAX_POSITIONS) break;
      }
    }
  }
  return {
    version: 1,
    channels: normalizedChannels(raw.channels, MAX_CHANNELS),
    favorites: normalizedUrlList(raw.favorites),
    recent,
    positions
  };
}

function browserStorage(): StorageLike | null {
  try {
    return typeof window !== "undefined" ? window.localStorage : null;
  } catch {
    return null;
  }
}

export function loadLibrary(storage: StorageLike | null = browserStorage()): LibraryState {
  if (!storage) return emptyLibrary();
  try {
    const text = storage.getItem(STORAGE_KEY);
    if (!text || !withinStorageBudget(text)) return emptyLibrary();
    return normalizeLibrary(JSON.parse(text) as unknown);
  } catch {
    return emptyLibrary();
  }
}

export function saveLibrary(value: LibraryState, storage: StorageLike | null = browserStorage()): boolean {
  if (!storage) return false;
  try {
    const text = JSON.stringify(normalizeLibrary(value));
    if (!withinStorageBudget(text)) return false;
    storage.setItem(STORAGE_KEY, text);
    return true;
  } catch {
    return false;
  }
}

export function clearLibrary(storage: StorageLike | null = browserStorage()): boolean {
  if (!storage) return false;
  try {
    storage.removeItem(STORAGE_KEY);
    return true;
  } catch {
    return false;
  }
}


/** An empty/invalid import must not replace an existing local library. */
export function replacePlaylistChannels(
  state: LibraryState,
  parsed: { channels: Channel[]; total: number }
): { state: LibraryState; applied: boolean; warning: string | null } {
  const channels = Array.isArray(parsed.channels)
    ? parsed.channels.filter((channel) =>
        channel && typeof channel.name === "string" &&
        typeof channel.group === "string" && validMediaUrl(channel.url)
      ).slice(0, MAX_CHANNELS)
    : [];
  if (!channels.length) {
    return { state, applied: false, warning: "未找到可播放的 HTTP(S) 频道，已保留原有媒体库。" };
  }
  return {
    state: { ...state, channels },
    applied: true,
    warning: parsed.total > MAX_CHANNELS
      ? "本地媒体库最多保留前 1500 个频道，可通过搜索或分组管理。"
      : null
  };
}

export function addRecent(state: LibraryState, channel: Channel, now = Date.now()): LibraryState {
  const normalized = asChannel(channel);
  if (!normalized) return state;
  return {
    ...state,
    recent: [
      { channel: normalized, openedAt: now },
      ...state.recent.filter((entry) => entry.channel.url !== normalized.url)
    ].slice(0, MAX_RECENT)
  };
}

export function toggleFavorite(state: LibraryState, url: string): LibraryState {
  if (!validMediaUrl(url)) return state;
  const exists = state.favorites.includes(url);
  return {
    ...state,
    favorites: exists ? state.favorites.filter((item) => item !== url) :
      [url, ...state.favorites].slice(0, MAX_FAVORITES)
  };
}

export function setPosition(state: LibraryState, url: string, current: number, duration: number): LibraryState {
  if (!validMediaUrl(url) || !Number.isFinite(current) || !Number.isFinite(duration) ||
      current < 0 || duration < 60) return state;
  const positions = { ...state.positions };
  if (current < 5 || duration - current < 15) {
    delete positions[url];
  } else {
    positions[url] = Math.floor(current);
  }
  if (positions[url] === state.positions[url]) return state;
  return { ...state, positions: Object.fromEntries(Object.entries(positions).slice(-MAX_POSITIONS)) };
}

export function declaredChannelNumber(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  const number = value.trim();
  return /^[0-9]{1,6}(?:\.[0-9]{1,3})?$/.test(number) ? number : undefined;
}

/** Number only the undeclared entries, in original playlist order. These
 * fallback numbers are UI state, not part of the source or sync snapshot. */
export function effectiveChannelNumbers(channels: readonly Channel[]): ReadonlyMap<Channel, string> {
  let next = 0;
  return new Map(channels.map(channel => [
    channel, declaredChannelNumber(channel.channelNumber) ?? String(++next)
  ]));
}

export function exactChannelNumberMatch(
  channels: readonly Channel[], numbers: ReadonlyMap<Channel, string>, query: string
): Channel | undefined {
  const number = declaredChannelNumber(query);
  if (!number) return undefined;
  let match: Channel | undefined;
  for (const channel of channels) {
    if (numbers.get(channel) !== number) continue;
    if (match) return undefined;
    match = channel;
  }
  return match;
}

export function channelMatchesQuery(
  channel: Channel, query: string, number = declaredChannelNumber(channel.channelNumber)
): boolean {
  const term = query.trim().toLowerCase();
  return (channel.name + " " + channel.group).toLowerCase().includes(term) ||
    (term !== "" && number === term);
}

function channelIdentity(channel: Channel): string {
  return JSON.stringify([channel.group, channel.name, channel.tvgId || "", declaredChannelNumber(channel.channelNumber)]);
}

function canPlayLibraryChannel(channel: Channel): boolean {
  return !channel.replay && !channel.headersRequired && validMediaUrl(channel.url);
}

/** Step through logical channels in import order. Crossing a group boundary
 * is optional and only considers groups with a directly playable channel. */
export function libraryChannelNeighbors(
  channels: readonly Channel[], selected: Channel | null, acrossGroups = false
): { previous?: Channel; next?: Channel } | null {
  if (!selected || !channels.includes(selected) || !canPlayLibraryChannel(selected)) return null;
  const groups = new Map<string, Map<string, Channel>>();
  for (const channel of channels) {
    if (!acrossGroups && channel.group !== selected.group) continue;
    let group = groups.get(channel.group);
    if (!group) groups.set(channel.group, group = new Map());
    if (!canPlayLibraryChannel(channel)) continue;
    const key = channelIdentity(channel);
    if (!group.has(key)) group.set(key, channel);
  }
  const playableGroups = [...groups.values()].filter(group => group.size > 0);
  const current = groups.get(selected.group);
  if (!current) return null;
  const groupIndex = playableGroups.indexOf(current);
  const entries = [...current.values()];
  const index = [...current.keys()].indexOf(channelIdentity(selected));
  if (index < 0) return null;
  const previousGroup = acrossGroups && playableGroups.length > 1
    ? [...playableGroups[(groupIndex + playableGroups.length - 1) % playableGroups.length].values()] : [];
  const nextGroup = acrossGroups && playableGroups.length > 1
    ? playableGroups[(groupIndex + 1) % playableGroups.length].values().next().value : undefined;
  const previous = entries[index - 1] ?? (acrossGroups ? previousGroup.at(-1) : entries.length > 1 ? entries.at(-1) : undefined);
  const next = entries[index + 1] ?? (acrossGroups ? nextGroup : entries.length > 1 ? entries[0] : undefined);
  return previous || next ? {previous, next} : null;
}

/** Source rows for the same imported channel. Only the live library owns its
 * alternatives; a local file, manual URL or provider episode cannot join it. */
export function libraryChannelLines(
  channels: readonly Channel[], selected: Channel | null
): readonly Channel[] {
  if (!selected || !channels.includes(selected) || !selected.name.trim() || selected.replay) return [];
  const byUrl = new Map<string, Channel>();
  const identity = channelIdentity(selected);
  for (const channel of channels) {
    if (channelIdentity(channel) !== identity || !canPlayLibraryChannel(channel)) continue;
    // Keep first occurrence order, but preserve the actual active source row.
    if (!byUrl.has(channel.url) || channel === selected) byUrl.set(channel.url, channel);
  }
  return [...byUrl.values()];
}
