// @vitest-environment jsdom
import {cleanup, fireEvent, render, screen} from "@testing-library/react";
import {afterEach, expect, it, vi} from "vitest";
import DanmakuTranscript, {danmakuTranscriptRows} from "./DanmakuTranscript";
import type {DanmakuComment} from "./danmaku";

afterEach(cleanup);
const comment = (time: number, text: string, mode: DanmakuComment["mode"] = 1): DanmakuComment =>
  ({time, text, mode, color: "#fff", size: 25});

it("searches visible comments and seeks to the offset timestamp", () => {
  const seek = vi.fn(() => true);
  const comments = [comment(0, "before zero"), comment(2, "<hello>"),
    comment(3, "blocked word"), comment(5, "fixed type", 5)];
  render(<DanmakuTranscript comments={comments} modeMask={1} blocked="blocked" offset={-0.5} seek={seek} />);
  fireEvent.click(screen.getByRole("button", {name:"展开弹幕文本"}));
  expect(screen.queryByRole("button", {name:/blocked word|fixed type|before zero/})).toBeNull();
  fireEvent.change(screen.getByRole("searchbox"), {target:{value:"HELLO"}});
  fireEvent.click(screen.getByRole("button", {name:/<hello>/}));
  expect(seek).toHaveBeenCalledWith(1.5);
  expect(screen.getByRole("button", {name:/<hello>/}).querySelector("hello")).toBeNull();
});

it("bounds rendered rows, and reports a seek rejection", () => {
  const seek = vi.fn(() => false);
  render(<DanmakuTranscript comments={Array.from({length: 51}, (_, i) => comment(i, `row-${i}`))}
    modeMask={15} blocked="" offset={0} seek={seek} />);
  fireEvent.click(screen.getByRole("button", {name:"展开弹幕文本"}));
  expect(screen.queryByRole("button", {name:/row-50/})).toBeNull();
  fireEvent.click(screen.getByRole("button", {name:"下一页弹幕"}));
  fireEvent.click(screen.getByRole("button", {name:/row-50/}));
  expect(seek).toHaveBeenCalledWith(50);
  expect(screen.getByRole("alert").textContent).toContain("无法跳到");
});


it("collapses exact duplicates per adjusted second and keeps the earliest timestamp", () => {
  const rows = danmakuTranscriptRows([
    comment(1.1, "same"), comment(0.9, "same"), comment(1.2, "Same"),
    comment(1, "another"), comment(1.8, "same"), comment(1.3, "another"), comment(1.1, "same", 5),
  ], 0.25, 15, "");
  expect(rows.map(row => row.text)).toEqual(["same", "another", "Same", "same"]);
  expect(rows[0].position).toBeCloseTo(1.15);
  expect(rows[3].position).toBeCloseTo(2.05);
});
