import { expect, it } from "vitest";
import { isTrustedNativeSubscriptionEnd } from "./subscriptionEpisodes";

it("accepts an actual native end notification only for the expected media at EOF", () => {
  const url = "https://example.invalid/fixture.mp4";
  const media = {currentSrc:url, duration:90, currentTime:89.9, error:null, loop:false};
  expect(isTrustedNativeSubscriptionEnd({isTrusted:true},media,url)).toBe(true);
  expect(isTrustedNativeSubscriptionEnd({isTrusted:false},media,url)).toBe(false);
  expect(isTrustedNativeSubscriptionEnd({isTrusted:true},media,url+"?old")).toBe(false);
  expect(isTrustedNativeSubscriptionEnd({isTrusted:true},{...media,currentTime:72},url)).toBe(false);
  expect(isTrustedNativeSubscriptionEnd({isTrusted:true},{...media,duration:Infinity},url)).toBe(false);
  expect(isTrustedNativeSubscriptionEnd({isTrusted:true},{...media,loop:true},url)).toBe(false);
});
