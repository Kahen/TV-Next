import {expect, it} from "vitest";
import {subscriptionOpeningStart} from "./hlsTrackPreferences";

it("starts at the later of an enabled opening mark or saved progress", () => {
  expect(subscriptionOpeningStart(90,undefined,16)).toBe(16);
  expect(subscriptionOpeningStart(90,5,16)).toBe(16);
  expect(subscriptionOpeningStart(90,60,16)).toBe(60);
});

it("ignores unavailable, out-of-range or live opening marks without changing the old start", () => {
  expect(subscriptionOpeningStart(90,undefined,undefined)).toBeUndefined();
  expect(subscriptionOpeningStart(90,30,false)).toBe(30);
  expect(subscriptionOpeningStart(15,undefined,16)).toBeUndefined();
  expect(subscriptionOpeningStart(Infinity,undefined,16)).toBeUndefined();
});
