import { expect, test } from "@playwright/test";

test.use({serviceWorkers:"block"});

for (const delayedDuration of [false, true]) {
  test(`selects an exact subscription quality and preserves position (${delayedDuration ? "late duration" : "duration at metadata"})`, async ({page}) => {
    const received: unknown[] = [];
    const media = "http://127.0.0.1:8765/fixture.mp4";
    const choices = [{index:0,name:"SD"},{index:1,name:"HD"},{index:2,name:"Unavailable"}];
    await page.route("**/api/v1/subscriptions/*", async route => {
      const request = route.request();
      switch (new URL(request.url()).pathname.split("/").pop()) {
        case "load":
          return route.fulfill({json:{content:'{"sites":[]}',sites:[
            {key:"own",name:"Owned quality site",type:4,support:"http-spider"}
          ],depots:[],warnings:[],liveCount:0}});
        case "home":
          return route.fulfill({json:{categories:[],items:[{id:"movie",name:"Owned quality movie"}],page:1,hasMore:false}});
        case "detail":
          return route.fulfill({json:{item:{id:"movie",name:"Owned quality movie"},lines:[{name:"Owned line",episodes:[{name:"Owned episode",playable:true}]}]}});
        case "play": {
          const body = request.postDataJSON();
          received.push(body);
          const index = body.quality?.index ?? 0;
          if (index === 2) return route.fulfill({status:422,json:{message:"Quality unavailable"}});
          return route.fulfill({json:{name:"Owned episode",lineName:"Owned line",url:media+"?quality="+index,
            selectedQualityIndex:index,qualities:choices}});
        }
        default:
          return route.fulfill({status:404});
      }
    });
    await page.goto("/");
    await page.getByRole("button",{name:/影视目录/}).click();
    await page.getByRole("button",{name:"加载订阅"}).click();
    await page.getByRole("button",{name:"Owned quality site"}).click();
    await page.getByRole("button",{name:"Owned quality movie"}).click();
    await page.getByRole("button",{name:"Owned episode"}).click();
    const picker = page.getByLabel("站点清晰度");
    const video = page.locator("video");
    await expect(picker).toHaveValue("0");
    await expect.poll(() => video.evaluate(element => (element as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(1);
    const expectedTime = await video.evaluate(element => {
      const media = element as HTMLVideoElement;
      media.pause();
      media.currentTime = media.duration / 2;
      return media.currentTime;
    });
    expect(expectedTime).toBeGreaterThan(0);
    if (delayedDuration) await video.evaluate(element => {
      const target = element as HTMLVideoElement;
      const nativeDuration = Object.getOwnPropertyDescriptor(HTMLMediaElement.prototype, "duration")?.get;
      if (!nativeDuration) throw new Error("Media duration getter missing");
      Object.defineProperty(target, "duration", {configurable:true,
        get: () => target.currentSrc.endsWith("?quality=1") ? Infinity : nativeDuration.call(target)});
    });
    await picker.selectOption("1");
    await expect(picker).toHaveValue("1");
    await expect.poll(() => video.evaluate(element => (element as HTMLVideoElement).currentSrc)).toBe(media+"?quality=1");
    if (delayedDuration) {
      await expect.poll(() => video.evaluate(element => (element as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(1);
      expect(await video.evaluate(element => (element as HTMLVideoElement).currentTime)).toBeLessThan(0.1);
      await video.evaluate(element => {
        Reflect.deleteProperty(element, "duration");
        element.dispatchEvent(new Event("durationchange"));
      });
    }
    await expect.poll(() => video.evaluate((element, target) => Math.abs((element as HTMLVideoElement).currentTime - target), expectedTime)).toBeLessThan(0.1);
    expect(await video.evaluate(element => (element as HTMLVideoElement).paused)).toBe(true);
    if (delayedDuration) {
      const laterPosition = expectedTime / 2;
      await video.evaluate((element, position) => {
        (element as HTMLVideoElement).currentTime = position;
        element.dispatchEvent(new Event("durationchange"));
      }, laterPosition);
      await expect.poll(() => video.evaluate((element, target) => Math.abs((element as HTMLVideoElement).currentTime - target), laterPosition)).toBeLessThan(0.1);
    }
    expect(received[1]).toMatchObject({siteKey:"own",vodId:"movie",lineIndex:0,episodeIndex:0,quality:{index:1,name:"HD"}});
    await picker.selectOption("2");
    await expect(picker).toBeEnabled();
    await expect(picker).toHaveValue("1");
    expect(received[2]).toMatchObject({quality:{index:2,name:"Unavailable"}});
    expect(await video.evaluate(element => (element as HTMLVideoElement).currentSrc)).toBe(media+"?quality=1");
  });
}
