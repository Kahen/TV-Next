// @vitest-environment jsdom
import { afterEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import EpgGuide from "./EpgGuide";
import type { Channel } from "./api";

afterEach(() => {
  cleanup();
  vi.unstubAllGlobals();
});

const channel: Channel = {
  name: "News HD",
  group: "News",
  url: "https://example.org/channel.m3u8",
  tvgId: "news.hk"
};

const fakeResponse = {
  generatedAt: "2026-10-20T11:30:00Z",
  until: "2026-10-20T23:30:00Z",
  totalChannels: 1,
  matchedChannels: 1,
  channels: [{
    id: "news.hk",
    name: "News HD",
    matchedChannelId: "news.hk",
    matchType: "id",
    current: {
      start: "2026-10-20T11:00:00Z",
      stop: "2026-10-20T12:00:00Z",
      title: "Current News",
      description: null
    },
    upcoming: []
  }],
  warnings: []
};

describe("XMLTV programme guide UI", () => {
  it("does not fetch until user submits and never plays automatically", async () => {
    const fetchMock = vi.fn(async () => ({
      ok: true,
      json: async () => fakeResponse
    }));
    vi.stubGlobal("fetch", fetchMock);
    const play = vi.fn();
    render(<EpgGuide channels={[channel]} onPlay={play} />);
    expect(fetchMock).not.toHaveBeenCalled();
    fireEvent.change(screen.getByLabelText("XMLTV 内容"), {
      target: { value: "<tv><channel id=\"news.hk\"/></tv>" }
    });
    fireEvent.click(screen.getByRole("button", { name: "解析节目表" }));
    await waitFor(() => expect(screen.getByText("Current News")).toBeTruthy());
    expect(fetchMock).toHaveBeenCalledTimes(1);
    const [path, options] = fetchMock.mock.calls[0] as unknown as [string, RequestInit];
    expect(path).toBe("/api/v1/epg/guide");
    const body = JSON.parse(String(options.body));
    expect(body).not.toHaveProperty("sourceTimeZone");
    expect(body.channels).toEqual([{ id: "news.hk", name: "News HD" }]);
    expect(play).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "播放频道" }));
    expect(play).toHaveBeenCalledWith(channel);
  });

  it("sends a trimmed source timezone only on submit and drops stale results when it changes", async () => {
    let finish!: (value: unknown) => void;
    const fetchMock = vi.fn((_path: string, _options: RequestInit) => new Promise(resolve => { finish = resolve; }));
    vi.stubGlobal("fetch", fetchMock);
    render(<EpgGuide channels={[channel]} onPlay={vi.fn()} />);
    fireEvent.change(screen.getByLabelText("XMLTV 内容"), { target: { value: "<tv/>" } });
    const zone = screen.getByLabelText("节目表来源时区（可选）");
    fireEvent.change(zone, { target: { value: " Asia/Shanghai " } });
    expect(fetchMock).not.toHaveBeenCalled();
    fireEvent.click(screen.getByRole("button", { name: "解析节目表" }));
    expect(JSON.parse(String(fetchMock.mock.calls[0][1].body)).sourceTimeZone).toBe("Asia/Shanghai");
    fireEvent.change(zone, { target: { value: "+09:00" } });
    expect(fetchMock.mock.calls[0][1].signal?.aborted).toBe(true);
    await act(async () => finish({ ok: true, json: async () => fakeResponse }));
    expect(screen.queryByText("Current News")).toBeNull();
  });

  it("rejects missing playlist without making an API call", async () => {
    const fetchMock = vi.fn();
    vi.stubGlobal("fetch", fetchMock);
    render(<EpgGuide channels={[]} onPlay={vi.fn()} />);
    fireEvent.change(screen.getByLabelText("XMLTV 内容"), { target: { value: "<tv/>" } });
    fireEvent.click(screen.getByRole("button", { name: "解析节目表" }));
    expect(await screen.findByRole("alert")).toHaveProperty("textContent",
      "请先在“播放列表”导入含频道的 M3U，再导入相应 XMLTV。");
    expect(fetchMock).not.toHaveBeenCalled();
  });

  it("shows server XML errors without displaying stale programmes", async () => {
    vi.stubGlobal("fetch", vi.fn(async () => ({
      ok: false,
      status: 400,
      json: async () => ({ error: "Invalid or forbidden XMLTV content" })
    })));
    render(<EpgGuide channels={[channel]} onPlay={vi.fn()} />);
    fireEvent.change(screen.getByLabelText("XMLTV 内容"), { target: { value: "<!DOCTYPE tv>" } });
    fireEvent.click(screen.getByRole("button", { name: "解析节目表" }));
    await waitFor(() => expect(screen.getByRole("alert").textContent).toContain("Invalid or forbidden XMLTV"));
    expect(screen.queryByText("Current News")).toBeNull();
  });
});

