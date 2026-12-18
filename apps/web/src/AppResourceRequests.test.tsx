// @vitest-environment jsdom
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import App from "./App";
import { requestJson } from "./api";

vi.mock("./api", async original => ({
  ...await original<typeof import("./api")>(),
  requestJson: vi.fn()
}));

const mediaUrl = "https://example.org/shared.mp4";
const oldSubtitleUrl = "https://example.org/episode-1.srt";
const oldDanmakuUrl = "https://example.org/episode-1.xml";
const subtitle = {content: "1\n00:00:00,000 --> 00:00:02,000\nOwned subtitle\n"};

beforeEach(() => {
  vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});
  vi.spyOn(HTMLMediaElement.prototype, "load").mockImplementation(() => {});
  vi.spyOn(HTMLCanvasElement.prototype, "getContext").mockReturnValue(null);
  vi.stubGlobal("URL", class extends URL {
    static createObjectURL = () => "blob:https://example.org/owned-subtitle";
    static revokeObjectURL = () => {};
  });
});

afterEach(() => {
  cleanup();
  window.localStorage.clear();
  vi.mocked(requestJson).mockReset();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

it("discards late subtitle and danmaku outcomes after switching to an episode at the same URL", async () => {
  const pending = new Map<string, {
    signal?: AbortSignal;
    resolve: (value: {content: string}) => void;
    reject: (reason: Error) => void;
  }>();
  const title = {id: "owned", name: "Owned title"};
  vi.mocked(requestJson).mockImplementation(async (path, body, signal) => {
    const data = body as {episodeIndex?: number; url?: string};
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content: '{"sites":[]}', sites: [{key: "owned", name: "Owned site", type: 4, support: "http-spider"}],
          depots: [], warnings: [], liveCount: 0};
      case "/api/v1/subscriptions/home":
        return {categories: [], items: [title], total: 1, page: 1, hasMore: false};
      case "/api/v1/subscriptions/detail":
        return {item: title, lines: [{name: "Owned", episodes: [
          {name: "Episode 1", playable: true}, {name: "Episode 2", playable: true}
        ]}]};
      case "/api/v1/subscriptions/play":
        return data.episodeIndex === 0
          ? {url: mediaUrl, name: "Episode 1", lineName: "Owned",
            subtitles: [{name: "旧字幕.srt", url: oldSubtitleUrl}],
            danmaku: [{name: "旧弹幕", url: oldDanmakuUrl}]}
          : {url: mediaUrl, name: "Episode 2", lineName: "Owned",
            subtitles: [{name: "新字幕.srt", url: "https://example.org/episode-2.srt"}],
            danmaku: [{name: "新弹幕", url: "https://example.org/episode-2.xml"}]};
      case "/api/v1/resources/text":
        if (data.url === oldSubtitleUrl || data.url === oldDanmakuUrl) {
          return new Promise<{content: string}>((resolve, reject) => {
            pending.set(data.url!, {signal, resolve, reject});
          });
        }
        return data.url?.endsWith(".srt") ? subtitle : {content: '<i><d p="0,1,25,16777215">Owned</d></i>'};
      default:
        throw new Error("Unexpected request " + path);
    }
  });

  render(<App />);
  fireEvent.click(screen.getByRole("button", {name: /影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"), {target: {value: '{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button", {name: "加载订阅"}));
  fireEvent.click(await screen.findByRole("button", {name: "Owned site"}));
  fireEvent.click(await screen.findByRole("button", {name: "Owned title"}));
  fireEvent.click(await screen.findByRole("button", {name: "Episode 1"}));

  fireEvent.click(await screen.findByRole("button", {name: "旧字幕.srt"}));
  fireEvent.click(screen.getByText("旧弹幕"));
  expect(pending.size).toBe(2);

  fireEvent.click(screen.getByRole("button", {name: "Episode 2"}));
  const newSubtitle = await screen.findByRole("button", {name: "新字幕.srt"});
  const cancelledOnEpisodeChange = [oldSubtitleUrl, oldDanmakuUrl].map(
    url => pending.get(url)?.signal?.aborted
  );
  fireEvent.click(newSubtitle);
  fireEvent.click(screen.getByText("新弹幕"));
  expect((await screen.findByRole("button", {name: "移除字幕"})).getAttribute("title")).toBe("新字幕.srt");
  await screen.findByText("弹幕 · 1 条");

  await act(async () => {
    pending.get(oldSubtitleUrl)?.resolve(subtitle);
    pending.get(oldDanmakuUrl)?.reject(new Error("Old episode failed"));
  });
  expect(screen.getByRole("button", {name: "移除字幕"}).getAttribute("title")).toBe("新字幕.srt");
  expect(screen.getByText("弹幕 · 1 条")).toBeTruthy();
  expect(screen.queryByText("Old episode failed")).toBeNull();
  expect(cancelledOnEpisodeChange).toEqual([true, true]);
});

it("loads only the first provider danmaku after opting in, and lets manual selection win", async () => {
  const first = "https://example.org/first.xml";
  const second = "https://example.org/second.xml";
  const title = {id:"danmaku", name:"Test series"};
  let autoSignal: AbortSignal | undefined;
  let resolveAuto: ((v: {content:string}) => void) | undefined;
  const resourceCalls: Array<{body:unknown; token:unknown}> = [];
  const comment = '<d p="0,1,25,16777215">Fixture</d>';
  vi.mocked(requestJson).mockImplementation(async (path, body, signal, token) => {
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content:'{"sites":[]}',sites:[{key:"owned",name:"Owned site",type:4,support:"http-spider"}],depots:[],warnings:[],liveCount:0};
      case "/api/v1/subscriptions/home":
        return {categories:[],items:[title],page:1};
      case "/api/v1/subscriptions/detail":
        return {item:title,lines:[{name:"Owned",episodes:["One","Two","Three"].map(name=>({name,playable:true}))}]};
      case "/api/v1/subscriptions/play":
        return {url:mediaUrl,name:"Selected",lineName:"Owned",danmaku:[{name:"First danmaku",url:first},{name:"Second danmaku",url:second}]};
      case "/api/v1/resources/text":
        resourceCalls.push({body, token});
        if ((body as {url:string}).url === first) {
          autoSignal = signal;
          return new Promise(resolve => { resolveAuto = resolve; });
        }
        return {content:"<i>" + comment + comment.replace("Fixture","Another") + "</i>"};
      default: throw Error("Unexpected request " + path);
    }
  });
  render(<App />);
  fireEvent.click(screen.getByRole("button",{name:/影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button",{name:"加载订阅"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned site"}));
  fireEvent.click(await screen.findByRole("button",{name:"Test series"}));
  fireEvent.click(await screen.findByRole("button",{name:"One"}));
  await screen.findByText("First danmaku");
  const toggle = screen.getByLabelText("自动加载站点附带弹幕") as HTMLInputElement;
  expect(toggle.checked).toBe(false);
  expect(resourceCalls).toEqual([]);

  fireEvent.click(toggle);
  expect(window.localStorage.getItem("tv-next-provider-danmaku-auto-v1")).toBe("on");
  expect(resourceCalls).toEqual([]);
  fireEvent.click(screen.getByRole("button",{name:"Two"}));
  await waitFor(()=>expect(resourceCalls).toEqual([{body:{url:first},token:undefined}]));
  fireEvent.click(screen.getByText("Second danmaku"));
  expect(autoSignal?.aborted).toBe(true);
  await screen.findByText("弹幕 · 2 条");
  await act(async () => resolveAuto?.({content:"<i>"+comment+"</i>"}));
  expect(screen.getByText("弹幕 · 2 条")).toBeTruthy();

  fireEvent.click(screen.getByRole("button",{name:"Three"}));
  await waitFor(()=>expect(resourceCalls.at(-1)?.body).toEqual({url:first}));
  fireEvent.click(toggle);
  expect(autoSignal?.aborted).toBe(true);
  await act(async () => resolveAuto?.({content:"<i>"+comment+"</i>"}));
  expect(screen.getByText("弹幕 · 0 条")).toBeTruthy();
  expect(window.localStorage.getItem("tv-next-provider-danmaku-auto-v1")).toBe("off");
  expect(Object.values(window.localStorage).join(" ")).not.toContain(first);
});

