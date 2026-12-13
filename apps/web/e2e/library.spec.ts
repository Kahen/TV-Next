import { test,expect } from "@playwright/test";
import type { Page } from "@playwright/test";

const media="http://127.0.0.1:8765/fixture.mp4";
const hls="http://127.0.0.1:8765/fixture.m3u8";
const key="tv-next-library-v1";
async function importPlaylist(page:Page){
  await page.getByRole("textbox",{name:"播放列表内容"}).fill(`#EXTM3U\n#EXTINF:-1 group-title="Fixture",Fixture MP4\n${media}\n#EXTINF:-1 group-title="Fixture",Fixture HLS\n${hls}`);
  const response=page.waitForResponse(r=>r.url().endsWith("/api/v1/playlists/parse")&&r.request().method()==="POST");
  await page.getByRole("button",{name:"导入频道",exact:true}).click();expect((await response).status()).toBe(200);
  await expect(page.locator("button.channel").filter({hasText:"Fixture MP4"})).toBeVisible();
}
async function select(page:Page,name:string){
  await page.locator("button.channel").filter({hasText:name}).first().click();
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(2);
  await page.locator("video").scrollIntoViewIfNeeded();
}
test.beforeEach(async({page})=>{await page.goto("/");});

test("imports and reopens a declared HLS channel with an extensionless URL", async ({page}) => {
  const manifest = "http://127.0.0.1:8765/owned-manifest";
  const requested: string[] = [];
  page.on("request", request => requested.push(request.url()));
  await page.getByRole("textbox", {name: "播放列表内容"}).fill(
    `#EXTM3U\n#EXTINF:-1,Owned HLS Live\n#KODIPROP:inputstream.adaptive.manifest_type=hls\n${manifest}`
  );
  await page.getByRole("button", {name: "导入频道", exact: true}).click();
  await expect(page.locator("button.channel").filter({hasText:"Owned HLS Live"})).toBeVisible();
  await page.reload();
  await select(page,"Owned HLS Live");
  const video = page.locator("video");
  await video.evaluate(async node => { const element = node as HTMLVideoElement; element.muted = true; await element.play(); });
  await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).currentTime)).toBeGreaterThan(0.25);
  expect(requested).toContain(manifest);
  expect(requested.some(url => /\/segment-\d+\.ts$/.test(url))).toBe(true);
});

test("imports a local TXT playlist and preserves groups and URL alternatives", async ({page}) => {
  await page.getByLabel("选择播放列表文件").setInputFiles({
    name: "owned.txt",
    mimeType: "text/plain",
    buffer: Buffer.from(`Fixture News,#genre#\nOwned TXT,${media}#${hls}\nOwned Other,#genre#\nOther TV,${media}?other`)
  });
  await expect(page.getByRole("textbox", {name: "播放列表内容"})).toHaveValue(/Fixture News/);
  await page.getByRole("button", {name: "导入频道", exact: true}).click();
  const rows = page.locator("button.channel");
  await expect(rows).toHaveCount(3);
  const search = page.getByRole("textbox", {name: "搜索频道"});
  await search.fill("Fixture News");
  await expect(rows).toHaveCount(2);
  await expect(rows.first()).toContainText("Owned TXT");
  await search.fill("Owned Other");
  await expect(rows).toHaveCount(1);
  await expect(rows.first()).toContainText("Other TV");
});

for (const [format, playlist] of [
  ["TXT", `News,#genre#\nOwned Live,${media}#${hls}\nOther,#genre#\nOwned Live,${media}?other`],
  ["M3U", `#EXTM3U\n#EXTINF:-1 group-title="News",Owned Live\n${media}\n${hls}\n#EXTINF:-1 group-title="Other",Owned Live\n${media}?other`]
]) {
  test(`switches an active ${format} channel line without crossing groups`, async ({page}) => {
    await page.getByRole("textbox", {name: "播放列表内容"}).fill(playlist);
    await page.getByRole("button", {name: "导入频道", exact: true}).click();
    const rows = page.locator("button.channel");
    await expect(rows).toHaveCount(3);
    await rows.first().click();
    const lines = page.getByLabel("直播线路");
    await expect(lines).toHaveValue("0");
    await expect(lines.locator("option")).toHaveCount(2);
    await lines.selectOption("1");
    await expect(lines).toHaveValue("1");
    await expect(rows.nth(1)).toHaveAttribute("aria-pressed", "true");
    await expect(page.locator(".player-header")).toContainText("Owned Live");
    await rows.nth(2).click();
    await expect(lines).toHaveCount(0);
  });
}

