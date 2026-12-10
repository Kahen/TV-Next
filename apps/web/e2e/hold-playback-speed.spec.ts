import {expect, test} from "@playwright/test";

test("holding the speed button boosts actual playback only until released", async ({page}) => {
  await page.goto("/");
  await page.getByLabel("快速播放").fill("http://127.0.0.1:8765/fixture.mp4");
  await page.getByRole("button",{name:/播放 URL/}).click();
  const video = page.getByLabel("视频播放器");
  await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(1);
  await video.evaluate(async node => {
    const player = node as HTMLVideoElement;
    player.muted = true;
    await player.play();
  });
  await page.getByRole("combobox",{name:"播放速度"}).selectOption("1.5");
  const hold = page.getByRole("button",{name:"按住 2× 播放"});
  const rates = () => video.evaluate(node => {
    const player = node as HTMLVideoElement;
    return [player.playbackRate, player.defaultPlaybackRate];
  });
  await hold.hover();
  await page.mouse.down();
  await expect.poll(rates).toEqual([2,1.5]);
  await page.mouse.up();
  await expect.poll(rates).toEqual([1.5,1.5]);
  await hold.focus();
  await page.keyboard.down("Space");
  await expect.poll(rates).toEqual([2,1.5]);
  await page.keyboard.up("Space");
  await expect.poll(rates).toEqual([1.5,1.5]);
});