it("remembers independent danmaku type toggles without changing the display switch", () => {
  const player = render(<App />);
  const openLocalMedia = () => {
    fireEvent.change(screen.getByLabelText("从本机播放视频 / 音频"), {
      target: {files: [new File(["fixture"], "owned.mp4", {type: "video/mp4"})]}
    });
  };
  const check = (label: string) => (screen.getByLabelText(label) as HTMLInputElement).checked;
  openLocalMedia();
  for (const label of ["普通滚动弹幕", "反向滚动弹幕", "顶部固定弹幕", "底部固定弹幕"])
    expect(check(label)).toBe(true);
  fireEvent.click(screen.getByLabelText("普通滚动弹幕"));
  fireEvent.click(screen.getByLabelText("底部固定弹幕"));
  player.unmount();
  render(<App />);
  openLocalMedia();
  expect(check("普通滚动弹幕")).toBe(false);
  expect(check("底部固定弹幕")).toBe(false);
  expect(check("顶部固定弹幕")).toBe(true);
  expect(check("反向滚动弹幕")).toBe(true);
  expect(check("显示弹幕")).toBe(true);
});

it("remembers fixed duration and same-screen limit independently of scrolling duration", () => {
  const first = render(<App />);
  const play = () => fireEvent.change(screen.getByLabelText("从本机播放视频 / 音频"), {
    target:{files:[new File(["fixture"], "owned.mp4", {type:"video/mp4"})]}
  });
  const value = (name:string) => (screen.getByLabelText(name) as HTMLInputElement).value;
  play();
  expect(value("滚动弹幕时长")).toBe("8");
  expect(value("固定弹幕时长（秒）")).toBe("5");
  expect(value("同屏弹幕上限")).toBe("150");
  fireEvent.change(screen.getByLabelText("固定弹幕时长（秒）"), {target:{value:"3"}});
  fireEvent.change(screen.getByLabelText("同屏弹幕上限"), {target:{value:"70"}});
  expect(value("滚动弹幕时长")).toBe("8");
  first.unmount();
  render(<App />);
  play();
  expect(value("固定弹幕时长（秒）")).toBe("3");
  expect(value("同屏弹幕上限")).toBe("70");
  expect(requestJson).not.toHaveBeenCalled();
});

