// @vitest-environment jsdom
import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { act, render, screen, fireEvent, waitFor, cleanup } from "@testing-library/react";
import SubscriptionBrowser from "./SubscriptionBrowser";
import CloudBrowser from "./CloudBrowser";
import { RequestJsonError, requestJson } from "./api";
vi.mock("./api",async importOriginal=>({...await importOriginal<typeof import("./api")>(),requestJson:vi.fn()}));
const request=vi.mocked(requestJson);
const doc={content:'{"sites":[]}',url:"https://example.org/config.json",sites:[{key:"cloud",name:"Cloud",type:4,searchable:true,hidden:false,support:"http-spider"},{key:"android",name:"Android",type:3,searchable:true,hidden:false,support:"requires-spider-runtime"}],warnings:[],depots:[],liveCount:0};
afterEach(() => { cleanup(); window.localStorage.clear(); });
beforeEach(() => { request.mockReset(); });
it("requires login before browsing a server-approved Android site",async()=>{
  request.mockResolvedValueOnce({...doc,sites:[{...doc.sites[1],support:"android-spider"}]});
  const onPlay=vi.fn();const view=render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByText("加载订阅"));
  expect((await screen.findByRole("button",{name:/Android.*请先登录/}) as HTMLButtonElement).disabled).toBe(true);
  const session={token:"a".repeat(43),user:{id:"u",username:"own"},device:{id:"d",name:"Web",createdAt:1,expiresAt:9999999999999,current:true}};
  view.rerender(<SubscriptionBrowser onPlay={onPlay} session={session}/>);
  request.mockResolvedValueOnce({categories:[],items:[],total:0,page:1,hasMore:false});
  fireEvent.click(await screen.findByRole("button",{name:"Android"}));
  await waitFor(()=>expect(request.mock.calls[1]?.[3]).toBe(session.token));
});
it("loads original subscription and resolves cloud episode with playback metadata",async()=>{
  const onPlay=vi.fn();
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({categories:[],items:[{id:"1",name:"Movie"}],total:1,page:1,hasMore:false})
    .mockResolvedValueOnce({item:{id:"1",name:"Movie"},description:"own content",lines:[{name:"Cloud",episodes:[{name:"E1",playable:true}]}]})
    .mockResolvedValueOnce({url:"https://example.org/video.mp4",name:"E1",lineName:"Cloud",headers:{Referer:"https://example.org/"},danmaku:[{name:"弹幕",url:"https://example.org/dm.xml"}],subtitles:[],skipSegments:[{type:"opening",startMs:0,endMs:15250}]});
  render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByText("加载订阅"));
  const cloud=await screen.findByRole("button",{name:"Cloud"});
  expect((screen.getByRole("button",{name:/Android/}) as HTMLButtonElement).disabled).toBe(true);
  fireEvent.click(cloud);fireEvent.click(await screen.findByText("Movie"));
  fireEvent.click(await screen.findByText("E1"));
  await waitFor(()=>expect(onPlay.mock.calls[0]?.[0]).toEqual(expect.objectContaining({url:"https://example.org/video.mp4",danmaku:[{name:"弹幕",url:"https://example.org/dm.xml"}],skipSegments:[{type:"opening",startMs:0,endMs:15250}]})));
  expect(request.mock.calls[1][1]).toEqual(expect.objectContaining({content:doc.content,url:doc.url,siteKey:"cloud"}));
});
it("cloud navigation keeps tokens in requests and disconnect clears credentials",async()=>{
  request.mockResolvedValueOnce({path:"/",entries:[{name:"Series",directory:true,size:0}],page:1,hasMore:false})
    .mockResolvedValueOnce({path:"/Series",entries:[{name:"E1.mp4",directory:false,size:100}],page:1,hasMore:false})
    .mockResolvedValueOnce({url:"https://example.org/E1.mp4",name:"E1.mp4",headers:{}});
  const onPlay=vi.fn();render(<CloudBrowser onPlay={onPlay}/>);
  fireEvent.change(screen.getByLabelText("网盘服务地址"),{target:{value:"https://openlist.example/"}});
  fireEvent.change(screen.getByLabelText("网盘访问令牌"),{target:{value:"secret-own-token"}});
  fireEvent.click(screen.getByText("打开网盘"));
  fireEvent.click(await screen.findByText(/Series/));
  fireEvent.click(await screen.findByText(/E1.mp4/));
  await waitFor(()=>expect(onPlay).toHaveBeenCalled());
  expect(request.mock.calls[2][1]).toEqual(expect.objectContaining({path:"/Series/E1.mp4",token:"secret-own-token"}));
  expect(window.localStorage.length).toBe(0);
  fireEvent.click(screen.getByText("断开并清除凭据"));
  expect((screen.getByLabelText("网盘访问令牌") as HTMLInputElement).value).toBe("");
});
it("a canceled subscription response cannot replace current state",async()=>{
  let resolve!:(value:unknown)=>void;
  request.mockImplementationOnce(()=>new Promise(r=>{resolve=r;}));
  render(<SubscriptionBrowser onPlay={()=>{}}/>);
  fireEvent.click(screen.getByText("加载订阅"));fireEvent.click(screen.getByText("取消请求"));
  resolve(doc);await new Promise(r=>setTimeout(r,0));
  expect(screen.queryByRole("button",{name:"Cloud"})).toBeNull();
});
it("applies original filter init, retains chosen values for pagination and resets at category changes",async()=>{
  const definitions={movie:[{key:"area",name:"地区",init:"cn",value:[{n:"全部",v:""},{n:"中国",v:"cn"},{n:"美国",v:"us"}]}],series:[{key:"sort",name:"排序",value:[{n:"默认",v:""},{n:"最新",v:"time"}]}]};
  request.mockImplementation(async(path,body)=>{
    if(path.endsWith("/load"))return doc;
    const r=body as {page?:number};
    return {categories:[{id:"movie",name:"电影"},{id:"series",name:"剧集"}],items:[],total:30,page:r.page||1,pageSize:10,hasMore:true,provider:"cloud",filters:path.endsWith("/home")?definitions:{}};
  });
  render(<SubscriptionBrowser onPlay={()=>{}}/>);
  fireEvent.click(screen.getByText("加载订阅"));fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:"电影"}));
  const area=await screen.findByLabelText("筛选：地区");expect((area as HTMLSelectElement).value).toBe("cn");
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({categoryId:"movie",filters:{area:"cn"}}));
  fireEvent.change(area,{target:{value:"us"}});
  expect(screen.getByRole("status").textContent).toContain("筛选尚未应用");
  // Moving to page 2 must use the committed China filter, not the unsubmitted US draft.
  fireEvent.click(screen.getByRole("button",{name:"下一页"}));
  await waitFor(()=>expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:2,filters:{area:"cn"}})));
  await waitFor(()=>expect((screen.getByLabelText("筛选：地区") as HTMLSelectElement).value).toBe("us"));
  fireEvent.click(screen.getByRole("button",{name:"应用筛选"}));
  await waitFor(()=>expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:1,filters:{area:"us"}})));
  await waitFor(()=>expect((screen.getByRole("button",{name:"下一页"}) as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(screen.getByRole("button",{name:"下一页"}));
  await waitFor(()=>expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:2,filters:{area:"us"}})));
  await waitFor(()=>expect((screen.getByRole("button",{name:"剧集"}) as HTMLButtonElement).disabled).toBe(false));fireEvent.click(screen.getByRole("button",{name:"剧集"}));
  await screen.findByLabelText("筛选：排序");expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:1,categoryId:"series",filters:{sort:""}}));
});
it("uses a bearer header argument and explicitly bypasses cached searches on refresh",async()=>{
  const session={token:"x".repeat(43),user:{id:"u",username:"own"},device:{id:"d",name:"Web",createdAt:1,expiresAt:Date.now()+600000,current:true}};
  request.mockImplementation(async(path,body)=>path.endsWith("/load")?doc:{categories:[],items:[],total:0,page:(body as {page?:number}).page||1,hasMore:false});
  render(<SubscriptionBrowser session={session} onPlay={()=>{}}/>);
  fireEvent.click(screen.getByText("加载订阅"));fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  await waitFor(()=>expect((screen.getByRole("button",{name:"Cloud"}) as HTMLButtonElement).disabled).toBe(false));
  fireEvent.change(screen.getByLabelText("搜索订阅站点"),{target:{value:"owned query"}});fireEvent.click(screen.getByText("当前站点搜索"));
  const refresh=await screen.findByText("刷新搜索结果");await waitFor(()=>expect((refresh as HTMLButtonElement).disabled).toBe(false));fireEvent.click(refresh);
  await waitFor(()=>expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({bypassCache:true,query:"owned query"})));
  expect(request.mock.calls.at(-1)?.[3]).toBe(session.token);
});

