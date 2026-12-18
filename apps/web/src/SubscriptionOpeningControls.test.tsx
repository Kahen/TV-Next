// @vitest-environment jsdom
import {act, cleanup, fireEvent, render, screen} from "@testing-library/react";
import {createRef} from "react";
import {afterEach, expect, it} from "vitest";
import SubscriptionOpeningControls from "./SubscriptionOpeningControls";
import {readTrackPreferences, saveTrackPreference} from "./hlsTrackPreferences";
import type {HlsSkipSource} from "./ProviderSkipControls";

afterEach(() => {cleanup(); localStorage.clear();});

const title = "a".repeat(64), otherTitle = "b".repeat(64);
const url = "https://example.invalid/owned.mp4";
const label = "标记此处为片头结束";
const jump = "跳过我的片头（42秒）";

it("saves a manual mark per subscription title and only seeks on a click", () => {
  const element = document.createElement("video");
  let clock = 42.8, source = url;
  Object.defineProperties(element, {
    currentSrc: {get: () => source}, readyState: {value: 1}, duration: {value: 120},
    currentTime: {get: () => clock, set: (value: number) => {clock = value;}},
    seekable: {value: {length: 1, start: () => 0, end: () => 120}}
  });
  const video = createRef<HTMLVideoElement>();
  video.current = element;
  const owner = new AbortController();
  const hlsSource = createRef<HlsSkipSource>();
  const props = {video, signal:owner.signal, mediaURL:url, hlsSource};
  const view = render(<SubscriptionOpeningControls key={title} titleKey={title} {...props}/>);
  fireEvent.click(screen.getByRole("button",{name:label}));
  expect(readTrackPreferences(title).openingMark).toBe(42);
  expect(readTrackPreferences(otherTitle).openingMark).toBeUndefined();
  expect(clock).toBe(42.8);
  clock = 5;
  fireEvent(element, new Event("timeupdate"));
  expect(clock).toBe(5);
  source = "https://example.invalid/changed.mp4";
  fireEvent.click(screen.getByRole("button",{name:jump}));
  expect(clock).toBe(5);
  source = url;
  fireEvent.click(screen.getByRole("button",{name:jump}));
  expect(clock).toBe(42);
  view.rerender(<SubscriptionOpeningControls key={otherTitle} titleKey={otherTitle} {...props}/>);
  expect(screen.queryByRole("button",{name:jump})).toBeNull();
  view.rerender(<SubscriptionOpeningControls key={title} titleKey={title} {...props}/>);
  expect(screen.getByRole("button",{name:jump})).toBeTruthy();
  act(() => owner.abort());
  clock = 5;
  fireEvent.click(screen.getByRole("button",{name:jump}));
  expect(clock).toBe(5);
});

it("rejects an invalid saved mark and never marks an HLS live or unknown timeline", () => {
  saveTrackPreference(title, "openingMark", 901);
  expect(readTrackPreferences(title).openingMark).toBeUndefined();
  const video = createRef<HTMLVideoElement>();
  video.current = document.createElement("video");
  const hlsSource = createRef<HlsSkipSource>();
  hlsSource.current = {url, objectURL:"blob:fixture", live:null};
  Object.defineProperties(video.current, {
    currentSrc:{value:"blob:fixture"}, readyState:{value:1}, currentTime:{value:30}, duration:{value:120},
    seekable:{value:{length:1,start:()=>0,end:()=>120}}
  });
  render(<SubscriptionOpeningControls titleKey={title} video={video} signal={new AbortController().signal}
    mediaURL={url} hlsSource={hlsSource}/>);
  expect(screen.queryByRole("button",{name:label})).toBeNull();
  hlsSource.current.live = true;
  fireEvent(video.current,new Event("progress"));
  expect(screen.queryByRole("button",{name:label})).toBeNull();
});