it("remembers separate scrolling and fixed line limits without refetching", () => {
  const first = render(<App />);
  const play = () => fireEvent.change(screen.getByLabelText("从本机播放视频 / 音频"), {
    target:{files:[new File(["fixture"], "owned.mp4", {type:"video/mp4"})]}
  });
  const scroll = "滚动弹幕行数上限", top = "顶部弹幕行数上限", bottom = "底部弹幕行数上限";
  const limit = (label:string) => screen.getByLabelText(label) as HTMLSelectElement;
  play();
  for (const label of [scroll, top, bottom]) expect(limit(label).value).toBe("0");
  fireEvent.change(limit(scroll), {target:{value:"5"}});
  fireEvent.change(limit(bottom), {target:{value:"2"}});
  first.unmount();
  render(<App />);
  play();
  expect([limit(scroll).value,limit(top).value,limit(bottom).value]).toEqual(["5","0","2"]);
  expect(requestJson).not.toHaveBeenCalled();
});

it("only opts in to episode fallback, honors site opt-out, and gives attached results priority", async () => {
  const title = {id:"owned-fallback", name:"Fixture title"};
  const first = "https://example.org/first-match.xml", attached = "https://example.org/attached.xml";
  vi.mocked(requestJson).mockImplementation(async (path, body) => {
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content:'{"sites":[]}',sites:[
          {key:"owned",name:"Owned site",type:4,support:"http-spider",danmakuSearch:true},
          {key:"disabled",name:"Opt-out site",type:4,support:"http-spider",danmakuSearch:false}
        ],depots:[],warnings:[],liveCount:0};
      case "/api/v1/subscriptions/home": return {categories:[],items:[title],page:1};
      case "/api/v1/subscriptions/detail":
        return {item:title,lines:[{name:"Line",episodes:["Episode one","Episode two","Episode three"].map(name=>({name,playable:true}))}]};
      case "/api/v1/subscriptions/play":
        return {url:mediaUrl,name:"Provider playback name",lineName:"Line",
          danmaku:(body as {episodeIndex:number}).episodeIndex === 2 ? [{name:"Attached danmaku",url:attached}] : []};
      case "/api/v1/danmaku/search": return [{name:"First",url:first},{name:"Second",url:"https://example.org/second-match.xml"}];
      case "/api/v1/resources/text": return {content:'<i><d p="0,1,25,0">Fixture</d></i>'};
      default: throw Error("Unexpected request " + path);
    }
  });
  const lookup = () => vi.mocked(requestJson).mock.calls.filter(([path])=>path === "/api/v1/danmaku/search" || path === "/api/v1/resources/text")
    .map(([path, body, , token]) => [path,body,token]);
  render(<App />);
  fireEvent.click(screen.getByRole("button",{name:/影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button",{name:"加载订阅"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned site"}));
  fireEvent.click(await screen.findByRole("button",{name:"Fixture title"}));
  fireEvent.click(await screen.findByRole("button",{name:"Episode one"}));
  const fallback = await screen.findByLabelText("无附带弹幕时自动搜索") as HTMLInputElement;
  expect(fallback.checked).toBe(false);
  expect(lookup()).toEqual([]);
  fireEvent.click(fallback);
  expect(window.localStorage.getItem("tv-next-provider-danmaku-search-auto-v1")).toBe("on");
  expect(lookup()).toEqual([]);
  fireEvent.click(screen.getByRole("button",{name:"Episode two"}));
  await screen.findByText("弹幕 · 1 条");
  expect(lookup()).toEqual([
    ["/api/v1/danmaku/search",{name:"Fixture title",episode:"Episode two"},undefined],
    ["/api/v1/resources/text",{url:first},undefined],
  ]);
  fireEvent.click(screen.getByRole("button",{name:"Episode three"}));
  await screen.findByText("Attached danmaku");
  expect(lookup()).toHaveLength(2);
  fireEvent.click(screen.getByRole("button",{name:"Opt-out site"}));
  await waitFor(()=>expect(screen.queryByRole("button",{name:"Episode one"})).toBeNull());
  fireEvent.click(await screen.findByRole("button",{name:"Fixture title"}));
  fireEvent.click(await screen.findByRole("button",{name:"Episode one"}));
  await waitFor(()=>expect(screen.queryByText("Attached danmaku")).toBeNull());
  expect(lookup()).toHaveLength(2);
});

