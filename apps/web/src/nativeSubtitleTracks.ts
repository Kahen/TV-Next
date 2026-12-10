import { matchingTrack, readTrackPreferences, saveTrackPreference, trackIdentity } from "./hlsTrackPreferences";

export interface NativeSubtitleMenu {
  tracks: {name: string; lang: string}[];
  selected: number;
  external: boolean;
  choose(index: number): void;
}

/** Monitor in-band text tracks for a browser-owned playback session. */
export function observeNativeSubtitles(video: HTMLVideoElement, sourceUrl: string, titleKey: string | undefined,
  getExternalTrack: () => TextTrack | undefined, publish: (menu: NativeSubtitleMenu | null) => void) {
  const browserTracks = video.textTracks;
  if (!browserTracks || typeof browserTracks.addEventListener !== "function") return null;
  const list: TextTrackList = browserTracks;
  // The element reuses its list as sources change. Ignore tracks already present
  // before attaching this source, and remember DOM sidecars across delayed removal.
  const excludedTracks = new WeakSet(Array.from(list).filter(Boolean));
  const source = new URL(sourceUrl, document.baseURI).href;
  const events = ["addtrack", "removetrack", "change"];
  let disposed = false;
  let metadata = false;
  let choice = readTrackPreferences(titleKey).subtitle;
  let appliedOff = new WeakSet<TextTrack>();
  let externalWasActive = false;
  let lastShowing: TextTrack[] = [];
  function tracks(): TextTrack[] {
    if (disposed || !metadata || video.readyState < 1 || video.currentSrc !== source ||
        video.textTracks !== list || list.length > 64) return [];
    return Array.from(list).filter(track => track && !excludedTracks.has(track) &&
      (track.kind === "subtitles" || track.kind === "captions"));
  }
  function showOnly(items: TextTrack[], target: TextTrack | undefined) {
    for (const track of items) {
      if (track === target) {
        if (track.mode !== "showing") track.mode = "showing";
      } else if (track.mode === "showing") track.mode = "disabled";
    }
  }
  function update() {
    if (disposed) return;
    const external = getExternalTrack();
    if (external) excludedTracks.add(external);
    const items = tracks();
    if (!items.length) { publish(null); return; }
    const labels = items.map(track => ({name: track.label, lang: track.language}));
    if (external) {
      if (!externalWasActive && !lastShowing.length) lastShowing = items.filter(track => track.mode === "showing");
      externalWasActive = true;
      showOnly(items, undefined);
    } else {
      if (externalWasActive) {
        externalWasActive = false;
        for (const track of lastShowing) if (items.includes(track)) track.mode = "showing";
      }
      if (choice === "off") {
        for (const track of items) {
          if (appliedOff.has(track)) continue;
          appliedOff.add(track);
          if (track.mode === "showing") track.mode = "disabled";
        }
      } else {
        const restore = matchingTrack(labels, choice);
        if (restore >= 0) {
          choice = undefined;
          showOnly(items, items[restore]);
        }
      }
      lastShowing = items.filter(track => track.mode === "showing");
    }
    publish({
      tracks: labels, selected: external ? -1 : items.findIndex(track => track.mode === "showing"), external: !!external,
      choose(index) {
        if (getExternalTrack() || !Number.isInteger(index) || (index !== -1 && !items[index])) return;
        const current = tracks();
        if (current.length !== items.length || current.some((track, i) => track !== items[i])) return;
        showOnly(current, items[index]);
        choice = index === -1 ? "off" : undefined;
        appliedOff = new WeakSet(index === -1 ? current : []);
        const identity = trackIdentity(labels[index]);
        saveTrackPreference(titleKey, "subtitle", index === -1 ? "off" :
          matchingTrack(labels, identity) === index ? identity : undefined);
        update();
      }
    });
  }
  const onMetadata = () => {
    if (video.currentSrc !== source) return;
    metadata = true;
    update();
  };
  const reset = () => {
    if (disposed) return;
    metadata = false;
    externalWasActive = false;
    lastShowing = [];
    publish(null);
  };
  video.addEventListener("loadedmetadata", onMetadata);
  video.addEventListener("emptied", reset);
  for (const event of events) list.addEventListener(event, update);
  return {refresh: update, dispose() {
    disposed = true;
    video.removeEventListener("loadedmetadata", onMetadata);
    video.removeEventListener("emptied", reset);
    for (const event of events) list.removeEventListener(event, update);
  }};
}
