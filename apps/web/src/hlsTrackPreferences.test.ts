// @vitest-environment jsdom
import {afterEach, expect, it} from "vitest";
import {matchingTrack, readTrackPreferences, saveTrackPreference, trackIdentity} from "./hlsTrackPreferences";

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