it.each(["approved", "stale", "invalid"] as const)(
  "selects a %s subscription provider only for opted-in automatic search", async scenario => {
    localStorage.setItem("tv-next-provider-danmaku-search-auto-v1", "on");
    const id = scenario === "invalid" ? "https://unapproved.invalid/comment-search" : "1".repeat(64);
    const queries: unknown[] = [];
    const title = {id:"owned-provider",name:"Owned title"};
    vi.mocked(requestJson).mockImplementation(async (path, body) => {
      switch (path) {
        case "/api/v1/subscriptions/load":
          return {content:'{"danmaku":"https://ignored.invalid/route"}',danmakuProviderId:id,
            sites:[{key:"owned",name:"Owned site",type:4,support:"http-spider",danmakuSearch:true}],depots:[],warnings:[],liveCount:0};
        case "/api/v1/subscriptions/home":
          return {categories:[],items:[title],page:1};
        case "/api/v1/subscriptions/detail":
          return {item:title,lines:[{name:"Line",episodes:["One","Two"].map(name=>({name,playable:true}))}]};
        case "/api/v1/subscriptions/play": return {url:mediaUrl,name:"Provider title",lineName:"Line",danmaku:[]};
        case "/api/v1/danmaku/search":
          queries.push(body);
          if (scenario === "stale" && (body as {providerId?:string}).providerId)
            throw new Error("Unknown approved danmaku provider");
          return [];
        default: throw Error("Unexpected request " + path);
      }
    });
    render(<App />);
    fireEvent.click(screen.getByRole("button",{name:/影视目录/}));
    fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
    fireEvent.click(screen.getByRole("button",{name:"加载订阅"}));
    fireEvent.click(await screen.findByRole("button",{name:"Owned site"}));
    fireEvent.click(await screen.findByRole("button",{name:"Owned title"}));
    fireEvent.click(await screen.findByRole("button",{name:"One"}));
    const provider = await screen.findByLabelText("优先使用获准的订阅弹幕接口") as HTMLInputElement;
    expect(provider.checked).toBe(false);
    expect(queries).toEqual([{name:"Owned title",episode:"One"}]);
    fireEvent.click(provider);
    expect(queries).toHaveLength(1);
    fireEvent.click(screen.getByRole("button",{name:"Two"}));
    await waitFor(()=>expect(queries).toHaveLength(2));
    expect(queries[1]).toEqual({name:"Owned title",episode:"Two",...(scenario === "invalid" ? {} : {providerId:id})});
    if (scenario === "stale") await screen.findByText("未能自动搜索弹幕，可检查服务器配置或手动搜索。");
    expect(queries).toHaveLength(2);
    expect(localStorage.getItem("tv-next-danmaku-use-approved-provider-v1")).toBe("on");
    expect(Object.values(localStorage).join(" ")).not.toContain(id);
  }
);

it("does not load a late automatic search match after the opt-in is switched off", async () => {
  localStorage.setItem("tv-next-provider-danmaku-search-auto-v1", "on");
  let active: AbortSignal | undefined;
  let resolve: ((items: Array<{name:string;url:string}>) => void) | undefined;
  const title = {id:"owned-fallback",name:"Fixture title"};
  vi.mocked(requestJson).mockImplementation(async (path, _body, signal) => {
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content:'{"sites":[]}',sites:[{key:"owned",name:"Owned site",type:4,support:"http-spider",danmakuSearch:true}],depots:[],warnings:[],liveCount:0};
      case "/api/v1/subscriptions/home": return {categories:[],items:[title],page:1};
      case "/api/v1/subscriptions/detail":
        return {item:title,lines:[{name:"Line",episodes:[{name:"Episode one",playable:true}]}]};
      case "/api/v1/subscriptions/play": return {url:mediaUrl,name:"Episode one",lineName:"Line",danmaku:[]};
      case "/api/v1/danmaku/search": active = signal; return new Promise(value=>{resolve=value;});
      default: throw Error("Unexpected request " + path);
    }
  });
  render(<App />);
  fireEvent.click(screen.getByRole("button",{name:/影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button",{name:"加载订阅"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned site"}));
  fireEvent.click(await screen.findByRole("button",{name:"Fixture title"}));
  fireEvent.click(await screen.findByRole("button",{name:"Episode one"}));
  const fallback = await screen.findByLabelText("无附带弹幕时自动搜索");
  expect(active?.aborted).toBe(false);
  fireEvent.click(fallback);
  expect(active?.aborted).toBe(true);
  await act(async () => resolve?.([{name:"Late",url:oldDanmakuUrl}]));
  expect(screen.getByText("弹幕 · 0 条")).toBeTruthy();
  expect(vi.mocked(requestJson).mock.calls.filter(([path])=>path === "/api/v1/resources/text")).toEqual([]);
});