test("player channel buttons skip alternate lines and wrap within the group", async ({page}) => {
  await page.getByRole("textbox", {name: "播放列表内容"}).fill(
    `News,#genre#\nFirst,${media}#${hls}\nSecond,${media}?second\nOther,#genre#\nThird,${media}?third`
  );
  await page.getByRole("button", {name: "导入频道", exact: true}).click();
  const rows = page.locator("button.channel");
  await expect(rows).toHaveCount(4);
  await rows.first().click();
  const next = page.getByRole("button", {name: "下一频道", exact: true});
  const previous = page.getByRole("button", {name: "上一频道", exact: true});
  await next.click();
  await expect(page.locator(".player-header")).toContainText("Second");
  await next.click();
  await expect(page.locator(".player-header")).toContainText("First");
  await previous.click();
  await expect(page.locator(".player-header")).toContainText("Second");
  await rows.nth(3).click();
  await expect(next).toHaveCount(0);
});

test("cross-group channel stepping is opt-in, reversible, and persists locally", async ({page}) => {
  await page.getByRole("textbox", {name: "播放列表内容"}).fill(
    `News,#genre#\nNews One,${media}\nNews Two,${media}?two\nSports,#genre#\nSports One,${media}?sports`
  );
  await page.getByRole("button", {name: "导入频道", exact: true}).click();
  const rows = page.locator("button.channel");
  await expect(rows).toHaveCount(3);
  await rows.filter({hasText: "News Two"}).click();
  const across = page.getByRole("checkbox", {name: "跨分组切台"});
  const next = page.getByRole("button", {name: "下一频道", exact: true});
  const previous = page.getByRole("button", {name: "上一频道", exact: true});
  const header = page.locator(".player-header");
  await expect(across).not.toBeChecked();
  await across.check();
  await expect(header).toContainText("News Two");
  await next.click();
  await expect(header).toContainText("Sports One");
  await next.click();
  await expect(header).toContainText("News One");
  await previous.click();
  await expect(header).toContainText("Sports One");
  await page.reload();
  await rows.filter({hasText: "News Two"}).click();
  await expect(across).toBeChecked();
  await across.uncheck();
  await next.click();
  await expect(header).toContainText("News One");
});

test("number search tunes a unique channel without guessing a collision", async ({page}) => {
  await page.getByRole("textbox", {name: "播放列表内容"}).fill(
    `#EXTM3U\n#EXTINF:-1,Automatic One\n${media}\n#EXTINF:-1 tvg-chno="1",Declared One\n${hls}\n#EXTINF:-1 tvg-chno="007.2",Numbered\n${media}`
  );
  await page.getByRole("button", {name: "导入频道", exact: true}).click();
  const search = page.getByRole("textbox", {name: "搜索频道"});
  const channels = page.locator("button.channel");
  await expect(channels).toHaveCount(3);
  await search.fill("1");
  await expect(channels).toHaveCount(2);
  await expect(page.getByRole("button", {name: "播放此频道号"})).toHaveCount(0);
  await search.press("Enter");
  await expect(page.locator(".player-header")).not.toContainText(/Automatic One|Declared One/);
  await search.fill("007.2");
  await expect(channels).toHaveCount(1);
  await expect(channels.first()).toContainText("频道 007.2");
  await search.press("Enter");
  await expect(page.locator(".player-header")).toContainText("Numbered");
});

