import { expect, test } from "@playwright/test";

test.use({serviceWorkers:"block"});

test("filters cross-site results locally and opens the chosen source", async ({page}) => {
  const searched: string[] = [];
  const opened: string[] = [];
  await page.route("**/api/v1/subscriptions/*", async route => {
    const operation = new URL(route.request().url()).pathname.split("/").pop();
    if (operation === "load") return route.fulfill({json:{
      content:'{"sites":[]}',sites:["a","b"].map(key => ({
        key,name:"Owned Mirror",type:4,support:"http-spider",searchable:true,hidden:false
      })),depots:[],warnings:[],liveCount:0
    }});
    const {siteKey} = route.request().postDataJSON();
    if (operation === "search") {
      searched.push(siteKey);
      return route.fulfill({json:{items:[{id:"same",name:siteKey === "a" ? "Film One" : "Film Two"}],hasMore:false}});
    }
    if (operation === "detail") {
      opened.push(siteKey);
      return route.fulfill({json:{item:{id:"same",name:"Owned B detail"},lines:[]}});
    }
    return route.fulfill({status:404});
  });
  await page.goto("/");
  await page.getByRole("button",{name:/影视目录/}).click();
  await page.getByLabel("订阅配置").fill('{"sites":[]}');
  await page.getByRole("button",{name:"加载订阅"}).click();
  await page.getByLabel("搜索订阅站点").fill("film");
  await page.getByRole("button",{name:"跨站搜索"}).click();
  await expect(page.getByText("显示 2 / 2 条。")).toBeVisible();
  await page.getByLabel("结果站点").selectOption("b");
  await expect(page.getByText("Film One",{exact:true})).toHaveCount(0);
  const filter = page.getByLabel("筛选已加载的跨站结果");
  await filter.fill("absent");
  await expect(page.getByText(/没有符合当前筛选/)).toBeVisible();
  await filter.fill("TWO");
  await page.getByRole("button",{name:/Film Two/}).click();
  await expect(page.getByRole("heading",{name:"Owned B detail"})).toBeVisible();
  expect(searched.sort()).toEqual(["a","b"]);
  expect(opened).toEqual(["b"]);
});
