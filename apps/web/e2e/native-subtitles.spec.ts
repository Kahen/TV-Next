import { expect, test } from "@playwright/test";

test("browser text tracks can switch, turn off and yield to imported subtitles", async ({page}) => {
  await page.goto("/");
  await page.getByLabel("快速播放").fill("http://127.0.0.1:8765/fixture.mp4");
  await page.getByRole("button",{name:/播放 URL/}).click();
  const video = page.getByLabel("视频播放器");
  await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(1);
  await video.evaluate(node => {
    const player = node as HTMLVideoElement;
    // Use real browser TextTracks with owned sample cues; no dependence on platform HLS demux.
    const first = player.addTextTrack("subtitles","English fixture","en");
    const second = player.addTextTrack("captions","Chinese fixture","zh");
    first.addCue(new VTTCue(0, 10, "English owned cue"));
    second.addCue(new VTTCue(0, 10, "Chinese owned cue"));
    second.mode = "disabled";
    first.mode = "showing";
  });
  const picker = page.getByRole("combobox",{name:"内嵌字幕",exact:true});
  await expect(picker).toHaveValue("0");
  await picker.selectOption({label:"2. Chinese fixture（zh）"});
  await expect(picker).toHaveValue("1");

  await page.locator('input[type=file][accept^=".srt,.vtt"]').setInputFiles({
    name:"sidecar.vtt",mimeType:"text/vtt",buffer:Buffer.from("WEBVTT\n\n00:00:00.000 --> 00:00:10.000\nOwned external cue\n")
  });
  await expect(picker).toBeDisabled();
  const modes = () => video.evaluate(node => Object.fromEntries(Array.from((node as HTMLVideoElement).textTracks,
    track => [track.label,track.mode])));
  await expect.poll(modes).toEqual({"English fixture":"disabled","Chinese fixture":"disabled","外置字幕":"showing"});
  await page.getByRole("button",{name:"移除字幕"}).click();
  await expect(picker).toBeEnabled();
  await expect(picker).toHaveValue("1");
  await picker.selectOption("-1");
  await expect.poll(modes).toEqual({"English fixture":"disabled","Chinese fixture":"disabled"});
});