test("video fit switches without reloading playback and stays local after reload", async ({page}) => {
  await importPlaylist(page);
  await select(page, "Fixture MP4");
  const display = page.getByLabel("画面比例");
  const video = page.getByLabel("视频播放器");
  await expect(video).toHaveCSS("object-fit", "contain");
  const source = await video.evaluate(node => (node as HTMLVideoElement).currentSrc);
  await display.selectOption("cover");
  await expect(video).toHaveCSS("object-fit", "cover");
  await display.selectOption("fill");
  await expect(video).toHaveCSS("object-fit", "fill");
  expect(await video.evaluate(node => (node as HTMLVideoElement).currentSrc)).toBe(source);
  expect(await video.evaluate(node => (node as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(2);
  await page.reload();
  await select(page, "Fixture MP4");
  await expect(display).toHaveValue("fill");
  await expect(video).toHaveCSS("object-fit", "fill");
  await display.selectOption("contain");
  await expect(video).toHaveCSS("object-fit", "contain");
});

test.describe("provider skip controls", () => {
  test.use({serviceWorkers: "block"});

  test("subscription source markers seek only on click and do not survive a same-URL episode change", async ({page}) => {
    const item = {id: "fixture", name: "Owned skip movie"};
    await page.route("**/api/v1/subscriptions/*", async route => {
      const operation = new URL(route.request().url()).pathname.split("/").pop();
      switch (operation) {
        case "load":
          await route.fulfill({json: {
            content: '{"sites":[]}', sites: [{key: "skip", name: "Owned skip site", type: 4, support: "http-spider"}],
            depots: [], warnings: [], liveCount: 0
          }});
          break;
        case "home":
          await route.fulfill({json: {categories: [], items: [item], total: 1, page: 1, hasMore: false}});
          break;
        case "detail":
          await route.fulfill({json: {item, lines: [{name: "Owned", episodes: [
            {name: "Marked episode", playable: true}, {name: "Unmarked episode", playable: true}
          ]}]}});
          break;
        case "play": {
          const first = route.request().postDataJSON().episodeIndex === 0;
          await route.fulfill({json: {
            url: media, name: first ? "Marked episode" : "Unmarked episode", lineName: "Owned",
            skipSegments: first ? [{type: "opening", startMs: 0, endMs: 15250}] : []
          }});
          break;
        }
        default:
          await route.fulfill({status: 404});
      }
    });
    await page.getByRole("button", {name: /影视目录/}).click();
    await page.getByLabel("订阅配置").fill('{"sites":[]}');
    await page.getByRole("button", {name: "加载订阅"}).click();
    await page.getByRole("button", {name: "Owned skip site"}).click();
    await page.getByRole("button", {name: "Owned skip movie"}).click();
    await page.getByRole("button", {name: "Marked episode", exact: true}).click();

    const video = page.locator("video");
    const skip = page.getByRole("button", {name: "跳过来源片头"});
    await expect(skip).toBeEnabled();
    expect(await video.evaluate(node => (node as HTMLVideoElement).currentTime)).toBe(0);
    await skip.click();
    await expect.poll(() => video.evaluate(node => {
      const player = node as HTMLVideoElement;
      return player.seeking ? 0 : player.currentTime;
    })).toBeCloseTo(15.25, 1);
    expect(await page.evaluate(key => localStorage.getItem(key), key)).not.toContain("skipSegments");

    await page.getByRole("button", {name: "Unmarked episode", exact: true}).click();
    await expect(page.locator(".player-header")).toContainText("Unmarked episode");
    await expect(video).toHaveCount(1);
    await expect(page.getByText("来源片段标记：1 个")).toHaveCount(0);
    await expect.poll(() => video.evaluate(node => (node as HTMLVideoElement).currentSrc)).toBe(media);
  });
});

test.describe("live replay controls",()=>{
  // Keep synthetic route fixtures independent of service-worker request ownership in WebKit.
  // The separate production PWA test below still exercises real service workers.
  test.use({serviceWorkers:"block"});
test("explicit live replay uses a capability while keeping original library identity and preserves playback on resolution errors",async({page})=>{
  const token="r".repeat(43),ticket="c".repeat(43),path="/api/v1/home/media/"+ticket+"/0";
  const now=Date.now();let fail=false;const requested:number[]=[];
  await page.evaluate(({token})=>sessionStorage.setItem("tv-next-home-session-v1",JSON.stringify({token,user:{id:"replay-owner",username:"Replay"},device:{id:"d",name:"Web",createdAt:0,expiresAt:Date.now()+3600000,current:true}})),{token});
  await page.reload();
  await page.route("**/api/v1/playlists/parse",async route=>{
    const response=await route.fetch();const value=await response.json();
    value.channels=value.channels.map((c:Record<string,unknown>)=>({...c,timeshift:{url:"https://example.org/seek?time={time}",start:now-3600000,window:3600000}}));
    await route.fulfill({response,json:value});
  });
  await page.route("**/api/v1/subscriptions/replay",async route=>{
    expect(route.request().headers()["authorization"]).toBe("Bearer "+token);
    requested.push(route.request().postDataJSON().time);
    await route.fulfill({status:fail?422:200,json:fail?{error:"Fixture replay unavailable"}:{path,expiresAt:Date.now()+3600000,hls:false,time:requested.at(-1)}});
  });
  await page.route("**"+path,async route=>{const response=await route.fetch({url:media});await route.fulfill({response});});
  await page.route("**/api/v1/home/media/*/close",route=>route.fulfill({json:{closed:true}}));
  await importPlaylist(page);await select(page,"Fixture MP4");
  await page.getByRole("button",{name:"回到直播",exact:true}).click();
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentSrc)).toContain(path);
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(2);
  expect(requested[0]).toBe(0);
  const value=await page.evaluate(key=>localStorage.getItem(key)||"",key);
  expect(value).not.toContain(ticket);expect(value).not.toContain("seek?time");
  expect(JSON.parse(value).recent[0].channel.url).toBe(media);
  const before=await page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentSrc);
  fail=true;await page.getByRole("button",{name:"回到直播",exact:true}).click();
  await expect(page.getByRole("alert").filter({hasText:"Fixture replay unavailable"})).toBeVisible();
  expect(await page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentSrc)).toBe(before);
});

});