it("cross-site search preserves distinct source IDs, searches a second page and reports partial failures",async()=>{
  const second={...doc.sites[0],key:"other",name:"Other"};
  const sources={...doc,sites:[doc.sites[0],second]};
  request.mockImplementation(async(path,body)=>{
    if(path.endsWith("/load"))return sources;
    const query=body as {siteKey:string;page:number};
    if(query.siteKey==="other")throw new Error("private upstream token");
    if(query.page===1)return {categories:[],items:[{id:"same",name:"First"}],total:2,page:1,hasMore:true};
    return {categories:[],items:[{id:"same",name:"Duplicate"},{id:"next",name:"Second"}],total:2,page:2,hasMore:false};
  });
  render(<SubscriptionBrowser onPlay={()=>{}}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  await screen.findByRole("button",{name:"Cloud"});
  fireEvent.change(screen.getByLabelText("搜索订阅站点"),{target:{value:"owned"}});
  fireEvent.click(screen.getByText("跨站搜索"));
  await screen.findByText("First");
  expect(screen.getByText("Second")).toBeTruthy();
  expect(screen.queryByText("Duplicate")).toBeNull();
  expect(screen.getByRole("alert").textContent).toContain("Other");
  expect(screen.getByRole("alert").textContent).not.toContain("private upstream token");
  expect(request.mock.calls.some(([path,body])=>path.endsWith("/search")&&(body as {page:number}).page===2)).toBe(true);
});

it("retries only the failed provider with the submitted keyword, not an edited draft", async () => {
  const sources = {...doc, sites:[doc.sites[0], {...doc.sites[0], key:"backup", name:"Backup"}]};
  let backupCalls = 0;
  request.mockImplementation(async (path, body) => {
    if (path.endsWith("/load")) return sources;
    const {siteKey} = body as {siteKey:string};
    if (siteKey === "backup" && ++backupCalls === 1) throw new Error("upstream unavailable");
    return {items:[{id:"series",name:siteKey === "backup" ? "Recovered title" : "Original title"}],hasMore:false};
  });
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  await screen.findByRole("button", {name:"Backup"});
  const input = screen.getByLabelText("搜索订阅站点");
  fireEvent.change(input, {target:{value:"original keyword"}});
  fireEvent.click(screen.getByText("跨站搜索"));
  await screen.findByText("Original title");
  fireEvent.change(input, {target:{value:"edited draft"}});
  fireEvent.click(screen.getByRole("button", {name:"重试失败站点"}));
  await screen.findByText("Recovered title");
  expect(screen.getByText("Original title")).toBeTruthy();
  expect(screen.queryByRole("button", {name:"重试失败站点"})).toBeNull();
  expect(screen.queryByRole("alert")).toBeNull();
  const searches = request.mock.calls.filter(([route]) => route.endsWith("/search"));
  expect(searches).toHaveLength(3);
  expect(searches.at(-1)?.[1]).toEqual(expect.objectContaining({siteKey:"backup", query:"original keyword", page:1}));
});

it("discards a late retry when the signed-in session changes", async () => {
  let complete!: (value: unknown) => void;
  request.mockResolvedValueOnce(doc)
    .mockRejectedValueOnce(new Error("upstream unavailable"))
    .mockImplementationOnce(() => new Promise(resolve => { complete = resolve; }));
  const session = {token:"a".repeat(43),user:{id:"u",username:"own"},device:{id:"d",name:"Web",createdAt:1,expiresAt:9999999999999,current:true}};
  const view = render(<SubscriptionBrowser session={session} onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  await screen.findByRole("button", {name:"Cloud"});
  fireEvent.change(screen.getByLabelText("搜索订阅站点"), {target:{value:"owned"}});
  fireEvent.click(screen.getByText("跨站搜索"));
  fireEvent.click(await screen.findByRole("button", {name:"重试失败站点"}));
  const signal = request.mock.calls.at(-1)?.[2];
  view.rerender(<SubscriptionBrowser session={null} onPlay={vi.fn()}/>);
  expect(signal?.aborted).toBe(true);
  await act(async () => complete({items:[{id:"late",name:"Old session result"}],hasMore:false}));
  expect(screen.queryByText("Old session result")).toBeNull();
  expect(screen.queryByRole("button", {name:"重试失败站点"})).toBeNull();
});

it("filters already-loaded cross-site results without fetching and opens duplicate items with their true provider key", async () => {
  const sources = {...doc,sites:[
    {...doc.sites[0],key:"a",name:"Mirror"},
    {...doc.sites[0],key:"b",name:"Mirror"}
  ]};
  request.mockImplementation(async (path, body) => {
    if (path.endsWith("/load")) return sources;
    const {siteKey} = body as {siteKey:string};
    if (path.endsWith("/detail")) return {item:{id:"shared",name:"Source B detail"},lines:[]};
    return {items:[{id:"shared",name:"Café"}, {id:siteKey,name:siteKey === "a" ? "Original" : "Alternative"}],hasMore:false};
  });
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  await screen.findByText("加载订阅", {selector:"button:not([disabled])"});
  fireEvent.change(screen.getByLabelText("搜索订阅站点"),{target:{value:"submitted"}});
  fireEvent.click(screen.getByRole("button",{name:"跨站搜索"}));
  await screen.findByText("显示 4 / 4 条。");

  const provider = screen.getByLabelText("结果站点");
  expect(screen.getByRole("option",{name:"Mirror · a"})).toBeTruthy();
  expect(screen.getByRole("option",{name:"Mirror · b"})).toBeTruthy();
  fireEvent.change(provider,{target:{value:"b"}});
  expect(screen.queryByText("Original")).toBeNull();
  expect(screen.getByText("Alternative")).toBeTruthy();
  const filter = screen.getByLabelText("筛选已加载的跨站结果");
  fireEvent.change(filter,{target:{value:"absent"}});
  expect(screen.getByText(/没有符合当前筛选/)).toBeTruthy();
  fireEvent.change(filter,{target:{value:" CAFE "}});
  expect(screen.getByText("显示 1 / 4 条。")).toBeTruthy();
  expect(request.mock.calls.filter(([path])=>path.endsWith("/search"))).toHaveLength(2);
  fireEvent.click(screen.getByText("Café"));
  await screen.findByText("Source B detail");
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({siteKey:"b",vodId:"shared"}));
});

it("distinguishes an empty completed cross-site search from failures and clears it on a new search", async () => {
  let recovered = false;
  request.mockImplementation(async (path, body) => {
    if (path.endsWith("/load")) return doc;
    const {query} = body as {query:string};
    if (query === "initial" && !recovered) throw new Error("upstream unavailable");
    return {items:[],hasMore:false};
  });
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  await screen.findByRole("button",{name:"Cloud"});
  const query = screen.getByLabelText("搜索订阅站点");
  fireEvent.change(query,{target:{value:"initial"}});
  fireEvent.click(screen.getByRole("button",{name:"跨站搜索"}));
  await screen.findByText("所有已请求的站点搜索失败，请重试失败站点。");
  recovered = true;
  fireEvent.click(screen.getByRole("button",{name:"重试失败站点"}));
  await screen.findByText("已加载的站点结果中未找到匹配项。");
  expect(screen.queryByRole("button",{name:"重试失败站点"})).toBeNull();

  let finish!: (page:unknown)=>void;
  request.mockImplementationOnce(()=>new Promise(resolve=>{finish=resolve;}));
  fireEvent.change(query,{target:{value:"new"}});
  fireEvent.click(screen.getByRole("button",{name:"跨站搜索"}));
  expect(screen.queryByText("已加载的站点结果中未找到匹配项。")).toBeNull();
  await act(async ()=>finish({items:[{id:"new",name:"New result"}],hasMore:false}));
  expect(screen.getByText("New result")).toBeTruthy();
  expect((screen.getByLabelText("筛选已加载的跨站结果") as HTMLInputElement).value).toBe("");
});

it("renders FongMi type-4 action web result as an opt-in isolated link, not raw JSON",async()=>{
  const onPlay=vi.fn();
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({categories:[],items:[{id:"login",name:"Login",action:"https://example.org/action"}],page:1,hasMore:false,filters:{}})
    .mockResolvedValueOnce({msg:"<script>untrusted</script>",web:{url:"https://example.org/login",mode:"view",cookie:[{keys:["sid"]}]}});
  const {container}=render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByText("Login"));
  const link=await screen.findByRole("link",{name:"在外部浏览器打开站点网页"});
  expect(link.getAttribute("href")).toBe("https://example.org/login");
  expect(link.getAttribute("target")).toBe("_blank");
  expect(link.getAttribute("rel")).toBe("noopener noreferrer");
  expect(container.querySelector("script")).toBeNull();
  expect(screen.getByRole("status").textContent).toContain("<script>untrusted</script>");
  expect(screen.getByRole("status").textContent).toContain("不同步凭据");
  expect(onPlay).not.toHaveBeenCalled();
  expect(screen.queryByRole("img",{name:"站点网页二维码"})).toBeNull();
  fireEvent.click(screen.getByRole("button",{name:"显示站点二维码"}));
  const qr = screen.getByRole("img",{name:"站点网页二维码"});
  expect(qr.querySelector("path")?.getAttribute("d")).toMatch(/^M\d+ \d+h\d+v1h-\d+z/);
  expect(screen.getByText("example.org", {exact:true})).toBeTruthy();
  expect(request).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByRole("button",{name:"隐藏站点二维码"}));
  expect(screen.queryByRole("img",{name:"站点网页二维码"})).toBeNull();
  fireEvent.click(screen.getByRole("button",{name:"显示站点二维码"}));
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({siteKey:"cloud",action:"https://example.org/action"}));
  fireEvent.click(screen.getByRole("button",{name:"Cloud"}));
  expect(screen.queryByRole("link",{name:"在外部浏览器打开站点网页"})).toBeNull();
  expect(screen.queryByRole("button",{name:"完成网页操作后重新请求"})).toBeNull();
  expect(screen.queryByRole("img",{name:"站点网页二维码"})).toBeNull();
});

