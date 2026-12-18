// @vitest-environment jsdom
import {webcrypto} from "node:crypto";
import {afterEach, expect, it, vi} from "vitest";
import {readTrackPreferences, saveTrackPreference} from "./hlsTrackPreferences";
import {restoredSubscriptionEpisode, subscriptionEpisodeDigest, subscriptionLineDigests} from "./subscriptionEpisodes";

afterEach(() => {vi.unstubAllGlobals(); localStorage.clear();});

it("recovers a unique playable episode by title and line, regardless of the episode index", async () => {
  vi.stubGlobal("crypto", webcrypto);
  const title = "a".repeat(64), otherTitle = "b".repeat(64);
  const first = {name:"First episode",playable:true}, last = {name:"Last episode",playable:true};
  const scope = (key: string, name: string) => subscriptionLineDigests(key,[{name,episodes:[first,last]}]).then(map => map.get(0));
  const line = await scope(title,"Owned line");
  const saved = await subscriptionEpisodeDigest(line,[first,last],1);
  expect(saved).toMatch(/^[a-f0-9]{64}$/);
  expect(await restoredSubscriptionEpisode(line,[last,first],saved)).toBe(0);
  expect(await restoredSubscriptionEpisode(await scope(otherTitle,"Owned line"),[last],saved)).toBeNull();
  expect(await restoredSubscriptionEpisode(await scope(title,"Other line"),[last],saved)).toBeNull();
  expect(await restoredSubscriptionEpisode(line,[first],saved)).toBeNull();
  expect(await restoredSubscriptionEpisode(line,[{...last,playable:false}],saved)).toBeNull();
  expect(await restoredSubscriptionEpisode(line,[{...last,name:" Last episode ",playable:false},last],saved)).toBeNull();
  expect(await restoredSubscriptionEpisode(line,[last,...Array(512).fill(first)],saved)).toBeNull();
  expect(await subscriptionEpisodeDigest(line,[last,last],1)).toBeUndefined();
});

it("stores the digest alongside prior preferences and rejects malformed values", () => {
  const title = "a".repeat(64), digest = "f".repeat(64);
  saveTrackPreference(title,"reverseEpisodeList",true);
  saveTrackPreference(title,"lastEpisodeDigest",digest);
  expect(readTrackPreferences(title)).toMatchObject({reverseEpisodeList:true,lastEpisodeDigest:digest});
  saveTrackPreference(title,"lastEpisodeDigest",undefined);
  expect(readTrackPreferences(title).lastEpisodeDigest).toBeUndefined();
  localStorage.setItem("tv-next-hls-track-preferences-v1",JSON.stringify([[title,{lastEpisodeDigest:"not a digest"}]]));
  expect(readTrackPreferences(title).lastEpisodeDigest).toBeUndefined();
});