test("real REST import, decoded MP4, favorites and original-URL resume survive reload",async({page})=>{
  await importPlaylist(page);await select(page,"Fixture MP4");
  await page.locator("video").evaluate(async node=>{const v=node as HTMLVideoElement;v.muted=true;await v.play();});
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentTime),{timeout:10000}).toBeGreaterThan(0.2);
  await page.getByRole("button",{name:"☆ 收藏此频道",exact:true}).click();
  await page.locator("video").evaluate(async node=>{const v=node as HTMLVideoElement;v.pause();v.currentTime=20;await new Promise<void>(resolve=>v.addEventListener("seeked",()=>resolve(),{once:true}));v.dispatchEvent(new Event("pause"));});
  await expect.poll(()=>page.evaluate(({key,media})=>JSON.parse(localStorage.getItem(key)||"{}").positions?.[media]||0,{key,media})).toBeGreaterThanOrEqual(19);
  await page.reload();await page.getByRole("button",{name:/我的收藏/}).click();await select(page,"Fixture MP4");
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentTime)).toBeGreaterThanOrEqual(19);
  const stored=await page.evaluate(key=>JSON.parse(localStorage.getItem(key)||"{}"),key);
  expect(stored.favorites).toContain(media);expect(stored.recent[0].channel.url).toBe(media);
  await page.getByLabel("播放速度").selectOption("1.5");expect(await page.locator("video").evaluate(v=>(v as HTMLVideoElement).playbackRate)).toBe(1.5);
});

test("HLS demux/decoding uses local synthetic segments and preserves the selection",async({page})=>{
  await importPlaylist(page);await select(page,"Fixture HLS");
  await page.locator("video").evaluate(async node=>{const v=node as HTMLVideoElement;v.muted=true;await v.play();});
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentTime),{timeout:10000}).toBeGreaterThan(0.2);
  await expect(page.locator(".player-header")).toContainText("Fixture HLS");
  expect(await page.locator("video").evaluate(v=>(v as HTMLVideoElement).videoWidth)).toBe(160);
});

test("invalid imports and inaccessible media report errors without erasing saved channels",async({page})=>{
  await importPlaylist(page);
  await page.getByRole("textbox",{name:"播放列表内容"}).fill("#EXTM3U\n#EXTINF:-1,Unsupported\nfile:///private/video.mp4");
  await page.getByRole("button",{name:"导入频道",exact:true}).click();
  await expect(page.getByRole("alert")).toContainText("未找到");
  await expect(page.locator("button.channel").filter({hasText:"Fixture MP4"})).toBeVisible();
  await page.getByLabel("快速播放",{exact:true}).fill("http://127.0.0.1:8765/missing.mp4");
  await page.getByRole("button",{name:"播放 URL →",exact:true}).click();
  await expect(page.locator(".player-error")).toContainText("播放失败");
  await page.reload();expect(await page.locator("button.channel").filter({hasText:"Fixture MP4"}).count()).toBe(1);
});

test("local media, subtitle import and keyboard navigation work without storing a local file URL",async({page})=>{
  await page.setViewportSize({width:390,height:844});
  await page.getByLabel("快速播放",{exact:true}).focus();await page.keyboard.press("Tab");await expect(page.getByRole("button",{name:"播放 URL →",exact:true})).toBeFocused();
  expect(await page.evaluate(()=>document.documentElement.scrollWidth<=window.innerWidth)).toBe(true);
  const fixture=await page.request.get(media);expect(fixture.ok()).toBeTruthy();
  await page.getByLabel("从本机播放视频 / 音频").setInputFiles({name:"owned.mp4",mimeType:"video/mp4",buffer:await fixture.body()});
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).readyState)).toBeGreaterThanOrEqual(2);
  await page.getByLabel("加载 SRT / VTT").setInputFiles({name:"owned.srt",mimeType:"text/plain",buffer:Buffer.from("1\n00:00:00,000 --> 00:00:10,000\nFixture subtitle\n")});
  await expect(page.getByRole("button",{name:"移除字幕",exact:true})).toBeVisible();
  await expect.poll(()=>page.locator("video track").count()).toBe(1);
  expect(await page.evaluate(key=>(localStorage.getItem(key)||"").includes("blob:"),key)).toBe(false);
  await page.reload();await expect(page.locator(".player-header")).toContainText("尚未选择媒体");
});


