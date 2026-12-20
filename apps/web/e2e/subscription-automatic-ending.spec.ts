import { expect, test, type Locator } from "@playwright/test";

test.use({serviceWorkers:"block"});

async function seek(video: Locator, seconds: number, keepPlaying = false) {
  await video.evaluate(async (node, {seconds, keepPlaying}) => {
    const player = node as HTMLVideoElement;
    if (!keepPlaying) player.pause();
    await new Promise<void>(resolve => {
      player.addEventListener("seeked", () => resolve(), {once:true});
      player.currentTime = seconds;
    });
  }, {seconds, keepPlaying});
}

async function play(video: Locator) {
  await video.evaluate(async node => {
    const player = node as HTMLVideoElement;
    player.muted = true;
    await player.play();
  });
}

test("skips a naturally reached custom ending and advances on the browser's actual ended event", async ({page}) => {
  const item = {id:"ending-series",name:"Owned ending series"};
  const episodes = [{name:"Owned first episode",playable:true},{name:"Owned second episode",playable:true}];
  const played: number[] = [];
  await page.route("**/api/v1/subscriptions/*", async route => {
    const request = route.request();
    switch (new URL(request.url()).pathname.split("/").pop()) {
      case "load": return route.fulfill({json:{content:'{"sites":[]}',sites:[
        {key:"own",name:"Owned ending site",type:4,support:"http-spider"}
      ],depots:[],warnings:[],liveCount:0}});
      case "home": return route.fulfill({json:{categories:[],items:[item],page:1,hasMore:false}});
      case "detail": return route.fulfill({json:{item,lines:[{name:"Owned ending line",episodes}]}});
      case "play": {
        const index: number = request.postDataJSON().episodeIndex;
        played.push(index);
        return route.fulfill({json:{url:"http://127.0.0.1:8765/fixture.mp4?episode="+index,
          name:episodes[index].name,lineName:"Owned ending line"}});
      }
      default: return route.fulfill({status:404});
    }
  });
  await page.goto("/");
  await page.getByRole("button",{name:/影视目录/}).click();
  await page.getByRole("button",{name:"加载订阅"}).click();
  await page.getByRole("button",{name:"Owned ending site"}).click();
  await page.getByRole("button",{name:item.name,exact:true}).click();
  await page.getByRole("button",{name:episodes[0].name,exact:true}).click();
  const video = page.getByLabel("视频播放器");
  const mark = page.getByRole("button",{name:"标记此处为片尾开始",exact:true});
  await expect.poll(() => video.evaluate(node => Math.round((node as HTMLVideoElement).duration))).toBe(90);
  await seek(video,75);
  await expect(mark).toBeEnabled();
  await mark.click();
  const auto = page.getByRole("checkbox",{name:"自动跳过本剧片尾",exact:true});
  await expect(auto).not.toBeChecked();
  await auto.check();

  await video.evaluate(node => {
    document.body.dataset.ownedEnded = "0";
    node.addEventListener("ended", event => {
      if (!event.isTrusted) return;
      const player = node as HTMLVideoElement;
      document.body.dataset.ownedEnded = String(Number(document.body.dataset.ownedEnded)+1);
      document.body.dataset.ownedEofState = JSON.stringify({
        ended:player.ended, time:player.currentTime, duration:player.duration,
        episode:new URL(player.currentSrc).searchParams.get("episode")
      });
    });
  });
  // Scrub into the credits: playback must advance there without ending.
  await seek(video,77);
  await play(video);
  await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).currentTime),{timeout:4000}).toBeGreaterThan(77.5);
  expect(played).toEqual([0]);
  await expect(page.locator("body")).toHaveAttribute("data-owned-ended","0");

  // A native seek while playing leaves the media running. Avoid a second
  // programmatic play() promise, which can stall in headless WebKit on resume.
  await seek(video,72,true);
  await expect.poll(() => video.evaluate(node => {
    const player = node as HTMLVideoElement;
    return {paused:player.paused, seeking:player.seeking, error:player.error?.code ?? null};
  }),{timeout:4000}).toEqual({paused:false,seeking:false,error:null});
  // Real media time crosses the mark well before the fixture's natural EOF.
  await expect(page.locator("body")).toHaveAttribute("data-owned-ended","1",{timeout:8000});
  const eofState = await page.locator("body").getAttribute("data-owned-eof-state");
  await expect.poll(() => [...played], {message:`Next request after browser EOF: ${eofState}`}).toEqual([0,1]);
  await expect(page.locator(".player-header")).toContainText(episodes[1].name);
  await expect(page.getByRole("button",{name:episodes[1].name,exact:true})).toHaveAttribute("aria-pressed","true");
  expect(played).toEqual([0,1]);
});

