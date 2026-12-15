// @vitest-environment jsdom
import {cleanup, fireEvent, render, screen} from "@testing-library/react";
import {afterEach, expect, it, vi} from "vitest";
import CaptionTranscript, {captionTranscript, seekToTranscriptCue} from "./CaptionTranscript";

afterEach(cleanup);
const vtt = "WEBVTT\n\nNOTE omit\ncontinued\n\nSTYLE\n::cue {color: white}\n\n" +
  "first\n00:01.000 --> 00:02.000 line:50%\n<b>First</b> &lt;text&gt;\n\n" +
  "00:05.000 --> 00:07.000\nSecond line\nmore\n";

it("extracts only cue text, applies offsets, and drops ended cues", () => {
  expect(captionTranscript(vtt, -3).entries).toEqual([{seconds:2,text:"Second line more"}]);
  expect(captionTranscript(vtt, 0.5).entries[0]).toEqual({seconds:1.5,text:"First <text>"});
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