it("opens a compact subscription sign-in action only via its isolated link", async () => {
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({categories:[],items:[{id:"login",name:"Compact login",action:"https://example.org/action"}],page:1})
    .mockResolvedValueOnce({msg:"请登录",web:"https://login.example.org/verify?state=owned"})
    .mockResolvedValueOnce({msg:"请继续登录",web:"https://login.example.org/verify?state=owned"});
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:"Compact login"}));
  const link = await screen.findByRole("link",{name:"在外部浏览器打开站点网页"});
  expect(link.getAttribute("href")).toBe("https://login.example.org/verify?state=owned");
  expect(link.getAttribute("rel")).toBe("noopener noreferrer");
  expect(window.location.hostname).not.toBe("login.example.org");
  expect(screen.getByText("请登录")).toBeTruthy();
  expect(request).toHaveBeenCalledTimes(3);
  fireEvent.click(screen.getByRole("button",{name:"显示站点二维码"}));
  expect(screen.getByRole("img",{name:"站点网页二维码"})).toBeTruthy();
  fireEvent.click(screen.getByRole("button",{name:"完成网页操作后重新请求"}));
  await screen.findByText("请继续登录");
  expect(screen.queryByRole("img",{name:"站点网页二维码"})).toBeNull();
  expect(screen.getByRole("button",{name:"显示站点二维码"})).toBeTruthy();
});
it("manually retries the same cross-site action without forwarding external login information", async () => {
  const other = {...doc.sites[0], key:"other", name:"Other"};
  const sources = {...doc, sites:[doc.sites[0], other]};
  const login = {id:"login", name:"Other login", action:"https://example.org/action"};
  request.mockImplementation(async (path, body) => {
    if (path.endsWith("/load")) return sources;
    if (path.endsWith("/search"))
      return {categories:[], items:(body as {siteKey:string}).siteKey === "other" ? [login] : [], total:1, page:1, hasMore:false};
    return request.mock.calls.filter(([route]) => route.endsWith("/action")).length === 1
      ? {msg:"请操作", web:"https://login.example.org/verify?state=local"} : {msg:"站点已回应"};
  });
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  await screen.findByRole("button", {name:"Other"});
  fireEvent.change(screen.getByLabelText("搜索订阅站点"), {target:{value:"login"}});
  fireEvent.click(screen.getByText("跨站搜索"));
  fireEvent.click(await screen.findByRole("button", {name:/Other login/}));
  const retry = await screen.findByRole("button", {name:"完成网页操作后重新请求"});
  expect(request.mock.calls.filter(([route]) => route.endsWith("/action"))).toHaveLength(1);
  fireEvent.click(retry);
  await screen.findByText("站点已回应");
  expect(screen.queryByRole("button", {name:"完成网页操作后重新请求"})).toBeNull();
  const payloads = request.mock.calls.filter(([route]) => route.endsWith("/action")).map(([,body]) => body);
  expect(payloads).toEqual(Array(2).fill({content:doc.content,url:doc.url,siteKey:"other",action:login.action}));
});

