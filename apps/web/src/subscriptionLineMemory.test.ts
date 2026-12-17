// @vitest-environment jsdom
import {webcrypto} from "node:crypto";
import {afterEach, expect, it, vi} from "vitest";
import {readTrackPreferences, saveTrackPreference} from "./hlsTrackPreferences";
import {restoredSubscriptionLine, subscriptionLineDigests} from "./subscriptionEpisodes";

afterEach(() => { vi.unstubAllGlobals(); localStorage.clear(); });

it("restores a uniquely named playable line across reordered lists, never by index", async () => {
  vi.stubGlobal("crypto", webcrypto);
  const line = (name: string, playable = true) => ({name,episodes:[{name:"Fixture Episode",playable}]});
  const a = line("Primary"), b = line("Owned Alternate"), c = line("Extra");
  const title = "a".repeat(64);
  const start = await subscriptionLineDigests(title, [a,c,b]);
  const saved = start.get(2);
  expect(saved).toMatch(/^[a-f0-9]{64}$/);
  expect(restoredSubscriptionLine(await subscriptionLineDigests(title, [a,b,c]), saved)).toBe(1);
  expect(restoredSubscriptionLine(await subscriptionLineDigests(title, [a,b,line(b.name,false)]), saved)).toBe(0);
  expect(restoredSubscriptionLine(await subscriptionLineDigests(title, [a,line(b.name,false)]), saved)).toBe(0);
  expect(restoredSubscriptionLine(await subscriptionLineDigests(title, [a,c]), saved)).toBe(0);
  expect(restoredSubscriptionLine(await subscriptionLineDigests("b".repeat(64), [a,b,c]), saved)).toBe(0);
  expect((await subscriptionLineDigests(title, [a,line("   ")])).has(1)).toBe(false);
});

it("stores only a valid line digest without resetting other title preferences", () => {
  const title = "a".repeat(64);
  const digest = "f".repeat(64);
  saveTrackPreference(title,"reverseEpisodeList",true);
  saveTrackPreference(title,"lastLineDigest",digest);
  expect(readTrackPreferences(title)).toMatchObject({reverseEpisodeList:true,lastLineDigest:digest});
  saveTrackPreference(title,"lastLineDigest",undefined);
  expect(readTrackPreferences(title)).toMatchObject({reverseEpisodeList:true});
  localStorage.setItem("tv-next-hls-track-preferences-v1",JSON.stringify([[title,{lastLineDigest:["not a hash"]}]]));
  expect(readTrackPreferences(title).lastLineDigest).toBeUndefined();
});
