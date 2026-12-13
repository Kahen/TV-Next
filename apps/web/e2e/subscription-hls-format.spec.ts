import { expect, test } from "@playwright/test";

test.use({serviceWorkers: "block"});

for (const privateHeaders of [false, true]) {
  test(privateHeaders ? "requires relay for a newly recognized private extensionless HLS source"
    : "plays a provider-declared HLS manifest without a file extension or MIME", async ({page}) => {
    const media = "http://127.0.0.1:8765/owned-manifest";
    const requested: string[] = [];
    page.on("request", request => {
      if (request.url().startsWith("http://127.0.0.1:8765/")) requested.push(request.url());
    });
    await page.route("**/api/v1/subscriptions/*", async route => {
      switch (new URL(route.request().url()).pathname.split("/").pop()) {
        case "load":
          return route.fulfill({json: {content: '{"sites":[]}', sites: [
            {key:"own", name:"Owned HLS site", type:4, support:"http-spider"}
          ], depots: [], warnings: [], liveCount:0}});
        case "home":
          return route.fulfill({json: {categories:[], items:[{id:"movie",name:"Owned HLS movie"}], page:1, hasMore:false}});
        case "detail":
          return route.fulfill({json: {item:{id:"movie",name:"Owned HLS movie"}, lines:[
            {name:"Owned line",episodes:[{name:"Owned episode",playable:true}]}
          ]}});
        case "play":
          return route.fulfill({json: {name:"Owned episode",lineName:"Owned line",url:media,hlsHint:true,
            headers:privateHeaders ? {"X-Owned-Fixture":"not-forwarded"} : undefined}});
        default:
          return route.fulfill({status:404});
      }
    });
    await page.goto("/");
    await page.getByRole("button",{name:/影视目录/}).click();
    await page.getByRole("button",{name:"加载订阅"}).click();
    await page.getByRole("button",{name:"Owned HLS site"}).click();
    await page.getByRole("button",{name:"Owned HLS movie"}).click();
    await page.getByRole("button",{name:"Owned episode"}).click();
    if (privateHeaders) {
      await expect(page.getByText("此来源要求额外请求头；请先登录家庭服务器，启用当前浏览器的媒体中转适配。")).toBeVisible();
      expect(requested).toEqual([]);
    } else {
      const video = page.locator("video");
      await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(2);
      expect(requested).toContain(media);
      expect(requested.some(url => /\/segment-\d+\.ts$/.test(url))).toBe(true);
      // Episode selection scrolls past the player; WebKit may hold invisible muted media.
      await video.scrollIntoViewIfNeeded();
      await video.evaluate(async node => { const v = node as HTMLVideoElement; v.muted = true; await v.play(); });
      await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).currentTime)).toBeGreaterThan(0.25);
    }
  });
}