it("keeps the original site action available when a manual retry fails", async () => {
  const action = "https://example.org/action";
  let authorizedByProvider = false;
  request.mockImplementation(async (path) => {
    if (path.endsWith("/load")) return doc;
    if (path.endsWith("/home")) return {categories:[],items:[{id:"login",name:"Owned login",action}],page:1};
    if (request.mock.calls.filter(([route]) => route.endsWith("/action")).length === 1)
      return {msg:"Open the owned site",web:"https://login.example.org/verify"};
    if (!authorizedByProvider) throw new Error("Provider not ready yet");
    return {msg:"Provider confirmed operation"};
  });
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned login"}));
  const retry = () => screen.findByRole("button",{name:"完成网页操作后重新请求"});
  fireEvent.click(await retry());
  expect((await screen.findByRole("alert")).textContent).toBe("Provider not ready yet");
  expect(screen.getByRole("link",{name:"在外部浏览器打开站点网页"}).getAttribute("href"))
    .toBe("https://login.example.org/verify");
  expect(request.mock.calls.filter(([route])=>route.endsWith("/action"))).toHaveLength(2);
  authorizedByProvider = true;
  fireEvent.click(await retry());
  await screen.findByText("Provider confirmed operation");
  expect(screen.queryByRole("alert")).toBeNull();
  expect(screen.queryByRole("button",{name:"完成网页操作后重新请求"})).toBeNull();
  expect(request.mock.calls.filter(([route])=>route.endsWith("/action")).map(([,body])=>body))
    .toEqual(Array(3).fill({content:doc.content,url:doc.url,siteKey:"cloud",action}));
});

