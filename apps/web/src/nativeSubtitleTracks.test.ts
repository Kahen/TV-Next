// @vitest-environment jsdom
import { afterEach, expect, it, vi } from "vitest";
import { observeNativeSubtitles, type NativeSubtitleMenu } from "./nativeSubtitleTracks";
import { readTrackPreferences, saveTrackPreference } from "./hlsTrackPreferences";

const source = "https://example.org/owned.m3u8";
const title = "b".repeat(64);
const track = (label: string, language: string, mode: TextTrackMode = "disabled", kind: TextTrackKind = "subtitles") =>
  ({label, language, kind, mode}) as TextTrack;
function setup() {
  const video = document.createElement("video");
  const list = Object.assign(new EventTarget(), {length:0}) as EventTarget & {length:number;[index:number]:TextTrack};
  let external: TextTrack | undefined;
  let currentSrc = source;
  Object.defineProperties(video, {textTracks:{value:list},currentSrc:{get:()=>currentSrc},readyState:{value:1}});
  const publish = vi.fn<(menu: NativeSubtitleMenu | null) => void>();
  const session = observeNativeSubtitles(video, source, title, () => external, publish)!;
  return {video, set(items: TextTrack[], event = "addtrack") {
    list.length = items.length;
    items.forEach((t,i)=>{list[i]=t;});
    list.dispatchEvent(new Event(event));
  }, changeSource(value:string) {currentSrc=value;},
  setExternal(value?:TextTrack) {external=value;session.refresh();},
  metadata:()=>video.dispatchEvent(new Event("loadedmetadata")), publish,
  menu:()=>publish.mock.lastCall?.[0], dispose:session.dispose};
}
afterEach(()=>localStorage.clear());

it("leaves the browser's default alone and restores it after the external track is removed", () => {
  const f = setup();
  const en = track("English","en","showing","captions"), zh = track("中文","zh");
  const external = track("External","zh","showing"), marker = track("Timeline","","hidden","metadata");
  f.set([en, marker, zh]);
  expect(f.menu()).toBeNull();
  f.metadata();
  expect(f.menu()?.selected).toBe(0);
  expect(f.menu()?.tracks.map(t=>t.name)).toEqual(["English","中文"]);
  const before = f.menu()!;
  f.setExternal(external);
  f.set([en, marker, external, zh]);
  before.choose(1);
  expect(f.menu()?.external).toBe(true);
  expect([en.mode,zh.mode,external.mode,marker.mode]).toEqual(["disabled","disabled","showing","hidden"]);
  zh.mode = "showing";
  f.set([en, marker, external, zh],"change");
  expect(zh.mode).toBe("disabled");
  f.setExternal(); // TextTrackList removal may lag the DOM unmount.
  expect(f.menu()?.tracks.map(t=>t.name)).toEqual(["English","中文"]);
  expect(en.mode).toBe("showing");
  expect(readTrackPreferences(title).subtitle).toBeUndefined();
  f.dispose();
});

it("restores a unique track after reordering and remembers Off across playback sessions", () => {
  saveTrackPreference(title,"subtitle",{name:"English",lang:"en"});
  const f = setup();
  const en = track("English","en"), zh = track("中文","zh","showing");
  f.set([zh,en,track("English","en")]); f.metadata();
  expect(f.menu()?.selected).toBe(0);
  f.set([en,zh],"removetrack");
  expect(en.mode).toBe("showing");
  expect(zh.mode).toBe("disabled");
  f.menu()!.choose(-1);
  expect(f.menu()?.selected).toBe(-1);
  expect(readTrackPreferences(title).subtitle).toBe("off");
  f.dispose();

  const next = setup();
  const late = track("Late","en","showing");
  const def = track("中文","zh","showing");
  next.set([def]); next.metadata();
  expect(def.mode).toBe("disabled");
  next.set([late,def]);
  expect(late.mode).toBe("disabled");
  next.menu()!.choose(0);
  expect(late.mode).toBe("showing");
  expect(readTrackPreferences(title).subtitle).toEqual({name:"Late",lang:"en"});
  next.dispose();
});

it("rejects stale indices and source events after selection or teardown", () => {
  const f = setup();
  const en = track("English","en","showing"), zh = track("中文","zh");
  f.set([en,zh]); f.metadata();
  const stale = f.menu()!;
  f.set([zh,en],"change");
  stale.choose(1);
  expect(zh.mode).toBe("disabled");
  const current = f.menu()!;
  f.changeSource("https://example.org/new.mp4");
  current.choose(0);
  expect(zh.mode).toBe("disabled");
  f.set([zh,en],"change");
  expect(f.menu()).toBeNull();
  const count = f.publish.mock.calls.length;
  f.dispose();
  f.set([zh,en]);
  expect(f.publish).toHaveBeenCalledTimes(count);
});
