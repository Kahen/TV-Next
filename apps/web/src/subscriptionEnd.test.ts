import { expect, it, vi } from "vitest";
import { consumeSubscriptionEnd, seekToSubscriptionEnd } from "./subscriptionEnd";

const trusted = {isTrusted:true};
const fixture = () => ({currentSrc:"https://example.invalid/fixture.mp4", duration:90,
  currentTime:75, error:null, loop:false});

it("accepts an owned, requested EOF after the native clock resets, but at most once", () => {
  const media = fixture();
  const {signal} = new AbortController();
  expect(consumeSubscriptionEnd(trusted,media,signal)).toBe(false);
  expect(seekToSubscriptionEnd(media,signal)).toBe(true);
  expect(media.currentTime).toBe(90);
  media.currentTime = 0;
  expect(consumeSubscriptionEnd({isTrusted:false},media,signal)).toBe(false);
  expect(consumeSubscriptionEnd(trusted,media,signal)).toBe(true);
  expect(consumeSubscriptionEnd(trusted,media,signal)).toBe(false);
});

it("rejects old or cancelled ownership, different media, and expired requests", () => {
  const media = fixture();
  const owner = new AbortController();
  const next = new AbortController();
  expect(seekToSubscriptionEnd(media,owner.signal)).toBe(true);
  expect(consumeSubscriptionEnd(trusted,media,next.signal)).toBe(false);
  expect(seekToSubscriptionEnd(media,owner.signal)).toBe(true);
  media.currentSrc += "?different";
  expect(consumeSubscriptionEnd(trusted,media,owner.signal)).toBe(false);
  expect(seekToSubscriptionEnd(media,owner.signal)).toBe(true);
  owner.abort();
  expect(consumeSubscriptionEnd(trusted,media,owner.signal)).toBe(false);
  expect(seekToSubscriptionEnd(media,owner.signal)).toBe(false);
  const clock = vi.spyOn(performance,"now").mockReturnValue(100);
  try {
    expect(seekToSubscriptionEnd(media,next.signal)).toBe(true);
    clock.mockReturnValue(5101);
    expect(consumeSubscriptionEnd(trusted,media,next.signal)).toBe(false);
  } finally {
    clock.mockRestore();
  }
});

it("does not leave evidence behind if the decoder rejects the EOF seek", () => {
  const media = fixture();
  Object.defineProperty(media, "currentTime", {set:()=>{throw new Error("not seekable");}});
  const {signal} = new AbortController();
  expect(seekToSubscriptionEnd(media,signal)).toBe(false);
  expect(consumeSubscriptionEnd(trusted,media,signal)).toBe(false);
});