it("does not restore the previous link if a pending manual retry is canceled", async () => {
  let fail!: (error: Error) => void;
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({items:[{id:"own",name:"Owned login",action:"https://example.org/action"}],categories:[],page:1})
    .mockResolvedValueOnce({web:"https://login.example.org/verify"})
    .mockImplementationOnce(() => new Promise((_, reject) => { fail = reject; }));
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned login"}));
  fireEvent.click(await screen.findByRole("button",{name:"完成网页操作后重新请求"}));
  const signal = request.mock.calls.at(-1)?.[2];
  fireEvent.click(screen.getByRole("button",{name:"取消请求"}));
  expect(signal?.aborted).toBe(true);
  await act(async () => fail(new Error("Late failure")));
  expect(screen.queryByRole("status")).toBeNull();
  expect(screen.queryByRole("alert")).toBeNull();
});

it("does not render unsafe action links or restore canceled action results",async()=>{
  let finish!: (result:unknown)=>void;
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({categories:[],items:[{id:"bad",name:"Bad",action:"https://example.org/action"}],page:1,hasMore:false,filters:{}})
    .mockResolvedValueOnce({web:{url:"javascript:alert(1)"}})
    .mockImplementationOnce(()=>new Promise(r=>{finish=r;}));
  render(<SubscriptionBrowser onPlay={()=>{}}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByText("Bad"));
  expect((await screen.findByRole("status")).textContent).toContain("不安全的网址");
  expect(screen.queryByRole("link",{name:"在外部浏览器打开站点网页"})).toBeNull();
  fireEvent.click(screen.getByText("Bad"));
  fireEvent.click(await screen.findByText("取消请求"));
  finish({web:{url:"https://example.org/late"}});
  await new Promise(r=>setTimeout(r,0));
  expect(screen.queryByRole("link",{name:"在外部浏览器打开站点网页"})).toBeNull();
});

it("filters and reverses episode display without changing playback indices or direction", async () => {
  const item = {id:"episode-test",name:"Episodes fixture"};
  const episode = (name: string, playable = true) => ({name, playable});
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({categories:[],items:[item],total:1,page:1,hasMore:false})
    .mockResolvedValueOnce({item,lines:[
      {name:"Main line",episodes:[episode("First"),episode("Unavailable",false),episode("Third"),episode("Fourth")]},
      {name:"Other line",episodes:[episode("Other first"),episode("Other second")]},
      {name:"Single line",episodes:[episode("Bonus")]}
    ]})
    .mockResolvedValueOnce({url:"https://example.org/fourth.mp4",name:"Fourth",lineName:"Main line"})
    .mockResolvedValueOnce({url:"https://example.org/third.mp4",name:"Third",lineName:"Main line"})
    .mockResolvedValueOnce({url:"https://example.org/first.mp4",name:"First",lineName:"Main line"});
  const onPlay = vi.fn();
  render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:item.name}));
  const unavailable = await screen.findByRole<HTMLButtonElement>("button",{name:"Unavailable"});
  expect(unavailable.disabled).toBe(true);
  const previous = screen.getByRole<HTMLButtonElement>("button",{name:"上一集"});
  const next = screen.getByRole<HTMLButtonElement>("button",{name:"下一集"});
  expect(previous.disabled).toBe(true);
  fireEvent.click(screen.getByLabelText("倒序显示剧集"));
  const names = screen.getAllByRole("button").map(e=>e.textContent);
  expect(names.indexOf("Fourth")).toBeLessThan(names.indexOf("First"));
  fireEvent.change(screen.getByLabelText("筛选剧集"), {target:{value:" FOUR "}});
  expect(screen.queryByRole("button",{name:"Third"})).toBeNull();
  fireEvent.click(screen.getByRole("button",{name:"Fourth"}));
  await waitFor(()=>expect(previous.disabled).toBe(false));
  expect(next.disabled).toBe(true);
  fireEvent.click(previous);
  await waitFor(()=>expect(next.disabled).toBe(false));
  fireEvent.click(previous);
  await waitFor(()=>expect(previous.disabled).toBe(true));
  expect(request.mock.calls.slice(3).map(([,body])=>(body as {episodeIndex:number}).episodeIndex)).toEqual([3,2,0]);
  await waitFor(()=>expect(onPlay).toHaveBeenCalledTimes(3));
  fireEvent.click(screen.getByRole("button",{name:"Other line"}));
  expect(next.disabled).toBe(true);
  expect(screen.getByRole("status").textContent).toContain("没有符合");
  fireEvent.click(screen.getByRole("button",{name:"Single line"}));
  expect(screen.queryByRole("button",{name:"Bonus"})).toBeNull();
  expect(screen.queryByRole("button",{name:"下一集"})).toBeNull();
  fireEvent.change(screen.getByLabelText("筛选剧集"), {target:{value:""}});
  expect(screen.getByRole("button",{name:"Bonus"})).toBeTruthy();
});

