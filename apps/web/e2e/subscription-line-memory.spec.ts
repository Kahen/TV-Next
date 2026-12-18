import { expect, test } from "@playwright/test";

test.use({serviceWorkers:"block"});
test("offers the previous episode after a reload and reordering of lines and episodes", async ({page}) => {
  const item = {id:"owned-show",name:"Owned route series"};
  const primary = {name:"Primary route",episodes:[{name:"Primary episode",playable:true}]};
  const spare = {name:"Spare route",episodes:[{name:"Spare episode",playable:true}]};
  const remembered = {name:"Remembered route",episodes:[{name:"Remembered episode",playable:true}]};
  let order = [primary,spare,remembered];
  let playbackRequests = 0;
  await page.route("**/api/v1/subscriptions/*", async route => {
    switch (new URL(route.request().url()).pathname.split("/").pop()) {
      case "load": return route.fulfill({json:{content:'{"sites":[]}',sites:[
        {key:"own",name:"Owned route site",type:4,support:"http-spider"}
      ],depots:[],warnings:[],liveCount:0}});
      case "home": return route.fulfill({json:{categories:[],items:[item],page:1,hasMore:false}});
      case "detail": return route.fulfill({json:{item,lines:order}});
      case "play":
        playbackRequests += 1;
        expect(route.request().postDataJSON()).toMatchObject(playbackRequests === 1 ? {lineIndex:2,episodeIndex:0} : {lineIndex:1,episodeIndex:1});
        return route.fulfill({json:{url:"http://127.0.0.1:8765/fixture.mp4",name:"Remembered episode",lineName:remembered.name}});
      default: return route.fulfill({status:404});
    }
  });
  async function openTitle() {
    await page.getByRole("button",{name:/影视目录/}).click();
    await page.getByRole("button",{name:"加载订阅"}).click();
    await page.getByRole("button",{name:"Owned route site"}).click();
    await page.getByRole("button",{name:item.name,exact:true}).click();
  }
  await page.goto("/");
  await openTitle();
  await page.getByRole("button",{name:remembered.name,exact:true}).click();
  await page.getByRole("button",{name:"Remembered episode",exact:true}).click();
  // The player header also contains a format badge, so assert the title within it.
  await expect(page.locator(".player-header")).toContainText(`${item.name} · Remembered episode`);
  await expect(page.getByRole("button",{name:"Remembered episode",exact:true})).toHaveAttribute("aria-pressed","true");
  order = [primary,{...remembered,episodes:[{name:"New first episode",playable:true},...remembered.episodes]},spare];
  await page.reload();
  await openTitle();
  await expect(page.getByRole("button",{name:remembered.name,exact:true})).toHaveAttribute("aria-pressed","true");
  await expect(page.getByRole("button",{name:"Remembered episode",exact:true})).toBeVisible();
  const resume = page.getByRole("button",{name:"打开上次选集：Remembered episode",exact:true});
  await expect(resume).toBeVisible();
  expect(playbackRequests).toBe(1);
  await resume.click();
  await expect(page.getByRole("button",{name:"Remembered episode",exact:true})).toHaveAttribute("aria-pressed","true");
  await expect(resume).toHaveCount(0);
  expect(playbackRequests).toBe(2);
});