for (const hlsEpisode of [false, true]) test(
  `starts the next ${hlsEpisode ? "HLS VOD" : "direct"} episode at its opted-in opening without overriding restart`, async ({page}) => {
  const series = {id:"opening-series",name:"Owned opening series"};
  const episodes = [{name:"Opening episode one",playable:true},{name:"Opening episode two",playable:true}];
  const played: number[] = [];
  await page.route("**/api/v1/subscriptions/*", async route => {
    const request = route.request();
    switch (new URL(request.url()).pathname.split("/").pop()) {
      case "load": return route.fulfill({json:{content:'{"sites":[]}',sites:[
        {key:"own",name:"Owned opening site",type:4,support:"http-spider"}
      ],depots:[],warnings:[],liveCount:0}});
      case "home": return route.fulfill({json:{categories:[],items:[series],page:1,hasMore:false}});
      case "detail": return route.fulfill({json:{item:series,lines:[{name:"Owned opening line",episodes}]}});
      case "play": {
        const index: number = request.postDataJSON().episodeIndex;
        played.push(index);
        const fixture = hlsEpisode && index === 1 ? "owned-manifest" : "fixture.mp4";
        return route.fulfill({json:{url:`http://127.0.0.1:8765/${fixture}?opening-episode=${index}`,
          hlsHint: fixture === "owned-manifest",name:episodes[index].name,lineName:"Owned opening line"}});
      }
      default: return route.fulfill({status:404});
    }
  });
  await page.goto("/");
  await page.getByRole("button",{name:/影视目录/}).click();
  await page.getByRole("button",{name:"加载订阅"}).click();
  await page.getByRole("button",{name:"Owned opening site"}).click();
  await page.getByRole("button",{name:series.name,exact:true}).click();
  await page.getByRole("button",{name:episodes[0].name,exact:true}).click();
  const video = page.getByLabel("视频播放器");
  const current = () => video.evaluate(node => (node as HTMLVideoElement).currentTime);
  await expect.poll(() => video.evaluate(node => Math.round((node as HTMLVideoElement).duration))).toBe(90);
  expect(await current()).toBeLessThan(2);
  await seek(video,16);
  await page.getByRole("button",{name:"标记此处为片头结束",exact:true}).click();
  const auto = page.getByRole("checkbox",{name:"自动跳过本剧片头（直接点播）",exact:true});
  await expect(auto).not.toBeChecked();
  await auto.check();

  await page.getByRole("button",{name:episodes[1].name,exact:true}).click();
  await expect(page.locator(".player-header")).toContainText(episodes[1].name);
  await expect.poll(() => video.evaluate((node, hls) => {
    const player = node as HTMLVideoElement;
    const ownsSource = hls ? player.currentSrc.startsWith("blob:") : player.currentSrc.endsWith("?opening-episode=1");
    return ownsSource && !player.seeking ? Math.round(player.currentTime) : -1;
  }, hlsEpisode)).toBe(16);
  if (hlsEpisode) {
    await expect(page.getByRole("checkbox",{name:"自动跳过本剧片头（HLS 点播）",exact:true})).toBeChecked();
    await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).currentSrc.startsWith("blob:"))).toBe(true);
  }
  const previousSource = await video.evaluate(node => (node as HTMLVideoElement).currentSrc);
  await page.getByRole("button",{name:"从头重播当前集",exact:true}).click();
  await expect.poll(() => [...played]).toEqual([0,1,1]);
  await expect.poll(() => video.evaluate((node, oldURL) => {
    const player = node as HTMLVideoElement;
    return player.readyState >= 1 && (!oldURL || (player.currentSrc.startsWith("blob:") && player.currentSrc !== oldURL))
      ? player.currentTime : 99;
  }, hlsEpisode ? previousSource : null)).toBeLessThan(8);
});