it("reverses playback navigation separately from display and resets it on title change", async () => {
  const first = {id:"reverse",name:"Reverse fixture"};
  const second = {id:"fresh",name:"Fresh fixture"};
  const lines = [{name:"Main line",episodes:[
    {name:"Alpha",playable:true}, {name:"Unavailable",playable:false}, {name:"Omega",playable:true}
  ]}];
  request.mockResolvedValueOnce(doc)
    .mockResolvedValueOnce({categories:[],items:[first,second],total:2,page:1,hasMore:false})
    .mockResolvedValueOnce({item:first,lines})
    .mockResolvedValueOnce({url:"https://example.org/omega.mp4",name:"Omega",lineName:"Main line"})
    .mockResolvedValueOnce({url:"https://example.org/alpha.mp4",name:"Alpha",lineName:"Main line"})
    .mockResolvedValueOnce({url:"https://example.org/omega.mp4",name:"Omega",lineName:"Main line"})
    .mockResolvedValueOnce({item:second,lines});
  const onPlay = vi.fn();
  render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.change(screen.getByLabelText("订阅配置"),{target:{value:'{"sites":[]}'}});
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:first.name}));
  const reverse = await screen.findByRole<HTMLInputElement>("checkbox",{name:"按倒序播放剧集"});
  expect(reverse.checked).toBe(false);
  fireEvent.click(reverse);
  expect(screen.getByRole<HTMLInputElement>("checkbox",{name:"倒序显示剧集"}).checked).toBe(false);
  const names = screen.getAllByRole("button").map(node=>node.textContent);
  expect(names.indexOf("Alpha")).toBeLessThan(names.indexOf("Omega"));

  const prev = screen.getByRole<HTMLButtonElement>("button",{name:"上一集"});
  const next = screen.getByRole<HTMLButtonElement>("button",{name:"下一集"});
  fireEvent.click(screen.getByRole("button",{name:"Omega"}));
  await waitFor(()=>expect(next.disabled).toBe(false));
  expect(prev.disabled).toBe(true);
  fireEvent.click(next);
  await waitFor(()=>expect(prev.disabled).toBe(false));
  expect(next.disabled).toBe(true);
  fireEvent.click(prev);
  await waitFor(()=>expect(onPlay).toHaveBeenCalledTimes(3));
  expect(request.mock.calls.slice(3,6).map(([,body])=>(body as {episodeIndex:number}).episodeIndex)).toEqual([2,0,2]);

  fireEvent.click(screen.getByRole("button",{name:second.name}));
  await screen.findByRole("heading",{name:second.name});
  expect(screen.getByRole<HTMLInputElement>("checkbox",{name:"按倒序播放剧集"}).checked).toBe(false);
});

it("jumps directly to a category page without applying draft filters or exceeding the API limit", async () => {
  const filters = {movies: [{key:"area", name:"地区", init:"cn", value:[{n:"中国",v:"cn"},{n:"美国",v:"us"}]}]};
  request.mockImplementation(async (path, body) => {
    if (path.endsWith("/load")) return doc;
    return {categories:[{id:"movies",name:"电影"}],items:[],page:(body as {page:number}).page,hasMore:true,filters};
  });
  render(<SubscriptionBrowser onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  const movies = await screen.findByRole("button",{name:"电影"});
  expect(screen.queryByLabelText("跳转页码")).toBeNull();
  fireEvent.click(movies);
  fireEvent.change(await screen.findByLabelText("筛选：地区"),{target:{value:"us"}});
  fireEvent.change(screen.getByLabelText("搜索订阅站点"), {target:{value:"unrelated draft"}});
  const input = screen.getByLabelText("跳转页码") as HTMLInputElement;
  const submit = screen.getByRole("button",{name:"跳转"}) as HTMLButtonElement;
  expect(input.value).toBe("1");
  for (const value of ["00001", "0", "1e2", "1.2", "1001", "１２", "-1", ""]) {
    fireEvent.change(input,{target:{value}});
    expect(submit.disabled).toBe(true);
    fireEvent.submit(submit.form!);
  }
  expect(request).toHaveBeenCalledTimes(3);
  fireEvent.change(input,{target:{value:" 1000 "}});
  expect(submit.disabled).toBe(false);
  fireEvent.submit(submit.form!);
  await screen.findByText("第 1000 页");
  expect(request.mock.calls.at(-1)?.[0]).toBe("/api/v1/subscriptions/category");
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:1000,siteKey:"cloud",categoryId:"movies",filters:{area:"cn"}}));
  expect((request.mock.calls.at(-1)?.[1] as {query?:string}).query).toBeUndefined();
  expect((screen.getByLabelText("筛选：地区") as HTMLSelectElement).value).toBe("us");
  expect((screen.getByRole("button",{name:"下一页"}) as HTMLButtonElement).disabled).toBe(true);
  fireEvent.change(input,{target:{value:"1"}});
  fireEvent.click(submit);
  await screen.findByText("第 1 页");
  expect((screen.getByLabelText("筛选：地区") as HTMLSelectElement).value).toBe("us");
});

it("uses the last submitted search for jumping, paging and refresh until a new search is explicitly submitted", async () => {
  const session={token:"x".repeat(43),user:{id:"u",username:"own"},device:{id:"d",name:"Web",createdAt:1,expiresAt:Date.now()+600000,current:true}};
  request.mockImplementation(async (path, body) => path.endsWith("/load") ? doc :
    {categories:[],items:[],page:(body as {page:number}).page,hasMore:true});
  render(<SubscriptionBrowser session={session} onPlay={vi.fn()}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  const search = screen.getByLabelText("搜索订阅站点");
  const execute = screen.getByRole("button",{name:"当前站点搜索"});
  fireEvent.change(search,{target:{value:"original"}});
  await waitFor(() => expect((execute as HTMLButtonElement).disabled).toBe(false));
  fireEvent.click(execute);
  const pageInput = await screen.findByLabelText("跳转页码");
  fireEvent.change(search,{target:{value:"different draft"}});
  fireEvent.change(pageInput,{target:{value:"7"}});
  fireEvent.click(screen.getByRole("button",{name:"跳转"}));
  await screen.findByText("第 7 页");
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:7,siteKey:"cloud",query:"original"}));
  fireEvent.click(screen.getByRole("button",{name:"下一页"}));
  await screen.findByText("第 8 页");
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:8,query:"original"}));
  fireEvent.click(screen.getByRole("button",{name:"刷新搜索结果"}));
  await waitFor(() => expect((execute as HTMLButtonElement).disabled).toBe(false));
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:8,query:"original",bypassCache:true}));
  fireEvent.click(execute);
  await screen.findByText("第 1 页");
  expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({page:1,query:"different draft",bypassCache:false}));
});

