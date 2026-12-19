type EndingMedia = Pick<HTMLMediaElement, "currentSrc" | "duration" | "currentTime" | "error" | "loop">;
type EndingRequest = {signal: AbortSignal; source: string; duration: number; at: number};
const pending = new WeakMap<EndingMedia, EndingRequest>();
const endingRequestLifetimeMs = 5000;

/** Record only an app-requested seek to EOF for this exact playback. */
export function seekToSubscriptionEnd(media: EndingMedia, signal: AbortSignal) {
  if (signal.aborted || media.error || media.loop || !media.currentSrc ||
      !Number.isFinite(media.duration) || media.duration <= 0) return false;
  pending.set(media, {signal, source:media.currentSrc, duration:media.duration, at:performance.now()});
  try {
    media.currentTime = media.duration;
    return true;
  } catch {
    pending.delete(media);
    return false;
  }
}

/** A native decoder can reset the clock before dispatching its genuine ended event. */
export function consumeSubscriptionEnd(event: Pick<Event, "isTrusted">, media: EndingMedia, signal: AbortSignal) {
  if (!event.isTrusted) return false;
  const request = pending.get(media);
  pending.delete(media);
  return !!request && signal === request.signal && !signal.aborted && !media.error && !media.loop &&
    media.currentSrc === request.source && media.duration === request.duration &&
    performance.now() - request.at <= endingRequestLifetimeMs;
}
