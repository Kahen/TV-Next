// @vitest-environment jsdom
import {act, cleanup, fireEvent, render, screen} from "@testing-library/react";
import {afterEach, beforeEach, expect, it, vi} from "vitest";

const hls = vi.hoisted(() => {
  const instances: FakeHls[] = [];
  class FakeHls {
    static Events = {
      MEDIA_ATTACHED: "mediaAttached", LEVEL_LOADED: "levelLoaded", ERROR: "error",
      AUDIO_TRACKS_UPDATED: "tracksUpdated", AUDIO_TRACK_SWITCHING: "trackSwitching",
      AUDIO_TRACK_SWITCHED: "trackSwitched"
    };
    static isSupported() { return true; }
    audioTracks: {name: string; lang?: string}[] = [];
    audioTrack = -1;
    events = new Map<string, () => void>();
    constructor() { instances.push(this); }
    on(name: string, fn: () => void) { this.events.set(name, fn); }
    emit(name: string) { this.events.get(name)?.(); }
    loadSource() {}
    attachMedia() {}
    destroy() {}
  }
  return {FakeHls, instances};
});
vi.mock("hls.js", () => ({default: hls.FakeHls}));
import App from "./App";

beforeEach(() => {
  vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});
  vi.spyOn(HTMLMediaElement.prototype, "load").mockImplementation(() => {});
  vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(null);
  vi.spyOn(HTMLMediaElement.prototype, "canPlayType").mockReturnValue("");
});
afterEach(() => {
  cleanup();
  localStorage.clear();
  hls.instances.length = 0;
  vi.restoreAllMocks();
});

function play(url = "https://example.org/owned.m3u8") {
  fireEvent.change(screen.getByLabelText("快速播放"), {target: {value: url}});
  fireEvent.click(screen.getByRole("button", {name: /播放 URL/}));
}
const selector = () => screen.queryByRole<HTMLSelectElement>("combobox", {name: "HLS 音轨"});
const audio = [{name: "普通话", lang: "cmn"}, {name: "粤语", lang: "yue"}];

it("switches active hls.js audio and follows manifest and player changes", () => {
  render(<App />);
  play();
  const player = hls.instances[0];
  expect(selector()).toBeNull();
  act(() => {
    player.audioTracks = audio;
    player.audioTrack = 0;
    player.emit("tracksUpdated");
  });
  expect(selector()?.value).toBe("0");
  expect(screen.getByRole("option", {name: "2. 粤语（yue）"})).toBeTruthy();
  fireEvent.change(selector()!, {target: {value: "1"}});
  expect(player.audioTrack).toBe(1);
  expect(selector()?.value).toBe("1");
  act(() => {
    player.audioTrack = 0;
    player.emit("trackSwitched");
  });
  expect(selector()?.value).toBe("0");
  // The manifest replaced this group, but the render is still from the old one.
  player.audioTracks = [{name: "新音轨"}, audio[0]];
  fireEvent.change(selector()!, {target: {value: "1"}});
  expect(player.audioTrack).toBe(0);
});

it("ignores old hls.js events after replaying the same URL", () => {
  render(<App />);
  play();
  const previous = hls.instances[0];
  act(() => {
    previous.audioTracks = audio;
    previous.audioTrack = 1;
    previous.emit("tracksUpdated");
  });
  expect(selector()?.value).toBe("1");
  play();
  const current = hls.instances[1];
  expect(current).toBeDefined();
  expect(selector()).toBeNull();
  act(() => previous.emit("trackSwitched"));
  expect(selector()).toBeNull();
  act(() => {
    current.audioTracks = audio;
    current.audioTrack = 0;
    current.emit("tracksUpdated");
  });
  expect(selector()?.value).toBe("0");
  play("https://example.org/owned.mp4");
  expect(selector()).toBeNull();
});

it("does not add a custom selector for native HLS playback", () => {
  vi.mocked(HTMLMediaElement.prototype.canPlayType).mockReturnValue("maybe");
  render(<App />);
  play();
  expect(hls.instances).toHaveLength(0);
  expect(selector()).toBeNull();
});