it("finds exact-title alternatives only on eligible other sites, without playing or changing the open detail", async () => {
  const fallback = {...doc.sites[0], key:"backup",name:"Backup"};
  const disabled = {...fallback, key:"disabled",name:"Disabled",quickSearch:false};
  const locked = {...fallback, key:"locked",name:"Locked",changeable:false};
  const sources = {...doc, sites:[...doc.sites,fallback,disabled,locked]};
  request.mockImplementation(async(path,raw)=>{
    if(path.endsWith("/load")) return sources;
    const r=raw as {siteKey:string;vodId?:string};
    if(path.endsWith("/home")) return {categories:[],items:[{id:"shared",name:"Owned Film"}],total:1,page:1,hasMore:false};
    if(path.endsWith("/detail")) return {item:{id:r.vodId,name:"Owned Film"},description:r.siteKey,lines:[]};
    if(path.endsWith("/search")) return {categories:[],items:[
      {id:"shared",name:"Owned Film"}, {id:"other",name:"Owned Film 2"},
      {id:"folder",name:"Owned Film",folder:true},{id:"action",name:"Owned Film",action:"login"}
    ],total:4,page:1,hasMore:false};
    throw new Error("Unexpected request");
  });
  const onPlay=vi.fn();render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:"Owned Film"}));
  fireEvent.click(await screen.findByRole("button",{name:"查找其他同名站源"}));
  // DOM engines differ in the separator between the inline title and source.
  const alternateName = /^Owned Film\s*Backup$/;
  const result=await screen.findByRole("button",{name:alternateName});
  expect(screen.getByRole("heading",{name:"Owned Film"})).toBeTruthy();
  expect(request.mock.calls.filter(([p])=>p.endsWith("/search")).map(([,b])=>b)).toEqual([
    expect.objectContaining({siteKey:"backup",query:"Owned Film",page:1})
  ]);
  expect(screen.queryByText("Owned Film 2")).toBeNull();
  expect(screen.queryAllByRole("button",{name:alternateName})).toHaveLength(1);
  expect(onPlay).not.toHaveBeenCalled();
  fireEvent.click(result);
  await waitFor(()=>expect(request.mock.calls.at(-1)?.[1]).toEqual(expect.objectContaining({siteKey:"backup",vodId:"shared"})));
  expect(onPlay).not.toHaveBeenCalled();
});

it.each([
  {enabled:false,status:502,calls:1,backupFails:false},
  {enabled:true,status:403,calls:1,backupFails:false},
  {enabled:true,status:504,calls:2,backupFails:false},
  {enabled:true,status:502,calls:2,backupFails:true}
])(
  "tries at most one eligible later line only when enabled and resolver status is supported ($enabled/$status)",
  async ({enabled,status,calls,backupFails}) => {
    const requests: number[][] = [];
    const episode = (name: string) => ({name, playable:true});
    const item = {id:"resolver",name:"Owned series"};
    request.mockImplementation(async(path,raw) => {
      if(path.endsWith("/load")) return doc;
      if(path.endsWith("/home")) return {categories:[],items:[item],page:1,hasMore:false};
      if(path.endsWith("/detail")) return {item,lines:[
        {name:"Primary",episodes:[episode("Episode 1")]},
        {name:"Ambiguous",episodes:[episode("Episode 1"),episode("Episode 1")]},
        {name:"Backup",episodes:[episode("Episode 2"),episode("Episode 1")]},
        {name:"Never attempt",episodes:[episode("Episode 1")]},
      ]};
      const body=raw as {lineIndex:number;episodeIndex:number};
      requests.push([body.lineIndex,body.episodeIndex]);
      if(body.lineIndex===0) throw new RequestJsonError(status,"Original resolver rejected");
      if(backupFails) throw new RequestJsonError(502,"Backup resolver rejected");
      return {url:"https://example.org/alternate.mp4",name:"Episode 1",lineName:"Backup"};
    });
    const onPlay=vi.fn();
    render(<SubscriptionBrowser onPlay={onPlay}/>);
    fireEvent.click(screen.getByText("加载订阅"));
    fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
    fireEvent.click(await screen.findByRole("button",{name:"Owned series"}));
    const fallback=await screen.findByRole("checkbox",{name:"解析失败时尝试下一条线路"}) as HTMLInputElement;
    expect(fallback.checked).toBe(false);
    if(enabled) fireEvent.click(fallback);
    fireEvent.click(screen.getByRole("button",{name:"Episode 1"}));
    if(backupFails) {
      await screen.findByText("Backup resolver rejected");
      expect(requests).toEqual([[0,0],[2,1]]);
      expect(onPlay).not.toHaveBeenCalled();
    } else if(calls===2) {
      await screen.findByText("原线路解析失败，已切换到：Backup");
      expect(requests).toEqual([[0,0],[2,1]]);
      expect(screen.getByRole("button",{name:"Backup",pressed:true})).toBeTruthy();
      expect(onPlay.mock.calls[0]?.[0]).toMatchObject({url:"https://example.org/alternate.mp4"});
    } else {
      await screen.findByText("Original resolver rejected");
      expect(requests).toEqual([[0,0]]);
      expect(onPlay).not.toHaveBeenCalled();
    }
  }
);

