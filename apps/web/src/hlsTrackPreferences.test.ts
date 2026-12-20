// @vitest-environment jsdom
import {afterEach, expect, it} from "vitest";
import {matchingTrack, ownedHlsVod, readTrackPreferences, saveTrackPreference, trackIdentity} from "./hlsTrackPreferences";

afterEach(() => localStorage.clear());

it("never guesses among duplicate or missing rendition identities", () => {
  const choice = trackIdentity({name: "中文", lang: "ZH"});
  expect(matchingTrack([{name: "English", lang: "en"}, {name: "中文", lang: "zh"}], choice)).toBe(1);
  expect(matchingTrack([{name: "中文", lang: "zh"}, {name: "中文", lang: "zh"}], choice)).toBe(-1);
  expect(matchingTrack([{name: "中文", lang: "yue"}], choice)).toBe(-1);
  expect(trackIdentity({name: " " })).toBeUndefined();
  expect(trackIdentity({name: "x".repeat(161)})).toBeUndefined();
});

it("keeps audio and subtitle preferences independent and bounds the number of titles", () => {
  const key = (n: number) => n.toString(16).padStart(64, "0");
  const preference = trackIdentity({name: "中文", lang: "zh"});
  saveTrackPreference(key(1), "audio", preference);
  saveTrackPreference(key(1), "subtitle", "off");
  expect(readTrackPreferences(key(1))).toEqual({audio: preference, subtitle: "off"});
  saveTrackPreference(key(1), "audio", undefined);
  expect(readTrackPreferences(key(1)).subtitle).toBe("off");
  for (let n = 2; n <= 101; n++) saveTrackPreference(key(n), "subtitle", "off");
  expect(readTrackPreferences(key(1))).toEqual({});
  expect(readTrackPreferences(key(101)).subtitle).toBe("off");
});

it("rejects corrupt stored speeds and preserves audio/subtitles on rate changes", () => {
  const id = "a".repeat(64);
  for (const speed of [0, -1, 4, "1.5", null, {}, 1.1]) {
    localStorage.setItem("tv-next-hls-track-preferences-v1", JSON.stringify([[id, {subtitle: "off", speed}]]));
    expect(readTrackPreferences(id).speed).toBeUndefined();
    expect(readTrackPreferences(id).subtitle).toBe("off");
  }
  const audio = trackIdentity({name: "English", lang: "en"});
  saveTrackPreference(id, "audio", audio);
  saveTrackPreference(id, "speed", 2);
  expect(readTrackPreferences(id)).toMatchObject({audio, subtitle: "off", speed: 2});
  saveTrackPreference(id, "speed", undefined);
  expect(readTrackPreferences(id)).toMatchObject({audio, subtitle: "off"});
  expect(readTrackPreferences(id).speed).toBeUndefined();
});

it("remembers each episode-order switch per title without changing media preferences", () => {
  const a = "a".repeat(64), b = "b".repeat(64);
  saveTrackPreference(a, "speed", 1.25);
  saveTrackPreference(a, "reverseEpisodeList", true);
  saveTrackPreference(a, "reverseEpisodePlayback", true);
  saveTrackPreference(b, "reverseEpisodePlayback", true);
  saveTrackPreference(a, "reverseEpisodeList", undefined);
  expect(readTrackPreferences(a)).toEqual({speed: 1.25, reverseEpisodePlayback: true});
  expect(readTrackPreferences(b)).toEqual({reverseEpisodePlayback: true});
  localStorage.setItem("tv-next-hls-track-preferences-v1", JSON.stringify([[a, {
    speed: 1.25, reverseEpisodeList: "true", reverseEpisodePlayback: 1
  }]]));
  expect(readTrackPreferences(a)).toEqual({speed: 1.25});
});


it("recognizes only explicitly non-live HLS for the current exact object URL and manifest", () => {
  const source = {url: "https://owned.invalid/hls", objectURL: "blob:https://owned.invalid/vod", live: false};
  expect(ownedHlsVod(source, source.url, source.objectURL)).toBe(true);
  for (const live of [true, null])
    expect(ownedHlsVod({...source, live}, source.url, source.objectURL)).toBe(false);
  expect(ownedHlsVod(source, source.url, "blob:https://owned.invalid/old")).toBe(false);
  expect(ownedHlsVod(source, "https://owned.invalid/other", source.objectURL)).toBe(false);
  expect(ownedHlsVod({...source, objectURL: source.url}, source.url, source.url)).toBe(false);
});
