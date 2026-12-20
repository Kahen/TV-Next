import { useEffect, useRef, useState } from "react";
import type { RefObject } from "react";
import {ownedHlsVod, readTrackPreferences, saveTrackPreference, validEndingMark, validOpeningMark} from "./hlsTrackPreferences";
import {seekToSubscriptionEnd} from "./subscriptionEnd";
import type {HlsSkipSource} from "./ProviderSkipControls";

export default function SubscriptionOpeningControls({titleKey, video, signal, mediaURL, hlsSource, automaticOpeningAvailable}: {
  titleKey: string;
  video: RefObject<HTMLVideoElement | null>;
  signal: AbortSignal;
  mediaURL: string | null;
  hlsSource: RefObject<HlsSkipSource | null>;
  automaticOpeningAvailable?: boolean;
}) {
  const [mark, setMark] = useState(() => readTrackPreferences(titleKey).openingMark);
  const [automaticOpening, setAutomaticOpening] = useState(() => readTrackPreferences(titleKey).automaticOpening === true);
  const [ending, setEnding] = useState(() => readTrackPreferences(titleKey).endingMark);
  const [automaticEnding, setAutomaticEnding] = useState(() => readTrackPreferences(titleKey).automaticEnding === true);
  const finishedEnding = useRef(false);
  const [canMarkEnd, setCanMarkEnd] = useState(false);
  const [canSkipEnd, setCanSkipEnd] = useState(false);
  const [ready, setReady] = useState(false);
  const [canMark, setCanMark] = useState(false);
  const [canSkip, setCanSkip] = useState(false);

  function currentMedia() {
    const element = video.current;
    if (signal.aborted || !element || !mediaURL || element.error || element.seeking || element.readyState < 1 ||
        !Number.isFinite(element.duration) || element.duration <= 1 || !Number.isFinite(element.currentTime)) return;
    const source = new URL(mediaURL, document.baseURI).href;
    const hls = hlsSource.current;
    if (hls?.url === source) {
      if (hls.live !== false || hls.objectURL !== element.currentSrc) return;
    } else if (element.currentSrc !== source) return;
    return element;
  }

  function usableTarget(element: HTMLVideoElement | undefined, point: number | undefined): point is number {
    if (!element || !validOpeningMark(point) || point >= element.duration) return false;
    return seekableAt(element, point);
  }

  function seekableAt(element: HTMLVideoElement, point: number) {
    const ranges = element.seekable;
    for (let i = 0; i < ranges.length; i++)
      if (ranges.start(i) <= point && point <= ranges.end(i)) return true;
    return false;
  }

  // Keep a distance from the end so episodes of different lengths share the mark.
  function endingAtCurrentTime(element: HTMLVideoElement | undefined) {
    if (!element || element.currentTime <= 0 || !seekableAt(element, element.currentTime)) return;
    const distance = Math.ceil(element.duration - element.currentTime);
    return validEndingMark(distance) && distance < element.duration ? distance : undefined;
  }

  function canFinish(element: HTMLVideoElement | undefined) {
    if (!element || !validEndingMark(ending) || ending >= element.duration ||
        element.currentTime < element.duration - ending || element.currentTime >= element.duration) return false;
    const ranges = element.seekable;
    for (let i = 0; i < ranges.length; i++)
      if (ranges.start(i) <= element.currentTime && element.duration <= ranges.end(i)) return true;
    return false;
  }

  useEffect(() => {
    const element = video.current;
    if (!element || !mediaURL) return;
    const refresh = () => {
      const current = currentMedia();
      setReady(Boolean(current));
      setCanMarkEnd(endingAtCurrentTime(current) !== undefined);
      setCanSkipEnd(canFinish(current));
      setCanMark(usableTarget(current, current && Math.floor(current.currentTime)));
      setCanSkip(Boolean(current && usableTarget(current, mark) && current.currentTime < mark));
    };
    const events = ["loadedmetadata", "durationchange", "timeupdate", "progress", "seeking", "seeked", "emptied", "error"];
    events.forEach(name => element.addEventListener(name, refresh));
    signal.addEventListener("abort", refresh, {once:true});
    refresh();
    return () => {
      events.forEach(name => element.removeEventListener(name, refresh));
      signal.removeEventListener("abort", refresh);
    };
  }, [video, mediaURL, hlsSource, signal, mark, ending]);

  function finish(element: HTMLVideoElement) {
    // Keep the existing real ended event, including the current episode continuation policy.
    if (seekToSubscriptionEnd(element, signal)) finishedEnding.current = true;
  }

  useEffect(() => {
    const element = video.current;
    if (!element || !mediaURL || !automaticEnding || !validEndingMark(ending)) return;
    let playedBeforeEnding = false;
    const reset = () => { playedBeforeEnding = false; };
    const tick = () => {
      if (finishedEnding.current) return;
      const current = currentMedia();
      if (!current || current.paused || current.ended || current.loop || ending >= current.duration) return reset();
      if (current.currentTime < current.duration - ending) {
        playedBeforeEnding = true;
      } else if (playedBeforeEnding && canFinish(current)) {
        reset();
        finish(current);
      }
    };
    const resets = ["seeking", "seeked", "durationchange", "emptied", "pause", "error"];
    element.addEventListener("timeupdate", tick);
    resets.forEach(name => element.addEventListener(name, reset));
    return () => {
      element.removeEventListener("timeupdate", tick);
      resets.forEach(name => element.removeEventListener(name, reset));
    };
  }, [video, mediaURL, hlsSource, signal, ending, automaticEnding]);

  const active = currentMedia();
  const hlsVod = active && mediaURL &&
    ownedHlsVod(hlsSource.current, new URL(mediaURL, document.baseURI).href, active.currentSrc);

  if (!ready && mark === undefined && ending === undefined) return null;
  return <div className="player-actions" aria-label="本剧片头和片尾标记">
    <button disabled={!canMark} onClick={() => {
      const element = currentMedia();
      const point = element && Math.floor(element.currentTime);
      if (!usableTarget(element, point)) return;
      saveTrackPreference(titleKey, "openingMark", point);
      setMark(point);
    }}>标记此处为片头结束</button>
    {mark !== undefined && <>
      <button disabled={!canSkip} onClick={() => {
        const element = currentMedia();
        if (!element || !usableTarget(element, mark) || element.currentTime >= mark) return;
        try { element.currentTime = mark; } catch { /* The decoder stopped accepting seeks. */ }
      }}>跳过我的片头（{mark}秒）</button>
      {(automaticOpeningAvailable || hlsVod) && <label>
        <input type="checkbox" checked={automaticOpening} onChange={event => {
          if (signal.aborted) return;
          const enabled = event.currentTarget.checked;
          saveTrackPreference(titleKey, "automaticOpening", enabled ? true : undefined);
          setAutomaticOpening(enabled);
        }} /> 自动跳过本剧片头{hlsVod ? "（HLS 点播）" : "（直接点播）"}
      </label>}
      <button onClick={() => {
        if (signal.aborted) return;
        saveTrackPreference(titleKey, "openingMark", undefined);
        setMark(undefined);
        setAutomaticOpening(false);
      }}>清除本剧片头标记</button>
    </>}
    <button disabled={!canMarkEnd} onClick={() => {
      const distance = endingAtCurrentTime(currentMedia());
      if (distance === undefined) return;
      saveTrackPreference(titleKey, "endingMark", distance);
      setEnding(distance);
    }}>标记此处为片尾开始</button>
    {ending !== undefined && <>
      <button disabled={!canSkipEnd} onClick={() => {
        const element = currentMedia();
        if (!element || !canFinish(element)) return;
        finish(element);
      }}>跳过我的片尾（{ending}秒）</button>
      <label>
        <input type="checkbox" checked={automaticEnding} onChange={event => {
          if (signal.aborted) return;
          const enabled = event.currentTarget.checked;
          saveTrackPreference(titleKey, "automaticEnding", enabled ? true : undefined);
          setAutomaticEnding(enabled);
        }} /> 自动跳过本剧片尾
      </label>
      <button onClick={() => {
        if (signal.aborted) return;
        saveTrackPreference(titleKey, "endingMark", undefined);
        setEnding(undefined);
        setAutomaticEnding(false);
      }}>清除本剧片尾标记</button>
    </>}
  </div>;
}