it.each(["merge", "replace", "cancel", "unavailable"] as const)(
  "handles attached and searched comments in %s mode regardless of response order", async scenario => {
    localStorage.setItem("tv-next-provider-danmaku-auto-v1", "on");
    localStorage.setItem("tv-next-provider-danmaku-search-auto-v1", "on");
    const pending = new Map<string, {signal?: AbortSignal; resolve: (data: {content: string}) => void}>();
    const attached = "https://example.org/attached.xml", searched = "https://example.org/match.xml";
    const title = {id: "owned", name: "Owned title"};
    vi.mocked(requestJson).mockImplementation(async (path, body, signal) => {
      switch (path) {
        case "/api/v1/subscriptions/load":
          return {content:'{"sites":[]}',sites:[{key:"owned",name:"Owned site",type:4,support:"http-spider",danmakuSearch:true}],depots:[],warnings:[],liveCount:0};
        case "/api/v1/subscriptions/home":
          return {categories:[],items:[title],page:1};
        case "/api/v1/subscriptions/detail":
          return {item:title,lines:[{name:"Owned",episodes:["One","Two"].map(name=>({name,playable:true}))}]};
        case "/api/v1/subscriptions/play":
          return {url:mediaUrl,name:"Provider name",lineName:"Owned",danmaku:[{name:"Attached comments",url:attached}]};
        case "/api/v1/danmaku/search":
          expect(body).toEqual({name:"Owned title",episode:"Two"});
          if (scenario === "unavailable") throw new Error("No endpoint");
          return [{name:"Match",url:searched}];
        case "/api/v1/resources/text":
          return new Promise(resolve=>pending.set((body as {url:string}).url,{signal,resolve}));
        default: throw Error("Unexpected request " + path);
      }
    });
    const xml = (count:number) => ({content:"<i>"+'<d p="0,1,25,0">Fixture</d>'.repeat(count)+"</i>"});
    render(<App />);
    fireEvent.click(screen.getByRole("button",{name:/影视目录/}));
    fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
    fireEvent.click(screen.getByRole("button",{name:"加载订阅"}));
    fireEvent.click(await screen.findByRole("button",{name:"Owned site"}));
    fireEvent.click(await screen.findByRole("button",{name:"Owned title"}));
    fireEvent.click(await screen.findByRole("button",{name:"One"}));
    await waitFor(()=>expect(pending.has(attached)).toBe(true));
    const control = screen.getByLabelText("已有站点弹幕时") as HTMLSelectElement;
    expect(control.value).toBe("only-attached");
    expect(vi.mocked(requestJson).mock.calls.some(([path])=>path === "/api/v1/danmaku/search")).toBe(false);
    await act(async ()=>pending.get(attached)?.resolve(xml(1)));
    fireEvent.change(control,{target:{value:scenario === "merge" || scenario === "cancel" ? "merge" : "replace"}});
    pending.clear();
    fireEvent.click(screen.getByRole("button",{name:"Two"}));
    await waitFor(()=>expect(pending.has(attached)).toBe(true));
    if (scenario !== "unavailable") await waitFor(()=>expect(pending.has(searched)).toBe(true));

    if (scenario === "cancel") {
      fireEvent.click(screen.getByRole("button",{name:"清空弹幕"}));
      expect(pending.get(attached)?.signal?.aborted).toBe(true);
      expect(pending.get(searched)?.signal?.aborted).toBe(true);
    }
    await act(async ()=>pending.get(searched)?.resolve(xml(2)));
    await act(async ()=>pending.get(attached)?.resolve(xml(1)));
    const expected = {merge:3,replace:2,cancel:0,unavailable:1}[scenario];
    expect(screen.getByText("弹幕 · "+expected+" 条")).toBeTruthy();
  }
);

it("searches configured danmaku only when submitted and loads only a chosen result", async () => {
  const danmakuUrl = "https://example.org/owned-search.xml";
  vi.mocked(requestJson).mockImplementation(async (path) => {
    if (path === "/api/v1/danmaku/search") return [{name:"Fixture match",url:danmakuUrl}];
    if (path === "/api/v1/resources/text") return {content:'<i><d p="0,1,25,0">Fixture comment</d></i>'};
    throw Error("Unexpected request " + path);
  });
  render(<App />);
  fireEvent.change(screen.getByLabelText("从本机播放视频 / 音频"), {
    target:{files:[new File(["fixture"], "private-name.mp4", {type:"video/mp4"})]}
  });
  fireEvent.click(screen.getByText("弹幕 · 0 条"));
  fireEvent.click(screen.getByText("按片名搜索弹幕"));
  fireEvent.change(screen.getByLabelText("弹幕片名"), {target:{value:"  测试剧  "}});
  fireEvent.change(screen.getByLabelText("弹幕集数（可选）"), {target:{value:" 第 1 集 "}});
  expect(requestJson).not.toHaveBeenCalled();
  fireEvent.click(screen.getByRole("button",{name:"搜索弹幕"}));
  const choice = await screen.findByRole("button",{name:"加载 Fixture match"});
  expect(vi.mocked(requestJson).mock.calls.map(([path, body, , token])=>[path,body,token])).toEqual([
    ["/api/v1/danmaku/search",{name:"测试剧",episode:"第 1 集"},undefined],
  ]);
  fireEvent.click(choice);
  await screen.findByText("弹幕 · 1 条");
  expect(vi.mocked(requestJson).mock.calls.at(-1)?.slice(0,2)).toEqual(["/api/v1/resources/text",{url:danmakuUrl}]);
  expect(Object.values(localStorage).join(" ")).not.toMatch(/owned-search|测试剧/);
});