it.each([false, true])("automatic next episode honors a later fallback toggle (enabled now: %s)", async enabledNow => {
  const title = {id:"follow-up",name:"Owned continuing title"};
  const attempts: number[][] = [];
  const episodes = [1,2].map(number => ({name:"Episode " + number,playable:true}));
  request.mockImplementation(async (path, raw) => {
    if(path.endsWith("/load")) return doc;
    if(path.endsWith("/home")) return {categories:[],items:[title],page:1,hasMore:false};
    if(path.endsWith("/detail")) return {item:title,lines:[
      {name:"Primary",episodes},{name:"Backup",episodes}
    ]};
    const r=raw as {lineIndex:number;episodeIndex:number};
    attempts.push([r.lineIndex,r.episodeIndex]);
    if(r.lineIndex===0 && r.episodeIndex===1) throw new RequestJsonError(502,"Next episode unavailable");
    return {url:"https://example.org/episode-" + r.episodeIndex + ".mp4",name:episodes[r.episodeIndex].name,lineName:"Line"};
  });
  const onPlay = vi.fn();
  render(<SubscriptionBrowser onPlay={onPlay}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:title.name}));
  const checkbox=await screen.findByRole("checkbox",{name:"解析失败时尝试下一条线路"}) as HTMLInputElement;
  if(!enabledNow) fireEvent.click(checkbox); // Start with the opposite setting.
  fireEvent.click(screen.getByRole("button",{name:"Episode 1"}));
  await waitFor(()=>expect(onPlay).toHaveBeenCalledTimes(1));
  fireEvent.click(checkbox);
  expect(checkbox.checked).toBe(enabledNow);
  const continuation=onPlay.mock.calls[0][2];
  await act(async () => continuation.onEnded(new AbortController().signal));
  if(enabledNow) {
    await screen.findByText("原线路解析失败，已切换到：Backup");
    expect(onPlay).toHaveBeenCalledTimes(2);
    expect(attempts).toEqual([[0,0],[0,1],[1,1]]);
  } else {
    await screen.findByText("Next episode unavailable");
    expect(onPlay).toHaveBeenCalledTimes(1);
    expect(attempts).toEqual([[0,0],[0,1]]);
  }
});

it("passes live-source timezone metadata without requiring an XMLTV URL", async () => {
  const channels = [{name: "TV", url: "https://example.org/live.m3u8", group: "Live"}];
  request.mockResolvedValueOnce({...doc, liveCount: 1})
    .mockResolvedValueOnce({channels, warnings: [], epgTimeZoneSuggestion: "Asia/Shanghai"});
  const onImport = vi.fn();
  render(<SubscriptionBrowser onPlay={vi.fn()} onImport={onImport}/>);
  fireEvent.change(screen.getByLabelText("订阅配置"), {target: {value: doc.content}});
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button", {name: "导入直播源 1"}));
  await waitFor(() => expect(onImport).toHaveBeenCalledWith(channels, undefined, "Asia/Shanghai"));
});

it.each([false, true])("replays the current owned episode at zero while keeping quality (explicit quality: %s)", async withQuality => {
  const item = {id:"replay-show",name:"Replay fixture title"};
  const episodes = [{name:"Earlier episode",playable:true},{name:"Replay this episode",playable:true}];
  const attempted: {lineIndex:number; episodeIndex:number; quality?: {index:number; name:string}}[] = [];
  const choices = [{index:0,name:"Standard"},{index:1,name:"High"}];
  request.mockImplementation(async (path, raw) => {
    if (path.endsWith("/load")) return doc;
    if (path.endsWith("/home")) return {categories:[],items:[item],page:1,hasMore:false};
    if (path.endsWith("/detail")) return {item,lines:[{name:"Primary",episodes}]};
    const {lineIndex, episodeIndex, quality} = raw as typeof attempted[number];
    attempted.push({lineIndex,episodeIndex,...(quality && {quality})});
    return {url:"https://example.org/fixture.mp4",name:episodes[episodeIndex].name,lineName:"Primary", ...(withQuality && {qualities:choices,selectedQualityIndex:1})};
  });
  const onPlay = vi.fn();
  const owner = new AbortController();
  const getPlaybackOwner = () => owner.signal.aborted ? undefined : {signal:owner.signal, playing:false};
  const view = render(<SubscriptionBrowser onPlay={onPlay} getPlaybackOwner={getPlaybackOwner}/>);
  fireEvent.click(screen.getByText("加载订阅"));
  fireEvent.click(await screen.findByRole("button",{name:"Cloud"}));
  fireEvent.click(await screen.findByRole("button",{name:item.name}));
  const replayLabel = "从头重播当前集";
  const episode = await screen.findByRole("button",{name:episodes[1].name});
  expect(screen.queryByRole("button",{name:replayLabel})).toBeNull();
  fireEvent.click(episode);
  fireEvent.click(await screen.findByRole("button",{name:replayLabel}));
  await waitFor(()=>expect(onPlay).toHaveBeenCalledTimes(2));
  expect(attempted).toEqual([{lineIndex:0,episodeIndex:1},{lineIndex:0,episodeIndex:1,...(withQuality && {quality:choices[1]})}]);
  expect(onPlay.mock.calls[0][2]).toMatchObject({startAutomatically:false});
  expect(onPlay.mock.calls[1][2]).toMatchObject({startAutomatically:true,skipSavedPosition:true,resumeAt:0});
  owner.abort();
  view.rerender(<SubscriptionBrowser onPlay={onPlay} getPlaybackOwner={getPlaybackOwner}/>);
  expect(screen.queryByRole("button",{name:replayLabel})).toBeNull();
  expect(attempted).toHaveLength(2);
});