it("drops a pending guide when playlist channels change before the response", async () => {
  let finish!: (value:unknown)=>void;
  vi.stubGlobal("fetch",vi.fn(()=>new Promise(resolve=>{finish=resolve;})));
  const play=vi.fn();
  const view=render(<EpgGuide channels={[channel]} onPlay={play}/>);
  fireEvent.change(screen.getByLabelText("XMLTV 内容"),{target:{value:"<tv/>"}});
  fireEvent.click(screen.getByRole("button",{name:"解析节目表"}));
  view.rerender(<EpgGuide channels={[{...channel,name:"Other",url:"https://example.org/other.m3u8"}]} onPlay={play}/>);
  finish({ok:true,json:async()=>fakeResponse});
  await new Promise(resolve=>setTimeout(resolve,0));
  expect(screen.queryByText("Current News")).toBeNull();
  expect(screen.queryByRole("button",{name:"播放频道"})).toBeNull();
});

it("invalidates a displayed guide after same-length playlist replacement", async()=>{
  vi.stubGlobal("fetch",vi.fn(async()=>({ok:true,json:async()=>fakeResponse})));
  const play=vi.fn();const view=render(<EpgGuide channels={[channel]} onPlay={play}/>);
  fireEvent.change(screen.getByLabelText("XMLTV 内容"),{target:{value:"<tv/>"}});
  fireEvent.click(screen.getByRole("button",{name:"解析节目表"}));
  await screen.findByText("Current News");
  view.rerender(<EpgGuide channels={[{...channel,name:"Replacement"}]} onPlay={play}/>);
  expect(screen.queryByText("Current News")).toBeNull();expect(play).not.toHaveBeenCalled();
});

it("enforces the pasted XML UTF-8 byte limit",async()=>{
  const fetchMock=vi.fn();vi.stubGlobal("fetch",fetchMock);
  render(<EpgGuide channels={[channel]} onPlay={vi.fn()}/>);
  fireEvent.change(screen.getByLabelText("XMLTV 内容"),{target:{value:"<tv><!--"+"中".repeat(700000)+"--></tv>"}});
  fireEvent.click(screen.getByRole("button",{name:"解析节目表"}));
  expect(await screen.findByRole("alert")).toBeTruthy();expect(fetchMock).not.toHaveBeenCalled();
});

const homeSession={token:"test-token",user:{id:"owner",username:"user"},device:{id:"device",name:"Web",createdAt:0,expiresAt:9999999999999,current:true}};
const savedFeed={id:"feed",name:"Saved feed",url:"https://example.org/guide",intervalMinutes:360,enabled:true,updatedAt:1,nextRefresh:9999999999999,lastError:null,available:true};
const savedGuide={...fakeResponse,channels:[{...fakeResponse.channels[0],current:{...fakeResponse.channels[0].current,title:"Saved programme"}}]};

it.each(["import","edit"])("discards pending saved guide after XML %s",async action=>{
  let finish!:(value:unknown)=>void;
  vi.stubGlobal("fetch",vi.fn(async(path:string)=>{
    if(path.endsWith("/epg/feeds"))return {ok:true,json:async()=>[savedFeed]};
    if(path.includes("/feeds/feed/guide"))return new Promise(resolve=>{finish=resolve;});
    return {ok:true,json:async()=>fakeResponse};
  }));
  render(<EpgGuide channels={[channel]} onPlay={vi.fn()} session={homeSession}/>);
  fireEvent.click(screen.getByRole("button",{name:"读取订阅"}));
  await screen.findByText("Saved feed",{selector:"strong"});
  fireEvent.click(screen.getByRole("button",{name:"显示节目表"}));
  fireEvent.change(screen.getByLabelText("XMLTV 内容"),{target:{value:"<tv/>"}});
  if(action==="import"){
    fireEvent.click(screen.getByRole("button",{name:"解析节目表"}));
    await screen.findByText("Current News");
  }
  await act(async()=>{finish({ok:true,json:async()=>savedGuide});});
  expect(screen.queryByText("Saved programme")).toBeNull();
  if(action==="import")expect(screen.getByText("Current News")).toBeTruthy();
  else expect(screen.queryByRole("button",{name:"播放频道"})).toBeNull();
});

