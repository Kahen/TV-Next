// @vitest-environment jsdom
import { afterEach, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import LiveReplayControls, { createReplayRequestCoordinator, timeshiftRange } from "./LiveReplayControls";
import type { Channel } from "./api";
import { addRecent, emptyLibrary, normalizeLibrary } from "./library";
import { readFileSync } from "node:fs";
import type { LiveTimeshift, LiveCatchup } from "./api";
const golden = JSON.parse(readFileSync("../../fixtures/fongmi-live-replay-golden.json", "utf8")) as {
  now:number;time:number;stop:number;timeshift:LiveTimeshift;catchup:LiveCatchup;liveUrl:string;
};

const session = { token:"owner-token",user:{id:"u",username:"Owner"},device:{id:"d",name:"Web",createdAt:0,expiresAt:9e12,current:true} };
const channel: Channel = { name:"News",group:"Live",url:golden.liveUrl,timeshift:golden.timeshift,catchup:golden.catchup,headers:{Cookie:"private-live"} };
const replay = { path:"/api/v1/home/media/"+"a".repeat(43)+"/0",expiresAt:golden.now+3600000,hls:true,time:0 };
afterEach(() => { cleanup();vi.restoreAllMocks();vi.unstubAllGlobals(); });

it("uses the shared original millisecond range and rejects malformed declarations", () => {
  expect(timeshiftRange(channel,golden.now)).toEqual([golden.time,golden.now]);
  expect(timeshiftRange({...channel,timeshift:{...golden.timeshift,window:-1}},golden.now)).toBeNull();
  expect(timeshiftRange({...channel,timeshift:{...golden.timeshift,start:golden.now}},golden.now)).toBeNull();
});

it("requests an authenticated zero sentinel, validates the capability and retains original channel identity", async () => {
  vi.spyOn(Date,"now").mockReturnValue(golden.now);
  const fetcher=vi.fn(async()=>({ok:true,json:async()=>replay}));vi.stubGlobal("fetch",fetcher);
  const play=vi.fn();render(<LiveReplayControls channel={channel} session={session} onPlay={play}/>);
  fireEvent.click(screen.getByRole("button",{name:"回到直播"}));
  await waitFor(()=>expect(play).toHaveBeenCalledOnce());
  const [path,options]=fetcher.mock.calls[0] as unknown as [string,RequestInit];
  expect(path).toBe("/api/v1/subscriptions/replay");expect(options.headers).toHaveProperty("Authorization","Bearer owner-token");
  const body=JSON.parse(String(options.body));expect(body.time).toBe(0);expect(body.channel.timeshift).toEqual(golden.timeshift);
  expect(play).toHaveBeenCalledWith({...channel,replay,replaySelection:{
    time:0,stop:undefined,timezone:body.timezone,deviceId:session.device.id
  }});
});

it("retains current playback on a provider failure and does not issue requests without a session", async () => {
  vi.spyOn(Date,"now").mockReturnValue(golden.now);
  const play=vi.fn();const fetcher=vi.fn(async()=>({ok:false,status:422,json:async()=>({error:"Unsupported catchup mode"})}));vi.stubGlobal("fetch",fetcher);
  const view=render(<LiveReplayControls channel={channel} session={null} onPlay={play}/>);
  expect(screen.getByRole("button",{name:"回到直播"}).hasAttribute("disabled")).toBe(true);expect(fetcher).not.toHaveBeenCalled();
  view.rerender(<LiveReplayControls channel={channel} session={session} onPlay={play}/>);
  fireEvent.click(screen.getByRole("button",{name:"回到直播"}));
  expect((await screen.findByRole("alert")).textContent).toContain("Unsupported catchup mode");expect(play).not.toHaveBeenCalled();
});

it("does not apply a superseded response and closes its returned capability", async () => {
  vi.spyOn(Date,"now").mockReturnValue(golden.now);
  let finish!:(v:unknown)=>void;
  const fetcher=vi.fn((path:string)=>path.endsWith("/replay")?new Promise(resolve=>{finish=resolve;}):Promise.resolve({ok:true,json:async()=>({closed:true})}));
  vi.stubGlobal("fetch",fetcher);const play=vi.fn();
  const view=render(<LiveReplayControls channel={channel} session={session} onPlay={play}/>);
  fireEvent.click(screen.getByRole("button",{name:"回到直播"}));
  view.rerender(<LiveReplayControls channel={{...channel,url:"https://example.org/another"}} session={session} onPlay={play}/>);
  await act(async()=>{finish({ok:true,json:async()=>replay});});
  expect(play).not.toHaveBeenCalled();expect(fetcher.mock.calls.some(([url])=>url.endsWith("/close"))).toBe(true);
});

it("sends EPG catchup bounds separately and never persists provider replay templates or capabilities", async () => {
  vi.spyOn(Date,"now").mockReturnValue(golden.now);
  const fetcher=vi.fn(async()=>({ok:true,json:async()=>replay}));vi.stubGlobal("fetch",fetcher);
  const play=vi.fn();render(<LiveReplayControls channel={channel} session={session} onPlay={play}
    programme={{start:new Date(golden.time).toISOString(),stop:new Date(golden.stop).toISOString(),title:"Earlier news"}}/>);
  fireEvent.click(screen.getByRole("button",{name:"回看 · Earlier news"}));
  await waitFor(()=>expect(play).toHaveBeenCalledOnce());
  const [,options]=fetcher.mock.calls[0] as unknown as [string,RequestInit];const body=JSON.parse(String(options.body));
  expect(body.time).toBe(golden.time);expect(body.stop).toBe(golden.stop);
  const playback = play.mock.calls[0][0] as Channel;
  const saved=normalizeLibrary(addRecent({...emptyLibrary(),channels:[playback]},playback));
  expect(saved.channels[0].timeshift).toBeUndefined();expect(saved.channels[0].catchup).toBeUndefined();
  expect(saved.recent[0].channel.replay).toBeUndefined();expect(saved.recent[0].channel.url).toBe(golden.liveUrl);
  expect(saved.recent[0].channel.replaySelection).toBeUndefined();
  expect(saved.channels[0].replaySelection).toBeUndefined();
});

it("retries the same original programme in its original timezone with a fresh ticket", async () => {
  vi.spyOn(Date, "now").mockReturnValue(golden.now);
  const selection = {time: golden.time, stop: golden.stop, timezone: "Asia/Shanghai", deviceId: session.device.id};
  const old = {...channel, replay: {...replay, expiresAt: golden.now - 1}, replaySelection: selection};
  const fresh = {...replay, time: golden.time, path: replay.path.replace("a".repeat(43), "b".repeat(43))};
  const fetcher = vi.fn(async (_path: string, _options: RequestInit) => ({ok: true, json: async () => fresh}));
  vi.stubGlobal("fetch", fetcher);
  const play = vi.fn();
  const view = render(<LiveReplayControls channel={old} session={session} onPlay={play}/>);
  expect(screen.queryByRole("button", {name: "重试当前回放"})).toBeNull();
  view.rerender(<LiveReplayControls channel={old} session={{...session, device:{...session.device,id:"other"}}} onPlay={play} offerRetry/>);
  expect(screen.queryByRole("button", {name: "重试当前回放"})).toBeNull();
  view.rerender(<LiveReplayControls channel={old} session={session} onPlay={play} offerRetry/>);
  fireEvent.click(screen.getByRole("button", {name: "重试当前回放"}));
  await waitFor(() => expect(play).toHaveBeenCalledWith({...old, replay:fresh}));
  const [path, options] = fetcher.mock.calls[0];
  expect(path).toBe("/api/v1/subscriptions/replay");
  expect(JSON.parse(String(options.body))).toMatchObject({
    time: selection.time, stop: selection.stop, timezone: selection.timezone,
    channel: {url: channel.url, catchup: channel.catchup}
  });
});

it("does not replace newer playback with a retry response even before React rerenders", async () => {
  vi.spyOn(Date, "now").mockReturnValue(golden.now);
  let finish!:(value:unknown)=>void;
  const fetcher = vi.fn((path:string) => path.endsWith("/replay")
    ? new Promise(resolve => {finish = resolve;})
    : Promise.resolve({ok:true,json:async()=>({closed:true})}));
  vi.stubGlobal("fetch", fetcher);
  const owner = new AbortController(), play = vi.fn();
  const selection = {time: golden.time, stop: golden.stop, timezone: "Asia/Shanghai", deviceId: session.device.id};
  render(<LiveReplayControls channel={{...channel, replay, replaySelection: selection}}
    session={session} onPlay={play} offerRetry playbackSignal={owner.signal}/>);
  fireEvent.click(screen.getByRole("button", {name: "重试当前回放"}));
  owner.abort();
  await act(async()=>{finish({ok:true,json:async()=>replay});});
  expect(play).not.toHaveBeenCalled();
  expect(fetcher.mock.calls.some(([url])=>url.endsWith("/close"))).toBe(true);
});

it("rejects server capabilities outside the configured relay path", async () => {
  vi.spyOn(Date,"now").mockReturnValue(golden.now);vi.stubGlobal("fetch",vi.fn(async()=>({ok:true,json:async()=>({...replay,path:"https://attacker.invalid/"})})));
  const play=vi.fn();render(<LiveReplayControls channel={channel} session={session} onPlay={play}/>);
  fireEvent.click(screen.getByRole("button",{name:"回到直播"}));await screen.findByRole("alert");expect(play).not.toHaveBeenCalled();
});

it("invalidates a pending programme replay when another source is selected elsewhere", async () => {
  vi.spyOn(Date,"now").mockReturnValue(golden.now);
  let finish!:(value:unknown)=>void;
  const fetcher=vi.fn((path:string)=>path.endsWith("/replay")?new Promise(resolve=>{finish=resolve;}):Promise.resolve({ok:true,json:async()=>({closed:true})}));
  vi.stubGlobal("fetch",fetcher);const play=vi.fn();
  const programme={start:new Date(golden.time).toISOString(),stop:new Date(golden.stop).toISOString(),title:"Earlier news"};
  const view=render(<LiveReplayControls channel={channel} session={session} programme={programme} cancellationKey={0} onPlay={play}/>);
  fireEvent.click(screen.getByRole("button",{name:"回看 · Earlier news"}));
  view.rerender(<LiveReplayControls channel={channel} session={session} programme={programme} cancellationKey={1} onPlay={play}/>);
  await act(async()=>{finish({ok:true,json:async()=>replay});});
  expect(play).not.toHaveBeenCalled();expect(fetcher.mock.calls.some(([url])=>url.endsWith("/close"))).toBe(true);
});

it("only the latest of two sibling EPG programme requests may start playback", async () => {
  vi.spyOn(Date, "now").mockReturnValue(golden.now);
  const owners = createReplayRequestCoordinator();
  const finishes = new Map<number, (value: unknown) => void>();
  const fetcher = vi.fn((path: string, options?: RequestInit) => {
    if (path.endsWith("/replay")) {
      const time = JSON.parse(String(options?.body)).time as number;
      return new Promise(resolve => { finishes.set(time, resolve); });
    }
    return Promise.resolve({ok: true, json: async () => ({closed: true})});
  });
  vi.stubGlobal("fetch", fetcher);
  const play = vi.fn();
  const older = golden.time - 60_000;
  const a = {start: new Date(older).toISOString(), stop: new Date(golden.time).toISOString(), title: "Programme A"};
  const b = {start: new Date(golden.time).toISOString(), stop: new Date(golden.stop).toISOString(), title: "Programme B"};
  render(<>
    <LiveReplayControls channel={channel} session={session} programme={a} onPlay={play} coordinator={owners}/>
    <LiveReplayControls channel={channel} session={session} programme={b} onPlay={play} coordinator={owners}/>
  </>);
  fireEvent.click(screen.getByRole("button", {name: "回看 · Programme A"}));
  fireEvent.click(screen.getByRole("button", {name: "回看 · Programme B"}));
  expect(finishes.size).toBe(2);
  const ticketA = "b".repeat(43), ticketB = "c".repeat(43);
  const resultA = {...replay, path: "/api/v1/home/media/" + ticketA + "/0"};
  const resultB = {...replay, path: "/api/v1/home/media/" + ticketB + "/0"};
  await act(async () => { finishes.get(golden.time)?.({ok: true, json: async () => resultB}); });
  await waitFor(() => expect(play).toHaveBeenCalledTimes(1));
  expect(play.mock.calls[0][0].replay.path).toBe(resultB.path);
  await act(async () => { finishes.get(older)?.({ok: true, json: async () => resultA}); });
  await waitFor(() => expect(fetcher.mock.calls.some(([url]) => url.endsWith(ticketA + "/close"))).toBe(true));
  expect(play).toHaveBeenCalledTimes(1);
});