it("discards an old search result when playback changes before it arrives", async () => {
  let signal: AbortSignal | undefined;
  let resolve: ((items: Array<{name:string;url:string}>) => void) | undefined;
  vi.mocked(requestJson).mockImplementation((path, _body, abortSignal) => {
    if (path !== "/api/v1/danmaku/search") throw Error("Unexpected request " + path);
    signal = abortSignal;
    return new Promise(value => { resolve = value; });
  });
  render(<App />);
  const picker = screen.getByLabelText("从本机播放视频 / 音频");
  const play = (file: string) => fireEvent.change(picker, {
    target:{files:[new File(["fixture"], file, {type:"video/mp4"})]}
  });
  play("first.mp4");
  fireEvent.click(screen.getByText("弹幕 · 0 条"));
  fireEvent.click(screen.getByText("按片名搜索弹幕"));
  fireEvent.change(screen.getByLabelText("弹幕片名"), {target:{value:"Old title"}});
  fireEvent.click(screen.getByRole("button",{name:"搜索弹幕"}));
  expect(signal?.aborted).toBe(false);
  play("second.mp4");
  expect(signal?.aborted).toBe(true);
  await act(async () => resolve?.([{name:"Stale match",url:oldDanmakuUrl}]));
  expect(screen.queryByText("加载 Stale match")).toBeNull();
  expect((screen.getByLabelText("弹幕片名") as HTMLInputElement).value).toBe("");
  expect(requestJson).toHaveBeenCalledTimes(1);
});

it("loads a picked sidecar on demand and discards it when local playback changes", async () => {
  render(<App />);
  const picker = screen.getByLabelText("从本机播放视频 / 音频");
  const video = new File(["media"], "电影.mp4");
  const caption = new File(["caption"], "电影.zh-Hans.srt");
  const unrelated = new File(["caption"], "另一集.srt");
  const read = vi.fn(async () => new TextEncoder().encode(subtitle.content).buffer);
  Object.defineProperty(caption, "arrayBuffer", {value: read});
  fireEvent.change(picker, {target: {files: [unrelated, caption, video]}});
  expect(read).not.toHaveBeenCalled();
  fireEvent.click(screen.getByText("选择随片字幕"));
  expect(screen.queryByText(unrelated.name)).toBeNull();
  fireEvent.click(screen.getByRole("button", {name: caption.name}));
  expect((await screen.findByRole("button", {name: "移除字幕"})).getAttribute("title")).toBe(caption.name);
  expect(read).toHaveBeenCalledOnce();
  const player = screen.getByLabelText("视频播放器") as HTMLVideoElement;
  Object.defineProperties(player, {
    readyState:{value:1,configurable:true}, duration:{value:90,configurable:true},
    seekable:{value:{length:1,start:()=>0,end:()=>90},configurable:true}
  });
  fireEvent.change(screen.getByLabelText("字幕偏移"), {target:{value:"0.5"}});
  fireEvent.click(screen.getByRole("button", {name:"展开外挂字幕文本"}));
  fireEvent.click(screen.getByRole("button", {name:/Owned subtitle/}));
  expect(player.currentTime).toBe(0.5);
  fireEvent.change(picker, {target: {files: [video, new File(["media"], "另一集.mp4")]}});
  expect(screen.getByRole("alert").textContent).toContain("一次只能打开一个媒体");
  expect(screen.getByRole("button", {name: "移除字幕"})).toBeTruthy();
  fireEvent.change(picker, {target: {files: [new File(["next"], video.name)]}});
  expect(screen.queryByText("选择随片字幕")).toBeNull();
  expect(screen.queryByRole("button", {name: "移除字幕"})).toBeNull();
  expect(screen.queryByRole("region", {name:"外挂字幕文本"})).toBeNull();
  expect(requestJson).not.toHaveBeenCalled();
});

