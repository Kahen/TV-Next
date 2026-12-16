// @vitest-environment jsdom
import {cleanup, fireEvent, render, screen} from "@testing-library/react";
import {afterEach, expect, it, vi} from "vitest";
import CaptionTranscript, {captionTranscript, seekToTranscriptCue} from "./CaptionTranscript";

afterEach(cleanup);
const vtt = "WEBVTT\n\nNOTE omit\ncontinued\n\nSTYLE\n::cue {color: white}\n\n" +
  "first\n00:01.000 --> 00:02.000 line:50%\n<b>First</b> &lt;text&gt;\n\n" +
  "00:05.000 --> 00:07.000\nSecond line\nmore\n";

it("extracts only cue text, applies offsets, and drops ended cues", () => {
  expect(captionTranscript(vtt, -3).entries).toEqual([{seconds:2,endSeconds:4,text:"Second line more"}]);
  expect(captionTranscript(vtt, 0.5).entries[0]).toEqual({seconds:1.5,endSeconds:2.5,text:"First <text>"});
});

it("filters plain text and seeks at the cue's adjusted time", () => {
  const seek = vi.fn(() => true);
  render(<CaptionTranscript vtt={vtt} offset={0.5} seek={seek} />);
  fireEvent.click(screen.getByRole("button", {name:"展开外挂字幕文本"}));
  fireEvent.change(screen.getByRole("searchbox", {name:"搜索外挂字幕"}), {target:{value:"text"}});
  expect(screen.queryByText(/Second line/)).toBeNull();
  fireEvent.click(screen.getByRole("button", {name:/First <text>/}));
  expect(seek).toHaveBeenCalledWith(1.5);
});

it("seeks only when the position is inside an actual seekable range", () => {
  const video = document.createElement("video");
  Object.defineProperties(video, {
    readyState:{value:1}, duration:{value:30},
    seekable:{value:{length:1,start:()=>4,end:()=>28}}
  });
  expect(seekToTranscriptCue(video, 3)).toBe(false);
  expect(seekToTranscriptCue(video, 29)).toBe(false);
  expect(seekToTranscriptCue(video, 18)).toBe(true);
  expect(video.currentTime).toBe(18);
  expect(video.paused).toBe(true);
});

it("bounds the rows and skips invalid time ranges", () => {
  const cue = "\n\n00:01.000 --> 00:02.000\ncaption";
  const result = captionTranscript("WEBVTT\n\n00:09.000 --> 00:02.000\ninvalid" + cue.repeat(5001), 0);
  expect(result.truncated).toBe(true);
  expect(result.entries).toHaveLength(5000);
  expect(result.entries.at(-1)?.text).toBe("caption");
});


it("locates a late active cue using the adjusted clock, without seeking", () => {
  const seek = vi.fn(() => true);
  const playbackTime = vi.fn<() => number | undefined>().mockReturnValue(2.75);
  const many = "WEBVTT" + "\n\n00:01.000 --> 00:02.000\nearly".repeat(50) +
    "\n\n00:02.000 --> 00:04.000\nlate";
  render(<CaptionTranscript vtt={many} offset={0.5} seek={seek} playbackTime={playbackTime} />);
  fireEvent.click(screen.getByRole("button", {name:"展开外挂字幕文本"}));
  fireEvent.change(screen.getByRole("searchbox"), {target:{value:"early"}});
  fireEvent.click(screen.getByRole("button", {name:"定位当前字幕"}));
  expect(document.activeElement).toBe(screen.getByRole("button", {name:/late/}));
  expect((screen.getByRole("searchbox") as HTMLInputElement).value).toBe("");
  expect(seek).not.toHaveBeenCalled();
  playbackTime.mockReturnValue(4.5);
  fireEvent.click(screen.getByRole("button", {name:"定位当前字幕"}));
  expect(screen.getByText("当前播放时间没有外挂字幕。")).toBeTruthy();
  expect(seek).not.toHaveBeenCalled();
});


it("follows the active cue without seeking or stealing focus and stops on manual search", () => {
  const seek = vi.fn(() => true);
  const video = document.createElement("video");
  Object.defineProperties(video, {readyState:{value:1}, duration:{value:20}});
  const many = "WEBVTT" + "\n\n00:01.000 --> 00:02.000\nearly".repeat(50) +
    "\n\n00:05.000 --> 00:07.000\nlate";
  render(<CaptionTranscript vtt={many} offset={0.5} seek={seek} videoRef={{current:video}} />);
  fireEvent.click(screen.getByRole("button", {name:"展开外挂字幕文本"}));
  const follow = screen.getByRole("checkbox", {name:"跟随当前字幕"}) as HTMLInputElement;
  expect(follow.checked).toBe(false);
  follow.focus();
  fireEvent.click(follow);
  video.currentTime = 5.75;
  fireEvent.timeUpdate(video);
  expect(screen.getByRole("button", {name:/late/}).getAttribute("aria-current")).toBe("true");
  expect(document.activeElement).toBe(follow);
  expect(seek).not.toHaveBeenCalled();
  fireEvent.change(screen.getByRole("searchbox"), {target:{value:"early"}});
  video.currentTime = 6;
  fireEvent.timeUpdate(video);
  expect(follow.checked).toBe(false);
  expect(screen.queryByRole("button", {name:/late/})).toBeNull();
});
