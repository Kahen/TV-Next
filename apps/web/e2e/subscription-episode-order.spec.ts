import { expect, test } from "@playwright/test";

test.use({serviceWorkers:"block"});

test("remembers episode-order switches for the same title after reload", async ({page}) => {
  const items = [{id:"first",name:"Owned first series"},{id:"second",name:"Owned second series"}];
  await page.route("**/api/v1/subscriptions/*", async route => {
    switch (new URL(route.request().url()).pathname.split("/").pop()) {
      case "load":
        return route.fulfill({json:{content:'{"sites":[]}',sites:[
          {key:"own",name:"Owned order site",type:4,support:"http-spider"}
        ],depots:[],warnings:[],liveCount:0}});
      case "home":
        return route.fulfill({json:{categories:[],items,page:1,hasMore:false}});
      case "detail":
        return route.fulfill({json:{item:items.find(item => item.id === route.request().postDataJSON().vodId),
          lines:[{name:"Owned line",episodes:[{name:"Fixture Episode 1",playable:true},{name:"Fixture Episode 2",playable:true}]}]}});
      default:
        return route.fulfill({status:404});
    }
  });
  async function openCatalog() {
    await page.getByRole("button",{name:/影视目录/}).click();
    await page.getByRole("button",{name:"加载订阅"}).click();
    await page.getByRole("button",{name:"Owned order site"}).click();
  }
  const list = page.getByRole("checkbox",{name:"倒序显示剧集",exact:true});
  const playback = page.getByRole("checkbox",{name:"按倒序播放剧集",exact:true});
  const episodeButtons = page.getByRole("button",{name:/^Fixture Episode [12]$/});
  await page.goto("/");
  await openCatalog();
  await page.getByRole("button",{name:items[0].name,exact:true}).click();
  await list.check();
  await playback.check();
  await expect(episodeButtons).toHaveText(["Fixture Episode 2","Fixture Episode 1"]);

  await page.getByRole("button",{name:items[1].name,exact:true}).click();
  await expect(list).not.toBeChecked();
  await expect(playback).not.toBeChecked();

  await page.reload();
  await openCatalog();
  await page.getByRole("button",{name:items[0].name,exact:true}).click();
  await expect(list).toBeChecked();
  await expect(playback).toBeChecked();
  await expect(episodeButtons).toHaveText(["Fixture Episode 2","Fixture Episode 1"]);
  await list.uncheck();
  await expect(episodeButtons).toHaveText(["Fixture Episode 1","Fixture Episode 2"]);
  await expect(playback).toBeChecked();
});
