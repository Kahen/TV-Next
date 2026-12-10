// @vitest-environment jsdom
import { afterEach, expect, it, vi } from "vitest";
import { observeNativeAudio, type NativeAudioMenu } from "./nativeAudioTracks";
import { readTrackPreferences, saveTrackPreference } from "./hlsTrackPreferences";

const source = "https://example.org/owned.m3u8";
const title = "a".repeat(64);
const track = (label: string, language: string, enabled = false) => ({label, language, enabled});

function fixture() {
  const video = document.createElement("video");
  const list = Object.assign(new EventTarget(), {length: 0}) as EventTarget & {length:number; [i:number]:ReturnType<typeof track>};
  let src = source;
  Object.defineProperties(video, {audioTracks:{value:list}, currentSrc:{get:()=>src}, readyState:{value:1}});
  const set = (tracks: ReturnType<typeof track>[], event = "addtrack") => {
    list.length = tracks.length;
    tracks.forEach((item, i) => { list[i] = item; });
    list.dispatchEvent(new Event(event));
  };
  const publish = vi.fn<(menu: NativeAudioMenu | null) => void>();
  const dispose = observeNativeAudio(video, source, title, publish);
  return {video, list, set, publish, dispose, useSource:(url:string)=>{src=url;},
    metadata:()=>video.dispatchEvent(new Event("loadedmetadata")),
    menu:()=>publish.mock.lastCall?.[0]};
}
afterEach(()=>localStorage.clear());

it("restores a unique title preference after native metadata and follows delayed track changes", () => {
  saveTrackPreference(title,"audio",{name:"粤语",lang:"yue"});
  const f = fixture();
  const mandarin = track("普通话","cmn",true), cantonese = track("粤语","yue");
  f.set([mandarin, cantonese, track("粤语","yue")]);
  expect(f.menu()).toBeNull();
  f.metadata();
  expect(f.menu()?.selected).toBe(0); // ambiguous language and label
  f.set([cantonese, mandarin],"removetrack");
  expect(f.menu()?.selected).toBe(0);
  expect([cantonese.enabled, mandarin.enabled]).toEqual([true,false]);
  cantonese.enabled = false;
  mandarin.enabled = true;
  f.list.dispatchEvent(new Event("change"));
  expect(f.menu()?.selected).toBe(1);
  f.dispose();
});

it("rejects stale indices, remembers manual selections, and stops observing old resources", () => {
  saveTrackPreference(title,"audio",{name:"Commentary",lang:"en"});
  const f = fixture();
  const mandarin = track("普通话","cmn",true), cantonese = track("粤语","yue");
  f.set([mandarin,cantonese]);
  f.metadata();
  const old = f.menu()!;
  f.set([cantonese,mandarin],"change");
  old.choose(1);
  expect(mandarin.enabled).toBe(true);
  f.menu()!.choose(0);
  expect([cantonese.enabled,mandarin.enabled]).toEqual([true,false]);
  expect(readTrackPreferences(title).audio).toEqual({name:"粤语",lang:"yue"});

  const commentary = track("Commentary","en");
  f.set([cantonese,mandarin,commentary]);
  expect(commentary.enabled).toBe(false); // late preferred track cannot override a manual choice
  const current = f.menu()!;
  f.useSource("https://example.org/other.mp4");
  current.choose(1);
  expect(mandarin.enabled).toBe(false);
  f.list.dispatchEvent(new Event("change"));
  expect(f.menu()).toBeNull();
  const count = f.publish.mock.calls.length;
  f.dispose();
  f.list.dispatchEvent(new Event("addtrack"));
  expect(f.publish).toHaveBeenCalledTimes(count);
});

it("hides the menu for one track or an oversized list and never persists an ambiguous choice", () => {
  const f = fixture();
  const main = track("Main","en",true), duplicate = track("Main","en");
  f.set([main]);
  f.metadata();
  expect(f.menu()).toBeNull();
  f.set(Array.from({length:33},(_,i)=>track(String(i),"")));
  expect(f.menu()).toBeNull();
  f.set([main,duplicate]);
  f.menu()!.choose(1);
  expect(duplicate.enabled).toBe(true);
  expect(readTrackPreferences(title).audio).toBeUndefined();
  f.video.dispatchEvent(new Event("emptied"));
  expect(f.menu()).toBeNull();
  f.dispose();
});
