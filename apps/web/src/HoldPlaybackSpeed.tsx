import {useLayoutEffect, useRef, useState, type RefObject} from "react";

const boostRate = 2;
type Input = {pointer: number} | {key: string};
const holdKey = (key: string) => key === " " || key === "Enter";

export function HoldPlaybackSpeed({video}: {video: RefObject<HTMLVideoElement | null>}) {
  const held = useRef<{input: Input; release: () => void} | null>(null);
  const [active, setActive] = useState(false);
  const stop = () => held.current?.release();
  useLayoutEffect(() => () => { held.current?.release(); }, []);

  function start(input: Input) {
    const element = video.current;
    if (!element || element.paused || element.ended || held.current) return;
    const media: HTMLVideoElement = element;
    const before = media.playbackRate;
    const defaultBefore = media.defaultPlaybackRate;
    if (before === boostRate) return;
    try { media.playbackRate = boostRate; } catch { return; }
    if (media.playbackRate !== boostRate) return;

    const onPointer = (event: PointerEvent) => {
      if ("pointer" in input && event.pointerId === input.pointer) release();
    };
    const onKey = (event: KeyboardEvent) => {
      if (event.key === "Escape" || ("key" in input && event.key === input.key)) release();
    };
    const safetyEvents = ["pause", "ended", "emptied", "error"] as const;
    const onVisibility = () => { if (document.hidden) release(); };
    function release() {
      if (!held.current) return;
      held.current = null;
      window.removeEventListener("pointerup", onPointer, true);
      window.removeEventListener("pointercancel", onPointer, true);
      window.removeEventListener("keyup", onKey, true);
      window.removeEventListener("blur", release);
      window.removeEventListener("pagehide", release);
      document.removeEventListener("visibilitychange", onVisibility);
      safetyEvents.forEach(event => media.removeEventListener(event, release));
      // An explicit rate change wins over a temporary hold.
      if (media.defaultPlaybackRate === defaultBefore && media.playbackRate === boostRate) {
        try { media.playbackRate = before; } catch { /* playback may have reset */ }
      }
      setActive(false);
    }
    held.current = {input, release};
    window.addEventListener("pointerup", onPointer, true);
    window.addEventListener("pointercancel", onPointer, true);
    window.addEventListener("keyup", onKey, true);
    window.addEventListener("blur", release);
    window.addEventListener("pagehide", release);
    document.addEventListener("visibilitychange", onVisibility);
    safetyEvents.forEach(event => media.addEventListener(event, release));
    setActive(true);
  }

  return <button type="button" className="secondary" aria-label="按住 2× 播放"
    onBlur={stop} onPointerLeave={event => {
      const input = held.current?.input;
      if (input && "pointer" in input && input.pointer === event.pointerId) stop();
    }}
    onPointerDown={event => {
      if (event.button === 0 && event.isPrimary) start({pointer: event.pointerId});
    }}
    onKeyDown={event => {
      if (!holdKey(event.key)) return;
      event.preventDefault();
      if (!event.repeat) start({key: event.key});
    }}>
    {active ? "正在 2× 播放" : "按住 2× 播放"}
  </button>;
}
