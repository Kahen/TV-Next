// @vitest-environment jsdom
import {webcrypto} from "node:crypto";
import {act, cleanup, fireEvent, render, screen, waitFor} from "@testing-library/react";
import {afterEach, beforeEach, expect, it, vi} from "vitest";

const hls = vi.hoisted(() => {
  const instances: FakeHls[] = [];
  class FakeHls {
    static Events = {
      MEDIA_ATTACHED: "mediaAttached", LEVEL_LOADED: "levelLoaded", ERROR: "error",
      AUDIO_TRACKS_UPDATED: "tracksUpdated", AUDIO_TRACK_SWITCHING: "trackSwitching",
      AUDIO_TRACK_SWITCHED: "trackSwitched",
      SUBTITLE_TRACKS_UPDATED: "subtitlesUpdated", SUBTITLE_TRACK_SWITCH: "subtitleSwitch"
    };
    static isSupported() { return true; }
    audioTracks: {name: string; lang?: string}[] = [];
    audioTrack = -1;
    subtitleTracks: {name: string; lang?: string}[] = [];
    subtitleDisplay = true;
    private subtitleIndex = -1;
    get subtitleTrack() { return this.subtitleIndex; }
    set subtitleTrack(index: number) {
      this.subtitleIndex = index;
      this.emit("subtitleSwitch");
    }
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
vi.mock("./api", async original => ({
  ...await original<typeof import("./api")>(),
  requestJson: vi.fn()
}));
import App from "./App";
import {requestJson} from "./api";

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
  vi.mocked(requestJson).mockReset();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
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


const subtitleSelector = () => screen.queryByRole<HTMLSelectElement>("combobox", {name: "HLS 字幕"});
const subtitles = [{name: "中文", lang: "zh"}, {name: "English", lang: "en"}];

it("selects or turns off HLS subtitles without changing the audio rendition", () => {
  render(<App />);
  play();
  const player = hls.instances[0];
  expect(subtitleSelector()).toBeNull();
  act(() => {
    player.audioTrack = 1;
    player.subtitleTracks = subtitles;
    player.emit("subtitlesUpdated");
  });
  expect(subtitleSelector()?.value).toBe("-1");
  fireEvent.change(subtitleSelector()!, {target: {value: "1"}});
  expect(player.subtitleTrack).toBe(1);
  expect(player.subtitleDisplay).toBe(true);
  expect(subtitleSelector()?.value).toBe("1");
  fireEvent.change(subtitleSelector()!, {target: {value: "-1"}});
  expect(player.subtitleTrack).toBe(-1);
  expect(player.subtitleDisplay).toBe(false);
  expect(player.audioTrack).toBe(1);
  play();
  act(() => { player.subtitleTrack = 0; });
  expect(subtitleSelector()).toBeNull();
});

it("shows the exact external text track and lets the user switch back after removing it", async () => {
  vi.stubGlobal("URL", class extends URL {
    static createObjectURL = () => "blob:https://example.org/owned-subtitle";
    static revokeObjectURL = () => {};
  });
  const view = render(<App />);
  play();
  const player = hls.instances[0];
  act(() => {
    player.subtitleTracks = subtitles;
    player.emit("subtitlesUpdated");
    player.subtitleTrack = 0;
  });
  const internal = {mode: "disabled"};
  const external = {mode: "disabled"};
  Object.defineProperty(view.container.querySelector("video"), "textTracks", {value: [internal, external]});
  const old = Object.getOwnPropertyDescriptor(HTMLTrackElement.prototype, "track");
  Object.defineProperty(HTMLTrackElement.prototype, "track", {value: external, configurable: true});
  try {
    const file = new File([], "Owned.srt");
    const bytes = new TextEncoder().encode("1\n00:00:00,000 --> 00:00:02,000\nOwned subtitle\n");
    Object.defineProperty(file, "arrayBuffer", {value: async () => bytes.buffer});
    fireEvent.change(screen.getByLabelText("加载 SRT / VTT / ASS / SSA / TTML"), {target: {files: [file]}});
    const remove = await screen.findByRole("button", {name: "移除字幕"});
    expect(subtitleSelector()?.disabled).toBe(true);
    // Mounting the track/button and applying the player's caption effects are separate commits.
    await waitFor(() => {
      expect(player.subtitleTrack).toBe(-1);
      expect(player.subtitleDisplay).toBe(false);
      expect(external.mode).toBe("showing");
      expect(internal.mode).toBe("disabled");
    });
    fireEvent.click(remove);
    expect(subtitleSelector()?.disabled).toBe(false);
    fireEvent.change(subtitleSelector()!, {target: {value: "0"}});
    expect(player.subtitleTrack).toBe(0);
    expect(player.subtitleDisplay).toBe(true);
  } finally {
    if (old) Object.defineProperty(HTMLTrackElement.prototype, "track", old);
    else Reflect.deleteProperty(HTMLTrackElement.prototype, "track");
  }
});


it("remembers audio by identity and subtitle Off across episodes, but not across titles", async () => {
  vi.stubGlobal("crypto", webcrypto);
  const first = {id: "1", name: "Owned title"};
  const other = {id: "2", name: "Other title"};
  vi.mocked(requestJson).mockImplementation(async (path, body) => {
    const {vodId, episodeIndex} = body as {vodId?: string; episodeIndex?: number};
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content: '{"sites":[]}', sites: [{key: "owned", name: "Owned site", type: 4, support: "http-spider"}], depots: [], warnings: []};
      case "/api/v1/subscriptions/home":
        return {categories: [], items: [first, other], page: 1};
      case "/api/v1/subscriptions/detail":
        return {item: vodId === "1" ? first : other, lines: [{name: "Owned", episodes: [
          {name: "Episode 1", playable: true}, {name: "Episode 2", playable: true}
        ]}]};
      case "/api/v1/subscriptions/play":
        return {name: `Episode ${(episodeIndex ?? 0) + 1}`, lineName: "Owned", url: "https://example.org/owned.m3u8"};
      default:
        throw Error("Unexpected path " + path);
    }
  });

  render(<App />);
  fireEvent.click(screen.getByRole("button", {name: /影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"), {target: {value: '{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button", {name: "加载订阅"}));
  fireEvent.click(await screen.findByRole("button", {name: "Owned site"}));
  fireEvent.click(await screen.findByRole("button", {name: "Owned title"}));

  async function openEpisode(episode: string, index: number, renditionList = audio, subtitlesList = subtitles) {
    fireEvent.click(await screen.findByRole("button", {name: episode}));
    await screen.findByText(new RegExp(" · " + episode));
    await waitFor(() => expect(hls.instances[index]).toBeDefined());
    const player = hls.instances[index];
    await act(async () => {
      player.audioTracks = renditionList;
      player.subtitleTracks = subtitlesList;
      player.audioTrack = 0;
      player.subtitleTrack = 0;
      player.emit("tracksUpdated");
      player.emit("subtitlesUpdated");
    });
    return player;
  }

  await openEpisode("Episode 1", 0);
  fireEvent.change(selector()!, {target: {value: "1"}});
  fireEvent.change(subtitleSelector()!, {target: {value: "-1"}});
  const reordered = [{name: "English", lang: "en"}, audio[0], audio[1]];
  const next = await openEpisode("Episode 2", 1, reordered);
  expect(next.audioTrack).toBe(2);
  expect(next.subtitleTrack).toBe(-1);
  expect(next.subtitleDisplay).toBe(false);

  fireEvent.click(screen.getByRole("button", {name: "Other title"}));
  // The previous detail can still render its Episode 1 while the new
  // subscription detail loads. Wait for the intended title before clicking.
  await screen.findByRole("heading", {name: "Other title"});
  const otherTitle = await openEpisode("Episode 1", 2, reordered);
  expect(screen.getByText("Other title · Episode 1")).toBeDefined();
  expect(otherTitle.audioTrack).toBe(0);
  expect(otherTitle.subtitleTrack).toBe(0);

  // Save choices in this second title, then revisit with active groups that do not have them.
  fireEvent.change(selector()!, {target: {value: "2"}});
  fireEvent.change(subtitleSelector()!, {target: {value: "1"}});
  const later = await openEpisode("Episode 2", 3, [reordered[0], audio[0]], [subtitles[0]]);
  expect(later.audioTrack).toBe(0);
  expect(later.subtitleTrack).toBe(0);
  await act(async () => {
    later.audioTracks = reordered;
    later.subtitleTracks = [{name: "Español", lang: "es"}, subtitles[0], subtitles[1]];
    later.emit("tracksUpdated");
    later.emit("subtitlesUpdated");
  });
  expect(later.audioTrack).toBe(2);
  expect(later.subtitleTrack).toBe(2);

  // A manual choice made before a later group appears takes precedence over auto-restore.
  const manual = await openEpisode("Episode 1", 4, [reordered[0], audio[0]], [subtitles[0]]);
  fireEvent.change(selector()!, {target: {value: "1"}});
  fireEvent.change(subtitleSelector()!, {target: {value: "-1"}});
  await act(async () => {
    manual.audioTracks = reordered;
    manual.subtitleTracks = subtitles;
    manual.emit("tracksUpdated");
    manual.emit("subtitlesUpdated");
  });
  expect(manual.audioTrack).toBe(1);
  expect(manual.subtitleTrack).toBe(-1);
});

it("shows the native browser's audio tracks for native HLS without starting hls.js", () => {
  vi.mocked(HTMLMediaElement.prototype.canPlayType).mockReturnValue("maybe");
  const view = render(<App />);
  const video = view.container.querySelector("video")!;
  const list = Object.assign(new EventTarget(), {
    length:2, 0:{label:"普通话",language:"cmn",enabled:true}, 1:{label:"粤语",language:"yue",enabled:false}
  });
  Object.defineProperties(video, {audioTracks:{value:list}, currentSrc:{get:()=>video.src}, readyState:{value:1}});
  play();
  expect(hls.instances).toHaveLength(0);
  expect(screen.queryByRole("combobox",{name:"音轨"})).toBeNull();
  fireEvent(video,new Event("loadedmetadata"));
  const menu = screen.getByRole<HTMLSelectElement>("combobox",{name:"音轨"});
  expect(menu.value).toBe("0");
  fireEvent.change(menu,{target:{value:"1"}});
  expect(menu.value).toBe("1");
  expect([list[0].enabled,list[1].enabled]).toEqual([false,true]);
  play("https://example.org/next.mp4");
  expect(screen.queryByRole("combobox",{name:"音轨"})).toBeNull();
});

it("temporarily plays at 2× without changing the selected rate or carrying the hold to another source", () => {
  render(<App />);
  play("https://example.org/owned.mp4");
  const player = screen.getByLabelText("视频播放器") as HTMLVideoElement;
  Object.defineProperty(player, "paused", {configurable: true, value: false});
  const rates = screen.getByRole("combobox", {name: "播放速度"});
  fireEvent.change(rates, {target: {value: "1.5"}});
  const hold = () => screen.getByRole("button", {name: "按住 2× 播放"});
  fireEvent.keyDown(hold(), {key: " "});
  fireEvent.keyDown(hold(), {key: " ", repeat: true});
  expect(player.playbackRate).toBe(2);
  expect(player.defaultPlaybackRate).toBe(1.5);
  fireEvent.keyUp(window, {key: "Enter"});
  expect(player.playbackRate).toBe(2);
  fireEvent.keyUp(window, {key: " "});
  expect(player.playbackRate).toBe(1.5);

  fireEvent.keyDown(hold(), {key: "Enter"});
  expect(player.playbackRate).toBe(2);
  fireEvent.pause(player);
  expect(player.playbackRate).toBe(1.5);

  fireEvent.keyDown(hold(), {key: "Enter"});
  fireEvent.change(rates, {target: {value: "2"}});
  fireEvent.keyUp(window, {key: "Enter"});
  expect(player.playbackRate).toBe(2);
  expect(player.defaultPlaybackRate).toBe(2);

  fireEvent.change(rates, {target: {value: "1.5"}});
  fireEvent.keyDown(hold(), {key: " "});
  expect(player.playbackRate).toBe(2);
  play("https://example.org/another.mp4");
  fireEvent.keyUp(window, {key: " "});
  expect(player.playbackRate).toBe(1);
});

it("restores the playback rate on the matching pointer release or window blur", () => {
  render(<App />);
  play("https://example.org/owned.mp4");
  const player = screen.getByLabelText("视频播放器") as HTMLVideoElement;
  Object.defineProperty(player, "paused", {configurable: true, value: false});
  const button = screen.getByRole("button", {name: "按住 2× 播放"});
  const pointer = (target: Element | Window, name: string, id: number, isPrimary = true) => {
    const event = new MouseEvent(name, {bubbles: true, button: 0});
    Object.defineProperties(event, {pointerId: {value: id}, isPrimary: {value: isPrimary}});
    fireEvent(target, event);
  };
  pointer(button, "pointerdown", 1, false);
  expect(player.playbackRate).toBe(1);
  pointer(button, "pointerdown", 1);
  expect(player.playbackRate).toBe(2);
  pointer(window, "pointerup", 2);
  expect(player.playbackRate).toBe(2);
  pointer(window, "pointercancel", 1);
  expect(player.playbackRate).toBe(1);
  pointer(button, "pointerdown", 3);
  expect(player.playbackRate).toBe(2);
  fireEvent.blur(window);
  expect(player.playbackRate).toBe(1);
});
