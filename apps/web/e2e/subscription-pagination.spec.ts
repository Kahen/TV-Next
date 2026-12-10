import { expect, test } from "@playwright/test";

test.use({serviceWorkers:"block"});

test("Enter jumps to a subscription search page with the submitted keyword", async ({page}) => {
  const searches: Array<{siteKey:string; query:string; page:number}> = [];
  await page.route("**/api/v1/subscriptions/*", async route => {
    switch (new URL(route.request().url()).pathname.split("/").pop()) {
      case "load":
        return route.fulfill({json:{content:'{"sites":[]}',sites:[
          {key:"owned",name:"Owned pagination site",type:4,support:"http-spider"}
        ],depots:[],warnings:[],liveCount:0}});
      case "home":
        return route.fulfill({json:{categories:[],items:[],page:1,hasMore:false}});
      case "search": {
        const request = route.request().postDataJSON();
        searches.push({siteKey:request.siteKey,query:request.query,page:request.page});
        return route.fulfill({json:{categories:[],items:[{id:"result",name:`Owned result ${request.page}`}],page:request.page,hasMore:true}});
      }
      default:
        return route.fulfill({status:404});
    }
  });
  await page.goto("/");
  await page.getByRole("button",{name:/影视目录/}).click();
  await page.getByLabel("订阅配置").fill('{"sites":[]}');
  await page.getByRole("button",{name:"加载订阅"}).click();
  await page.getByRole("button",{name:"Owned pagination site"}).click();
  const searchBox = page.getByLabel("搜索订阅站点");
  await searchBox.fill("original");
  await page.getByRole("button",{name:"当前站点搜索"}).click();
  await expect(page.getByRole("button",{name:"Owned result 1"})).toBeVisible();
  await searchBox.fill("unsubmitted draft");
  const jump = page.getByLabel("跳转页码");
  await jump.fill("42");
  await jump.press("Enter");
  await expect(page.getByRole("button",{name:"Owned result 42"})).toBeVisible();
  await expect(jump).toHaveValue("42");
  await expect(searchBox).toHaveValue("unsubmitted draft");
  expect(searches).toEqual([
    {siteKey:"owned",query:"original",page:1},
    {siteKey:"owned",query:"original",page:42}
  ]);
});
