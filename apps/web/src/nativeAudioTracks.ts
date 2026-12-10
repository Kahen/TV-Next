import { matchingTrack, readTrackPreferences, saveTrackPreference, trackIdentity } from "./hlsTrackPreferences";

interface NativeAudioTrack {
  readonly label: string;
  readonly language: string;
  enabled: boolean;
}

interface NativeAudioList extends EventTarget {
  readonly length: number;
  readonly [index: number]: NativeAudioTrack;
}

export interface NativeAudioMenu {
  tracks: {name: string; lang: string}[];
  selected: number;
  choose(index: number): void;
}

/** Observe only a browser-owned resource, never an hls.js MediaSource. */
export function observeNativeAudio(video: HTMLVideoElement, sourceUrl: string, titleKey: string | undefined,
  publish: (menu: NativeAudioMenu | null) => void): () => void {
  const element = video as HTMLVideoElement & {readonly audioTracks?: NativeAudioList};
  const browserTracks = element.audioTracks;
  if (!browserTracks || typeof browserTracks.addEventListener !== "function") return () => {};
  const list: NativeAudioList = browserTracks;
  const source = new URL(sourceUrl, document.baseURI).href;
  let disposed = false;
  let metadata = false;
  let restoring = readTrackPreferences(titleKey).audio;
  function tracks(): NativeAudioTrack[] {
    if (disposed || !metadata || video.readyState < 1 || video.currentSrc !== source ||
        element.audioTracks !== list || list.length < 2 || list.length > 32) return [];
    const items = Array.from(list);
    return items.every(Boolean) ? items : [];
  }
  function choices(items: NativeAudioTrack[]) {
    return items.map(track => ({name: track.label, lang: track.language}));
  }
  function enable(items: NativeAudioTrack[], target: NativeAudioTrack): boolean {
    try {
      // Don't mute the old track unless the browser actually enabled the new one.
      if (!target.enabled) target.enabled = true;
      if (!target.enabled) return false;
      for (const other of items) {
        if (other !== target && other.enabled) other.enabled = false;
      }
      return target.enabled && items.every(other => other === target || !other.enabled);
    } catch {
      return false;
    }
  }
  function update() {
    if (disposed) return;
    const items = tracks();
    if (!items.length) { publish(null); return; }
    const labels = choices(items);
    const restore = matchingTrack(labels, restoring);
    if (restore >= 0) {
      restoring = undefined;
      enable(items, items[restore]);
    }
    publish({
      tracks: labels, selected: items.findIndex(item => item.enabled),
      choose(index) {
        const current = tracks();
        const target = items[index];
        // A media reload or group update can make a previously rendered index stale.
        if (!Number.isInteger(index) || !target || current.length !== items.length ||
            current.some((track, i) => track !== items[i])) return;
        restoring = undefined;
        if (enable(current, target)) {
          const identity = trackIdentity(labels[index]);
          saveTrackPreference(titleKey, "audio", matchingTrack(labels, identity) === index ? identity : undefined);
        }
        update();
      }
    });
  }
  const onMetadata = () => {
    if (video.currentSrc !== source) return;
    metadata = true;
    update();
  };
  const reset = () => { if (!disposed) { metadata = false; publish(null); } };
  video.addEventListener("loadedmetadata", onMetadata);
  video.addEventListener("emptied", reset);
  const events = ["addtrack", "removetrack", "change"];
  for (const event of events) list.addEventListener(event, update);
  return () => {
    disposed = true;
    video.removeEventListener("loadedmetadata", onMetadata);
    video.removeEventListener("emptied", reset);
    for (const event of events) list.removeEventListener(event, update);
  };
}