it("continues a finished subscription episode in the current direction and abandons a stale continuation", async () => {
  const title = {id:"owned", name:"Owned series"};
  const requests: number[] = [];
  let delayed = false;
  let pending: (()=>void) | undefined;
  let continuationSignal: AbortSignal | undefined;
  const mediaPlay = vi.spyOn(HTMLMediaElement.prototype, "play").mockRejectedValue(new DOMException("Autoplay blocked", "NotAllowedError"));
  vi.mocked(requestJson).mockImplementation(async (path, body, signal) => {
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content:'{"sites":[]}',sites:[{key:"owned",name:"Owned site",type:4,support:"http-spider"}],depots:[],warnings:[],liveCount:0};
      case "/api/v1/subscriptions/home":
        return {categories:[],items:[title],page:1};
      case "/api/v1/subscriptions/detail":
        return {item:title,lines:[{name:"Owned line",episodes:[
          {name:"Episode A",playable:true},{name:"Unavailable",playable:false},{name:"Episode C",playable:true}
        ]}]};
      case "/api/v1/subscriptions/play": {
        const index = (body as {episodeIndex:number}).episodeIndex;
        requests.push(index);
        const result = {url:"https://example.org/episode-"+index+".mp4",name:index===0?"Episode A":"Episode C",lineName:"Owned line"};
        if (!delayed) return result;
        continuationSignal = signal;
        return new Promise(resolve => { pending = () => resolve(result); });
      }
      default: throw Error("Unexpected path "+path);
    }
  });

  render(<App />);
  fireEvent.click(screen.getByRole("button", {name:/影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"), {target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button", {name:"加载订阅"}));
  fireEvent.click(await screen.findByRole("button", {name:"Owned site"}));
  fireEvent.click(await screen.findByRole("button", {name:"Owned series"}));
  fireEvent.click(await screen.findByRole("button", {name:"Episode C"}));
  await screen.findByText("Owned series · Episode C");
  fireEvent.click(screen.getByLabelText("按倒序播放剧集"));
  const video = screen.getByLabelText("视频播放器") as HTMLVideoElement;
  Object.defineProperty(video,"duration",{value:30,configurable:true});
  let finished = false;
  Object.defineProperty(video,"ended",{get:()=>finished,configurable:true});
  fireEvent.ended(video); // A stale notification without an ended active item must not advance.
  expect(requests).toEqual([2]);
  finished = true;
  fireEvent.ended(video);
  fireEvent.ended(video);
  await screen.findByText("Owned series · Episode A");
  expect(requests).toEqual([2,0]);
  // Playback is requested as soon as the source is attached, even without canplay.
  await waitFor(()=>expect(mediaPlay).toHaveBeenCalledTimes(1));
  expect(video.src).toBe("https://example.org/episode-0.mp4");
  await act(async () => {});
  expect(screen.getByText("Owned series · Episode A")).toBeTruthy(); // Autoplay rejection preserves selection.
  fireEvent.canPlay(video);
  fireEvent.canPlay(video);
  expect(mediaPlay).toHaveBeenCalledTimes(1);
  fireEvent.ended(video);
  expect(requests).toEqual([2,0]); // No wrapping beyond the first episode.

  finished = false;
  delayed = false;
  fireEvent.click(screen.getByRole("button", {name:"Episode C"}));
  await waitFor(()=>expect(video.src).toBe("https://example.org/episode-2.mp4"));
  delayed = true;
  finished = true;
  fireEvent.ended(video);
  expect(requests).toEqual([2,0,2,0]);
  expect(continuationSignal?.aborted).toBe(false);
  fireEvent.change(screen.getByLabelText("快速播放"), {target:{value:"https://example.org/manual.mp4"}});
  fireEvent.click(screen.getByRole("button", {name:/播放 URL/}));
  expect(continuationSignal?.aborted).toBe(true);
  await act(async () => pending?.());
  expect(screen.queryByText("Owned series · Episode A")).toBeNull();
  expect(screen.getByText("自定义播放地址")).toBeTruthy();
});

it("switches only a uniquely matched, still-owned episode and hands off the latest playback position", async () => {
  const title = {id:"line-test",name:"Line switching"};
  const requests: number[][] = [];
  let delay = false;
  let complete: (()=>void) | undefined;
  let playerSignal: AbortSignal | undefined;

  const playable = (name:string, canPlay = true) => ({name, playable:canPlay});
  vi.mocked(requestJson).mockImplementation(async (path, body, signal) => {
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content:'{"sites":[]}',sites:[{key:"owned",name:"Owned site",type:4,support:"http-spider"}],depots:[],warnings:[]};
      case "/api/v1/subscriptions/home":
        return {categories:[],items:[title],page:1};
      case "/api/v1/subscriptions/detail":
        return {item:title,lines:[
          {name:"Primary line",episodes:[playable("Episode A"),playable("Episode B")]},
          {name:"Reordered line",episodes:[playable("Episode B",false),playable("Episode A"),playable("Episode B")]},
          {name:"Ambiguous line",episodes:[playable("Episode B"),playable("Episode B")]}
        ]};
      case "/api/v1/subscriptions/play": {
        const {lineIndex,episodeIndex} = body as {lineIndex:number;episodeIndex:number};
        requests.push([lineIndex,episodeIndex]);
        const result = {url:"https://example.org/same.mp4",name:"Episode B",lineName:"Line "+lineIndex};
        if (!delay) return result;
        playerSignal = signal;
        return new Promise(resolve => { complete = () => resolve(result); });
      }
      default: throw Error("Unexpected path "+path);
    }
  });

  render(<App />);
  fireEvent.click(screen.getByRole("button",{name:/影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button",{name:"加载订阅"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned site"}));
  fireEvent.click(await screen.findByRole("button",{name:title.name}));
  fireEvent.click(await screen.findByRole("button",{name:"Episode B"}));
  const video = screen.getByLabelText("视频播放器") as HTMLVideoElement;
  await waitFor(()=>expect(video.src).toBe("https://example.org/same.mp4"));

  Object.defineProperty(video,"duration",{value:90,configurable:true});
  Object.defineProperty(video,"readyState",{value:1,configurable:true});
  video.currentTime = 28;
  fireEvent.timeUpdate(video);
  expect(JSON.parse(localStorage.getItem("tv-next-library-v1")!).positions["https://example.org/same.mp4"]).toBe(28);
  // With the same URL, the old element already reports the right source and
  // the episode button does not guarantee the new media effect has attached.
  const setSource = vi.spyOn(video, "src", "set");
  delay = true;
  fireEvent.click(screen.getByRole("button",{name:"Reordered line"}));
  expect(playerSignal?.aborted).toBe(false);
  video.currentTime = 34;
  await act(async () => complete?.());
  delay = false;
  await screen.findByRole("button",{name:"Episode B",pressed:true});
  await waitFor(() => expect(setSource).toHaveBeenCalledWith("https://example.org/same.mp4"));
  video.currentTime = 0; // Model the newly attached element starting at zero.
  fireEvent.loadedMetadata(video);
  expect(video.src).toBe("https://example.org/same.mp4");
  expect(video.currentTime).toBe(34); // Latest owned clock, even when both lines use the same URL.
  video.currentTime = 35;
  fireEvent.loadedMetadata(video);
  expect(video.currentTime).toBe(35); // The handoff seek is not repeated.
  expect(requests).toEqual([[0,1],[1,2]]);
  fireEvent.click(screen.getByRole("button",{name:"Ambiguous line"}));
  expect(requests).toHaveLength(2);
  expect(video.src).toBe("https://example.org/same.mp4");

  fireEvent.click(screen.getByRole("button",{name:"Primary line"}));
  delay = true;
  fireEvent.click(screen.getByRole("button",{name:"Episode B"}));
  expect(playerSignal?.aborted).toBe(false);
  fireEvent.change(screen.getByLabelText("快速播放"), {target:{value:"https://example.org/manual.mp4"}});
  fireEvent.click(screen.getByRole("button",{name:/播放 URL/}));
  expect(playerSignal?.aborted).toBe(true);
  await act(async ()=>complete?.());
  fireEvent.click(screen.getByRole("button",{name:"Reordered line"}));
  expect(requests).toEqual([[0,1],[1,2],[0,1]]);
  expect(video.src).toBe("https://example.org/manual.mp4");
});