test("external ASS honors named and inline text styles in the browser cue", async ({page}) => {
  await importPlaylist(page);
  await select(page, "Fixture MP4");
  const source = [
    "[V4+ Styles]", "Format: Name,Bold,Italic,Underline", "Style: Owned,-1,-1,-1",
    "[Events]", "Format: Start,End,Style,Text",
    "Dialogue: 0:00:00.00,0:00:10.00,Owned,Owned caption{\\i0\\u0}<literal>{\\r}Restored"
  ].join("\n");
  await page.getByLabel("加载 SRT / VTT").setInputFiles({
    name:"owned.ass", mimeType:"text/plain", buffer:Buffer.from(source)
  });
  const track = page.locator("video track");
  await expect.poll(() => track.evaluate(node => {
    const cue = (node as HTMLTrackElement).track.cues?.[0] as VTTCue | undefined;
    if (!cue) return null;
    const fragment = cue.getCueAsHTML();
    return [
      ...Array.from(fragment.querySelectorAll("b > i > u"), node => node.textContent),
      fragment.querySelector("b:nth-child(2)")?.textContent
    ];
  })).toEqual(["Owned caption", "Restored", "<literal>"]);
});

test("external ASS alignment and coordinates set cue positions in a real browser", async ({page}) => {
  await page.getByLabel("快速播放", {exact: true}).fill(media);
  await page.getByRole("button", {name: "播放 URL →", exact: true}).click();
  const source = [
    "[Script Info]", "PlayResX: 640", "PlayResY: 360",
    "[V4+ Styles]", "Format: Name,Alignment", "Style: Owned,7",
    "[Events]", "Format: Start,End,Style,Text",
    "Dialogue: 0:00:00.00,0:00:02.00,Owned,Top left",
    "Dialogue: 0:00:02.00,0:00:04.00,Owned,{\\an6}Middle right",
    "Dialogue: 0:00:04.00,0:00:10.00,Owned,{\\an6\\pos(480,90)}Custom location",
  ].join("\n");
  await page.getByLabel("加载 SRT / VTT").setInputFiles({
    name: "aligned.ass", mimeType: "text/plain", buffer: Buffer.from(source)
  });
  await expect.poll(() => page.locator("video track").evaluate(node => {
    const cues = Array.from((node as HTMLTrackElement).track.cues ?? []) as VTTCue[];
    return cues.map(cue => [cue.getCueAsHTML().textContent, cue.snapToLines, cue.line, cue.position, cue.align]);
  })).toEqual([["Top left", false, 5, 5, "left"], ["Middle right", false, 50, 95, "right"],
    ["Custom location", false, 25, 75, "right"]]);
});

test("external TTML is loaded as literal text in the browser cue", async ({page}) => {
  await importPlaylist(page);
  await select(page, "Fixture MP4");
  const source = '<tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="0s" dur="9s">' +
    'Owned &lt;b&gt; text<br/><span>Second line</span></p></div></body></tt>';
  await page.getByLabel("加载 SRT / VTT").setInputFiles({
    name: "owned.dfxp", mimeType: "application/ttml+xml", buffer: Buffer.from(source)
  });
  await expect.poll(() => page.locator("video track").evaluate(node => {
    const cue = (node as HTMLTrackElement).track.cues?.[0] as VTTCue | undefined;
    if (!cue) return null;
    const result = cue.getCueAsHTML();
    return [cue.startTime, cue.endTime, result.textContent, result.querySelector("b") !== null];
  })).toEqual([0, 9, "Owned <b> text\nSecond line", false]);
});

