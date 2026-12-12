import { expect, it } from "vitest";
import { exportM3u } from "./playlistExport";

it("exports M3U while sanitizing control characters", () => {
  const text = exportM3u([
    { name: "A\nB", group: 'TV"News', tvgId: "ch1", url: "https://example.org/stream.mp4" },
    { name: "Bad", group: "x", url: "javascript:alert(1)" }
  ]);
  expect(text).toContain("#EXTM3U\n");
  expect(text).toContain('group-title="TV News" tvg-id="ch1",A B');
  expect(text).toContain("https://example.org/stream.mp4");
  expect(text).not.toContain("javascript:");
});

it("keeps the programme alias separate in the portable M3U", () => {
  const text = exportM3u([{name: "My News", group: "TV", tvgId: "news",
    tvgName: 'News "HD"', url: "https://example.org/live.m3u8"}]);
  expect(text).toContain('tvg-id="news" tvg-name="News  HD ",My News');
});

it("round-trips only a bounded declared channel number into M3U", () => {
  const channel = { name: "News", group: "TV", url: "https://example.org/live" };
  expect(exportM3u([{ ...channel, channelNumber: "003.1" }])).toContain('tvg-chno="003.1",News');
  expect(exportM3u([{ ...channel, channelNumber: "1\n#EXTINF" }])).not.toContain("tvg-chno");
});
