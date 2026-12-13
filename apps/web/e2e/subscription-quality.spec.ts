import { expect, test } from "@playwright/test";

test.use({serviceWorkers:"block"});

for (const mode of ["duration at metadata", "late duration", "relay re-login"] as const) {
  test(`selects an exact subscription quality and preserves position (${mode})`, async ({page}) => {
    const delayedDuration = mode === "late duration";
    const relay = mode === "relay re-login";
    const received: unknown[] = [];
    const media = "http://127.0.0.1:8765/fixture.mp4";
    const choices = [{index:0,name:"SD"},{index:1,name:"HD"},{index:2,name:"Unavailable"}];
    const sdRelay = "/api/v1/home/media/" + "s".repeat(43) + "/0";
    const hdRelay = "/api/v1/home/media/" + "h".repeat(43) + "/0";
    const newRelay = "/api/v1/home/media/" + "n".repeat(43) + "/0";
    if (relay) {
      const first = {token:"a".repeat(43),user:{id:"owner",username:"test user"},
        device:{id:"first",name:"Browser",createdAt:1,expiresAt:Date.now()+600000,current:true}};
      const second = {...first, token:"b".repeat(43), device:{...first.device,id:"second"}};
      await page.addInitScript(session => sessionStorage.setItem("tv-next-home-session-v1", JSON.stringify(session)), first);
      await page.route("**/api/v1/home/**", async route => {
        const request = route.request();
        const path = new URL(request.url()).pathname;
        if (path.endsWith("/auth/login")) return route.fulfill({json:second});
        if (path.endsWith("/media/sessions")) {
          const headers = request.headers();
          const body = request.postDataJSON();
          expect(body.headers).toEqual({"X-Playback-Fixture":"owned"});
          const ticket = headers.authorization === "Bearer "+second.token ? newRelay : body.url.endsWith("?quality=1") ? hdRelay : sdRelay;
          return route.fulfill({json:{path:ticket}});
        }
        if ([sdRelay,hdRelay,newRelay].includes(path)) {
          const response = await route.fetch({url:media});
          return route.fulfill({response});
        }
        return route.fulfill({json:{}});
      });
    }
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
            selectedQualityIndex:index,qualities:choices,
            headers:relay ? {"X-Playback-Fixture":"owned"} : undefined}});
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
    const hdSource = relay ? new URL(hdRelay, page.url()).href : media+"?quality=1";
    await expect.poll(() => video.evaluate(element => (element as HTMLVideoElement).currentSrc)).toBe(hdSource);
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
    expect(await video.evaluate(element => (element as HTMLVideoElement).currentSrc)).toBe(hdSource);
    if (relay) {
      await page.getByRole("button",{name:/家庭服务器/}).click();
      await page.getByRole("button",{name:"退出本页"}).click();
      await expect(page.getByText("此来源要求额外请求头；请先登录家庭服务器，启用当前浏览器的媒体中转适配。")).toBeVisible();
      await page.getByLabel("账号").fill("owned-local-user");
      await page.getByLabel("密码").fill("fixture-only-password");
      await page.getByRole("button",{name:"登录",exact:true}).click();
      await expect.poll(() => video.evaluate(element => (element as HTMLVideoElement).currentSrc)).toBe(new URL(newRelay,page.url()).href);
      await expect.poll(() => video.evaluate((element, target) => Math.abs((element as HTMLVideoElement).currentTime - target), expectedTime)).toBeLessThan(0.1);
    }
  });
}