test("keyboard users can skip navigation, identify active view and reach M3U file picker",async({page})=>{
  await page.keyboard.press("Tab");
  const skip=page.getByRole("link",{name:"跳转到主要内容"});
  await expect(skip).toBeFocused();
  await expect(skip).toBeVisible();
  await page.keyboard.press("Enter");
  await expect(page.locator("#main-content")).toBeFocused();

  const navigation=page.locator("aside.sidebar");
  const playlist=navigation.getByRole("button",{name:/播放列表/});
  const favorites=navigation.getByRole("button",{name:/我的收藏/});
  await expect(playlist).toHaveAttribute("aria-pressed","true");
  await favorites.click();
  await expect(favorites).toHaveAttribute("aria-pressed","true");
  await expect(playlist).toHaveAttribute("aria-pressed","false");
  await playlist.click();

  await page.getByRole("textbox",{name:"播放列表内容"}).focus();
  await page.keyboard.press("Tab");
  const picker=page.getByLabel("选择播放列表文件");
  await expect(picker).toBeFocused();
  await expect(page.locator(".file-picker").filter({has:picker})).toHaveCSS("outline-style","solid");
  await picker.setInputFiles({name:"owned.m3u",mimeType:"text/plain",buffer:Buffer.from(`#EXTM3U\n#EXTINF:-1,Fixture MP4\n${media}`)});
  await expect(page.getByRole("textbox",{name:"播放列表内容"})).toHaveValue(/Fixture MP4/);
  await page.getByRole("button",{name:"导入频道",exact:true}).click();
  const channel=page.locator("button.channel").filter({hasText:"Fixture MP4"});
  await expect(channel).toBeVisible();
  await expect(channel).toHaveAttribute("aria-pressed","false");
  await channel.click();
  await expect(channel).toHaveAttribute("aria-pressed","true");
});

test("pagehide flushes the latest finite-VOD clock before React effects",async({page})=>{
  await importPlaylist(page);await select(page,"Fixture MP4");
  await page.locator("video").evaluate(async node=>{
    const video=node as HTMLVideoElement;video.pause();video.currentTime=28;
    await new Promise<void>(resolve=>video.addEventListener("seeked",()=>resolve(),{once:true}));
    // Exercise the actual lifecycle listener; no pause event or React flush is required.
    window.dispatchEvent(new PageTransitionEvent("pagehide"));
    const value=JSON.parse(localStorage.getItem("tv-next-library-v1")||"{}");
    if(value.positions?.["http://127.0.0.1:8765/fixture.mp4"]!==28)throw Error("Latest clock was not saved synchronously");
  });
  await page.reload();await select(page,"Fixture MP4");
  await expect.poll(()=>page.locator("video").evaluate(v=>(v as HTMLVideoElement).currentTime)).toBeGreaterThanOrEqual(27);
});

test("production PWA has raster icons and reloads its shell offline without caching API or media",async({page,context})=>{
  await page.evaluate(async()=>{await navigator.serviceWorker.ready;});
  await page.reload();
  await expect.poll(()=>page.evaluate(()=>!!navigator.serviceWorker.controller)).toBe(true);
  await importPlaylist(page);await select(page,"Fixture MP4");
  const manifest=await (await page.request.get("/manifest.webmanifest")).json();
  expect(manifest.id).toBe("/");
  for(const size of [192,512]){
    const icon=manifest.icons.find((item:{sizes:string,type:string})=>item.sizes===`${size}x${size}`&&item.type==="image/png");
    expect(icon).toBeTruthy();
    const response=await page.request.get(icon.src);expect(response.ok()).toBe(true);
    const bytes=await response.body();expect(bytes.readUInt32BE(16)).toBe(size);expect(bytes.readUInt32BE(20)).toBe(size);
  }
  // Fetch events finish their cache writes asynchronously, so wait for the built entry asset.
  await expect.poll(()=>page.evaluate(async()=>{
    const cache=await caches.open("tv-next-shell-v2");return (await cache.keys()).some(request=>new URL(request.url).pathname.endsWith(".js"));
  })).toBe(true);
  const cached=await page.evaluate(async()=>{
    const names=await caches.keys();return (await Promise.all(names.map(async name=>(await (await caches.open(name)).keys()).map(r=>r.url)))).flat();
  });
  expect(cached.every(url=>!url.includes("/api/")&&!url.includes(":8765/")&&!/\.(mp4|m3u8|ts)(\?|$)/.test(url))).toBe(true);
  await context.setOffline(true);
  try{
    await page.reload({waitUntil:"domcontentloaded"});
    await expect(page.getByRole("textbox",{name:"播放列表内容"})).toBeVisible();
    await expect(page.locator("button.channel").filter({hasText:"Fixture MP4"})).toBeVisible();
  }finally{await context.setOffline(false);}
});