it("remembers a subscription title's speed across episodes but not for another title using the same URL", async () => {
  const {webcrypto} = await import("node:crypto");
  vi.stubGlobal("crypto", webcrypto);
  const titles = [{id: "one", name: "Owned first title"}, {id: "two", name: "Owned second title"}];
  vi.mocked(requestJson).mockImplementation(async (path, body) => {
    const data = body as {vodId?: string; episodeIndex?: number};
    switch (path) {
      case "/api/v1/subscriptions/load":
        return {content: '{"sites":[]}', sites: [{key: "owned", name: "Owned site", type: 4, support: "http-spider"}],
          depots: [], warnings: [], liveCount: 0};
      case "/api/v1/subscriptions/home":
        return {categories: [], items: titles, total: 2, page: 1, hasMore: false};
      case "/api/v1/subscriptions/detail":
        return {item: titles.find(title => title.id === data.vodId), lines: [{name: "Owned", episodes: [
          {name: "Episode 1", playable: true}, {name: "Episode 2", playable: true}
        ]}]};
      case "/api/v1/subscriptions/play":
        return {url: mediaUrl, name: "Episode " + ((data.episodeIndex ?? 0) + 1), lineName: "Owned"};
      default:
        throw new Error("Unexpected request " + path);
    }
  });
  render(<App />);
  fireEvent.click(screen.getByRole("button", {name: /影视目录/}));
  fireEvent.change(screen.getByLabelText("订阅配置"), {target: {value: '{"sites":[]}'}});
  fireEvent.click(screen.getByRole("button", {name: "加载订阅"}));
  fireEvent.click(await screen.findByRole("button", {name: "Owned site"}));
  const video = screen.getByLabelText("视频播放器") as HTMLVideoElement;
  const speed = () => screen.getByLabelText("播放速度") as HTMLSelectElement;
  const open = async (title: string, episode: number) => {
    fireEvent.click(await screen.findByRole("button", {name: title}));
    fireEvent.click(await screen.findByRole("button", {name: "Episode " + episode}));
    await screen.findByText(title + " · Episode " + episode);
  };
  await open(titles[0].name, 1);
  fireEvent.change(speed(), {target: {value: "1.5"}});
  expect(video.playbackRate).toBe(1.5);
  expect(video.defaultPlaybackRate).toBe(1.5);
  const persisted = localStorage.getItem("tv-next-hls-track-preferences-v1");
  expect(JSON.parse(persisted ?? "null")).toEqual([[expect.stringMatching(/^[a-f0-9]{64}$/), {
    speed: 1.5,
    lastLineDigest: expect.stringMatching(/^[a-f0-9]{64}$/),
    lastEpisodeDigest: expect.stringMatching(/^[a-f0-9]{64}$/)
  }]]);
  fireEvent.click(screen.getByRole("button", {name: "Episode 2"}));
  await screen.findByText(titles[0].name + " · Episode 2");
  expect(speed().value).toBe("1.5");
  expect(video.playbackRate).toBe(1.5);
  await open(titles[1].name, 1);
  expect(speed().value).toBe("1");
  expect(video.defaultPlaybackRate).toBe(1);
  await open(titles[0].name, 1);
  expect(speed().value).toBe("1.5");
  fireEvent.change(speed(), {target: {value: "1"}});
  fireEvent.click(screen.getByRole("button", {name: "Episode 2"}));
  await screen.findByText(titles[0].name + " · Episode 2");
  expect(speed().value).toBe("1");
  expect(video.playbackRate).toBe(1);
});