it("discards pending imported guide after a saved guide is requested",async()=>{
  let finish!:(value:unknown)=>void;
  vi.stubGlobal("fetch",vi.fn(async(path:string)=>{
    if(path.endsWith("/epg/feeds"))return {ok:true,json:async()=>[savedFeed]};
    if(path.includes("/feeds/feed/guide"))return {ok:true,json:async()=>savedGuide};
    return new Promise(resolve=>{finish=resolve;});
  }));
  render(<EpgGuide channels={[channel]} onPlay={vi.fn()} session={homeSession}/>);
  fireEvent.click(screen.getByRole("button",{name:"读取订阅"}));
  await screen.findByText("Saved feed",{selector:"strong"});
  fireEvent.change(screen.getByLabelText("XMLTV 内容"),{target:{value:"<tv/>"}});
  fireEvent.click(screen.getByRole("button",{name:"解析节目表"}));
  fireEvent.click(screen.getByRole("button",{name:"显示节目表"}));
  await screen.findByText("Saved programme");
  await act(async()=>{finish({ok:true,json:async()=>fakeResponse});});
  expect(screen.queryByText("Current News")).toBeNull();
  expect(screen.getByText("Saved programme")).toBeTruthy();
});

it("uses the visible source timezone for a saved feed and ignores the previous timezone response", async () => {
  let finish!: (value: unknown) => void;
  const fetchMock = vi.fn(async (path: string, _options: RequestInit) => {
    if (path.endsWith("/epg/feeds")) return { ok: true, json: async () => [savedFeed] };
    return new Promise(resolve => { finish = resolve; });
  });
  vi.stubGlobal("fetch", fetchMock);
  render(<EpgGuide channels={[channel]} onPlay={vi.fn()} session={homeSession} />);
  fireEvent.click(screen.getByRole("button", { name: "读取订阅" }));
  await screen.findByText("Saved feed", { selector: "strong" });
  const zone = screen.getByLabelText("节目表来源时区（可选）");
  fireEvent.change(zone, { target: { value: "+08:00" } });
  fireEvent.click(screen.getByRole("button", { name: "显示节目表" }));
  expect(JSON.parse(String(fetchMock.mock.calls.at(-1)![1].body)).sourceTimeZone).toBe("+08:00");
  fireEvent.change(zone, { target: { value: "" } });
  await act(async () => finish({ ok: true, json: async () => savedGuide }));
  expect(screen.queryByText("Saved programme")).toBeNull();
  fireEvent.click(screen.getByRole("button", { name: "显示节目表" }));
  expect(JSON.parse(String(fetchMock.mock.calls.at(-1)![1].body))).not.toHaveProperty("sourceTimeZone");
  await act(async () => finish({ ok: true, json: async () => savedGuide }));
  expect(screen.getByText("Saved programme")).toBeTruthy();
});

it("only fills the live source timezone on click and clears it on playlist replacement", () => {
  const fetchMock = vi.fn();
  vi.stubGlobal("fetch", fetchMock);
  const onPlay = vi.fn();
  const view = render(<EpgGuide channels={[channel]} onPlay={onPlay} timeZoneSuggestion="+08:00" />);
  const zone = screen.getByLabelText<HTMLInputElement>("节目表来源时区（可选）");
  expect(zone.value).toBe("");
  fireEvent.click(screen.getByRole("button", { name: /填入直播源声明的时区/ }));
  expect(zone.value).toBe("+08:00");
  expect(fetchMock).not.toHaveBeenCalled();
  view.rerender(<EpgGuide channels={[{...channel, name: "Different"}]} onPlay={onPlay} />);
  expect(zone.value).toBe("");
  expect(screen.queryByRole("button", { name: /填入直播源声明的时区/ })).toBeNull();
});
