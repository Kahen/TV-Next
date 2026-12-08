import { useEffect, useRef } from "react";
import type { RefObject } from "react";
import { filterDanmaku, scheduleDanmaku } from "./danmaku";
import type { DanmakuComment, DanmakuLineLimits, DanmakuTiming } from "./danmaku";
export interface DanmakuSettings { enabled: boolean; opacity: number; fontSize: number; area: number; duration: number; offset: number; blocked: string }
export const defaultDanmakuSettings: DanmakuSettings = { enabled: true, opacity: 0.8, fontSize: 24, area: 0.5, duration: 8, offset: 0, blocked: "" };
export default function DanmakuOverlay({ video, comments, settings, modeMask, timing, lineLimits }: { video: RefObject<HTMLVideoElement | null>; comments: DanmakuComment[]; settings: DanmakuSettings; modeMask: number; timing: DanmakuTiming; lineLimits: DanmakuLineLimits }) {
  const canvas = useRef<HTMLCanvasElement>(null);
  useEffect(() => {
    const surface = canvas.current, media = video.current;
    if (!surface || !media) return;
    const ctx = surface.getContext("2d");
    if (!ctx) return;
    if (!settings.enabled || !comments.length || modeMask === 0) { ctx.clearRect(0,0,surface.width,surface.height); return; }
    let frame = 0, width = 0, height = 0;
    let schedule: ReturnType<typeof scheduleDanmaku> = [];
    const visible = filterDanmaku(comments, modeMask, settings.blocked);
    const observer = new ResizeObserver(() => {
      width = surface.clientWidth; height = surface.clientHeight;
      const ratio = Math.min(window.devicePixelRatio || 1, 2);
      surface.width = width * ratio; surface.height = height * ratio;
      ctx.setTransform(ratio, 0, 0, ratio, 0, 0);
      ctx.font = `${settings.fontSize}px sans-serif`;
      schedule = scheduleDanmaku(visible, width,
        Math.max(1, Math.floor(height * settings.area / (settings.fontSize + 8))), settings.duration, text => ctx.measureText(text).width, timing, lineLimits);
      draw();
    });
    observer.observe(surface);
    const draw = () => {
      cancelAnimationFrame(frame);
      ctx.clearRect(0, 0, width, height);
      const now = media.currentTime - settings.offset;
      if (settings.enabled && Number.isFinite(now)) {
        ctx.font = `${settings.fontSize}px sans-serif`; ctx.globalAlpha = settings.opacity;
        ctx.textBaseline = "top"; ctx.lineWidth = 3; ctx.strokeStyle = "#000";
        // Binary upper bound avoids walking future comments on every animation frame.
        let low = 0, high = schedule.length;
        while (low < high) { const mid = (low + high) >>> 1; if (schedule[mid].time <= now) low = mid + 1; else high = mid; }
        const longestDuration = Math.max(settings.duration, timing.fixedDuration);
        for (let i = low - 1; i >= 0 && schedule[i].time > now - longestDuration; i--) {
          const c = schedule[i];
          if (now >= c.end) continue;
          const progress = (now - c.time) / (c.end - c.time);
          const x = c.mode === 4 || c.mode === 5 ? (width - c.width) / 2 : c.mode === 6 ? -c.width + progress * (width + c.width) : width - progress * (width + c.width);
          const y = c.mode === 4 ? height - (c.lane + 1) * (settings.fontSize + 8) : c.lane * (settings.fontSize + 8);
          ctx.strokeStyle = c.color === "#000000" ? "#fff" : "#000";
          ctx.fillStyle = c.color; ctx.strokeText(c.text, x, y); ctx.fillText(c.text, x, y);
        }
      }
      if (!media.paused && !media.ended) frame = requestAnimationFrame(draw);
    };
    for (const event of ["play","pause","seeked","timeupdate"]) media.addEventListener(event,draw);
    frame = requestAnimationFrame(draw);
    return () => { for (const event of ["play","pause","seeked","timeupdate"]) media.removeEventListener(event,draw); cancelAnimationFrame(frame); observer.disconnect(); ctx.clearRect(0, 0, width, height); };
  }, [video, comments, settings, modeMask, timing, lineLimits]);
  return <canvas ref={canvas} className="danmaku-overlay" aria-hidden="true"/>;
}
