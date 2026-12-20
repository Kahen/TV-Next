import CaptionTranscript, {seekToTranscriptCue} from "./CaptionTranscript";
import SubscriptionOpeningControls from "./SubscriptionOpeningControls";
import {HoldPlaybackSpeed} from "./HoldPlaybackSpeed";
import { useEffect, useMemo, useRef, useState } from "react";
import Hls from "hls.js";
import type { EpisodeContinuation, EpisodeDanmakuQuery } from "./subscriptionEpisodes";
import { consumeSubscriptionEnd } from "./subscriptionEnd";
import {isPlaybackSpeed, matchingTrack, ownedHlsVod, playbackSpeeds, readTrackPreferences, saveTrackPreference, subscriptionOpeningStart, trackIdentity, type PlaybackSpeed} from "./hlsTrackPreferences";
import { observeNativeAudio, type NativeAudioMenu } from "./nativeAudioTracks";
import { observeNativeSubtitles, type NativeSubtitleMenu } from "./nativeSubtitleTracks";
import { postText, requestJson } from "./api";
import type { Channel, CatalogPreview, ConfigPreview, PlaylistResult } from "./api";
import {
  addRecent, channelMatchesQuery, emptyLibrary, loadLibrary, saveLibrary, declaredChannelNumber,
  effectiveChannelNumbers, exactChannelNumberMatch, libraryChannelLines, libraryChannelNeighbors,
  replacePlaylistChannels, setPosition, toggleFavorite, validMediaUrl
} from "./library";
import type { LibraryState } from "./library";
import { type CaptionFileEncoding, decodeCaptionFile, captionFileExtension, localPlaybackFiles, shiftWebVtt, toWebVtt } from "./subtitles";
import { exportM3u } from "./playlistExport";
import MediaBrowser from "./MediaBrowser";
import HomeServerPanel from "./HomeServerPanel";
import { useRemoteControl } from "./useRemoteControl";
import { mediaUsesHls, useMediaRelay } from "./useMediaRelay";
import { loadHomeSession, saveHomeSession } from "./homeApi";
import CloudBrowser from "./CloudBrowser";
import SubscriptionBrowser from "./SubscriptionBrowser";
import DanmakuOverlay, { defaultDanmakuSettings } from "./DanmakuOverlay";
import DanmakuSearch from "./DanmakuSearch";
import DanmakuTranscript from "./DanmakuTranscript";
import { boundedDanmakuTiming, combineDanmaku, danmakuLineChoices, danmakuModeChoices, danmakuTimingLimits, loadDanmakuLineLimits, loadDanmakuModes, loadDanmakuTiming, parseDanmaku, saveDanmakuLineLimits, saveDanmakuModes, saveDanmakuTiming } from "./danmaku";
import type { DanmakuComment, DanmakuSource } from "./danmaku";
import "./media-style.css";
import EpgGuide from "./EpgGuide";
import LiveReplayControls from "./LiveReplayControls";
import ProviderSkipControls, {type HlsSkipSource} from "./ProviderSkipControls";
import "./epg-style.css";

type HlsTrackState = {
  owner: Hls;
  tracks: Hls["audioTracks"] | Hls["subtitleTracks"];
  selected: number;
};

type Tab = "playlist" | "config" | "media" | "epg" | "home";
type Collection = "all" | "favorites" | "recent";
type ResourceKind = "subtitle" | "danmaku";
type ResourceRequests = Partial<Record<ResourceKind, AbortController>>;
type AutomaticDanmakuKind = "attached" | "search" | "combined";
type DanmakuWithAttached = "only-attached" | "merge" | "replace";
const pictureFitKey = "tv-next-picture-fit-v1";
const liveAcrossGroupsKey = "tv-next-live-across-groups-v1";
const providerDanmakuAutoKey = "tv-next-provider-danmaku-auto-v1";
const providerDanmakuSearchKey = "tv-next-provider-danmaku-search-auto-v1";
const approvedDanmakuProviderKey = "tv-next-danmaku-use-approved-provider-v1";
const danmakuWithAttachedKey = "tv-next-provider-danmaku-with-attached-v1";
function withAttached(value: unknown): DanmakuWithAttached {
  return value === "merge" || value === "replace" ? value : "only-attached";
}
function loadWithAttached() {
  try { return withAttached(localStorage.getItem(danmakuWithAttachedKey)); } catch { return "only-attached"; }
}
function loadLocalToggle(key: string) {
  try { return localStorage.getItem(key) === "on"; } catch { return false; }
}
function pictureFit(value: unknown): "fill" | "cover" | "contain" {
  return value === "fill" || value === "cover" ? value : "contain";
}
function loadPictureFit() {
  try { return pictureFit(localStorage.getItem(pictureFitKey)); } catch { return "contain"; }
}

function cancelResourceRequests(requests: ResourceRequests) {
  for (const request of Object.values(requests)) request.abort();
}

export default function App() {
  const [danmaku, setDanmaku] = useState<DanmakuComment[]>([]);
  const [danmakuSettings, setDanmakuSettings] = useState(defaultDanmakuSettings);
  const [danmakuLines, setDanmakuLines] = useState(loadDanmakuLineLimits);
  useEffect(() => saveDanmakuLineLimits(danmakuLines), [danmakuLines]);
  const [danmakuTiming, setDanmakuTiming] = useState(loadDanmakuTiming);
  useEffect(() => saveDanmakuTiming(danmakuTiming), [danmakuTiming]);
  const [danmakuModes, setDanmakuModes] = useState(loadDanmakuModes);
  useEffect(() => saveDanmakuModes(danmakuModes), [danmakuModes]);
  const [providerDanmakuAuto, setProviderDanmakuAuto] = useState(() => loadLocalToggle(providerDanmakuAutoKey));
  const [providerDanmakuSearch, setProviderDanmakuSearch] = useState(() => loadLocalToggle(providerDanmakuSearchKey));
  const [useApprovedDanmakuProvider, setUseApprovedDanmakuProvider] =
    useState(() => loadLocalToggle(approvedDanmakuProviderKey));
  const [danmakuWithAttached, setDanmakuWithAttached] = useState<DanmakuWithAttached>(loadWithAttached);
  // An auto-next callback can outlive the render that started playback.
  const providerDanmakuPreferences = useRef({auto: providerDanmakuAuto, search: providerDanmakuSearch, withAttached: danmakuWithAttached, useApproved: useApprovedDanmakuProvider, display: danmakuSettings.enabled});
  const [providerDanmakuNotice, setProviderDanmakuNotice] = useState<{kind: AutomaticDanmakuKind; message: string} | null>(null);
  const automaticDanmakuRequest = useRef<{kind: AutomaticDanmakuKind; signal: AbortSignal} | null>(null);
  const [homeSession, setHomeSession] = useState(loadHomeSession);
  useEffect(() => saveHomeSession(homeSession), [homeSession]);
  const [tab, setTab] = useState<Tab>("playlist");
  const [collection, setCollection] = useState<Collection>("all");
  const [rawText, setRawText] = useState("");
  const [configText, setConfigText] = useState("");
  const [library, setLibrary] = useState<LibraryState>(loadLibrary);
  // Keep guide addresses out of the persisted or synced channel snapshot.
  const [playlistGuide, setPlaylistGuide] = useState<{ channels: Channel[]; url?: string; sourceTimeZone?: string } | null>(null);
  const [preview, setPreview] = useState<ConfigPreview | null>(null);
  const [catalog, setCatalog] = useState<CatalogPreview | null>(null);
  const [titleTrackKey, setTitleTrackKey] = useState<string>();
  const [playbackGeneration, setPlaybackGeneration] = useState(0);
  const [selected, setSelected] = useState<Channel | null>(null);
  const [videoFit, setVideoFit] = useState(loadPictureFit);
  const [liveAcrossGroups, setLiveAcrossGroups] = useState(() => loadLocalToggle(liveAcrossGroupsKey));
  const [playbackSpeed, setPlaybackSpeed] = useState<PlaybackSpeed>(1);
  const [manualUrl, setManualUrl] = useState("");
  const [filter, setFilter] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  const [playerError, setPlayerError] = useState("");
  const [localVideo, setLocalVideo] = useState<{ url: string; name: string; subtitles: File[] } | null>(null);
  const [subtitleUrl, setSubtitleUrl] = useState<string | null>(null);
  const [subtitleOriginal, setSubtitleOriginal] = useState("");
  const [captionEncoding, setCaptionEncoding] = useState<CaptionFileEncoding>("unicode");
  const [subtitleOffset, setSubtitleOffset] = useState(0);
  const [subtitleName, setSubtitleName] = useState("");
  const [storageWarning, setStorageWarning] = useState("");
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const playbackSelection = useRef(new AbortController());
  const episodeOwner = useRef<{
    continuation: EpisodeContinuation; controller: AbortController; ended: boolean; attemptedStart: boolean;
  } | null>(null);
  const externalSubtitleRef = useRef<HTMLTrackElement | null>(null);
  const hlsOwner = useRef<Hls | null>(null);
  const hlsTrackOverride = useRef({audio: false, subtitle: false});
  const [hlsAudio, setHlsAudio] = useState<HlsTrackState | null>(null);
  const [nativeAudio, setNativeAudio] = useState<NativeAudioMenu | null>(null);
  const [nativeSubtitles, setNativeSubtitles] = useState<NativeSubtitleMenu | null>(null);
  const nativeSubtitleOwner = useRef<ReturnType<typeof observeNativeSubtitles> | null>(null);
  const [hlsSubtitles, setHlsSubtitles] = useState<HlsTrackState | null>(null);
  const hlsSkipSource = useRef<HlsSkipSource | null>(null);
  const resourceRequests = useRef<ResourceRequests>({});
  const relay=useMediaRelay(localVideo?null:selected,homeSession);
  const libraryRef = useRef(library);
  libraryRef.current = library;
  const channels = library.channels;
  const remoteState = useRemoteControl(homeSession,async packet=>{
    const video=videoRef.current;
    if(packet.type==="LOAD"){if(!packet.url||!validMediaUrl(packet.url))throw Error("无效的播放地址");playChannel({name:"远程媒体",url:packet.url,group:"Remote"});return;}
    if(!video)throw Error("播放器尚未就绪");
    if(packet.type==="PLAY"){await video.play();return;}
    if(packet.type==="PAUSE"){video.pause();return;}
    if(packet.type==="SEEK"){if(typeof packet.position!=="number"||!Number.isFinite(video.duration)||packet.position<0||packet.position>video.duration)throw Error("当前媒体无法跳转到该位置");video.currentTime=packet.position;}
  });

  // Object URLs are deliberately ephemeral and never written to the media library.
  useEffect(() => () => { if (localVideo) URL.revokeObjectURL(localVideo.url); }, [localVideo]);
  useEffect(() => () => { if (subtitleUrl) URL.revokeObjectURL(subtitleUrl); }, [subtitleUrl]);
  useEffect(() => () => cancelResourceRequests(resourceRequests.current), []);
  useEffect(() => {
    if (!subtitleOriginal) {
      setSubtitleUrl(null);
      return;
    }
    const shifted = shiftWebVtt(subtitleOriginal, subtitleOffset);
    setSubtitleUrl(URL.createObjectURL(new Blob([shifted], { type: "text/vtt" })));
  }, [subtitleOriginal, subtitleOffset]);

  useEffect(() => {
    nativeSubtitleOwner.current?.refresh();
    if (!subtitleUrl) return;
    const owner = hlsOwner.current;
    if (owner) {
      hlsTrackOverride.current.subtitle = true;
      owner.subtitleDisplay = false;
      owner.subtitleTrack = -1;
    }
    const external = externalSubtitleRef.current?.track;
    if (external) external.mode = "showing";
  }, [subtitleUrl]);

  useEffect(() => {
    const ok = saveLibrary(library);
    setStorageWarning(ok ? "" : "浏览器没有保存数据，可能处于无痕模式或存储配额不足。");
  }, [library]);

  const groups = useMemo(() => [...new Set(channels.map((c) => c.group))], [channels]);
  const liveLines = useMemo(() => libraryChannelLines(channels, selected), [channels, selected]);
  const activeLiveLine = selected ? liveLines.indexOf(selected) : -1;
  const liveNeighbors = useMemo(() => libraryChannelNeighbors(channels, selected, liveAcrossGroups), [channels, selected, liveAcrossGroups]);
  const numbers = useMemo(() => effectiveChannelNumbers(channels), [channels]);
  const numberedTarget = useMemo(
    () => collection === "all" ? exactChannelNumberMatch(channels, numbers, filter) : undefined,
    [collection, channels, numbers, filter]
  );
  const displayed = useMemo(() => {
    const byUrl = new Map<string, Channel>();
    for (const channel of [...library.recent.map((entry) => entry.channel), ...channels]) {
      byUrl.set(channel.url, channel);
    }
    const items = collection === "all" ? channels :
      collection === "favorites" ? library.favorites.flatMap((url) => {
        const item = byUrl.get(url);
        return item ? [item] : [];
      }) : library.recent.map((entry) => entry.channel);
    return items.filter((item) => channelMatchesQuery(item, filter, numbers.get(item)));
  }, [channels, library.favorites, library.recent, collection, filter, numbers]);

  function beginResourceRequest(kind: ResourceKind): AbortSignal {
    resourceRequests.current[kind]?.abort();
    const request = new AbortController();
    resourceRequests.current[kind] = request;
    return request.signal;
  }

  function clearPlaybackResources() {
    cancelResourceRequests(resourceRequests.current);
    setDanmaku([]);
    setProviderDanmakuNotice(null);
    setSubtitleOriginal("");
    setSubtitleName("");
  }

  function getPlaybackOwner(continuation: EpisodeContinuation) {
    const owner = episodeOwner.current;
    const video = videoRef.current;
    if (!owner || owner.continuation !== continuation || owner.controller.signal.aborted) return;
    return {signal: owner.controller.signal, playing: !!video && !video.paused && !video.ended,
      position: video && video.readyState >= 1 && Number.isFinite(video.duration) && Number.isFinite(video.currentTime)
        ? video.currentTime : undefined};
  }

  function replaceEpisodeOwner(continuation?: EpisodeContinuation) {
    playbackSelection.current.abort();
    const controller = new AbortController();
    playbackSelection.current = controller;
    episodeOwner.current = continuation ? {
      continuation, controller, ended: false, attemptedStart: false
    } : null;
  }

  function applyPlaybackSpeed(speed: PlaybackSpeed) {
    const video = videoRef.current;
    if (video) {
      // load() restores the default rate; set both so a relay or episode reload
      // retains this title's choice without changing the media source.
      video.defaultPlaybackRate = speed;
      video.playbackRate = speed;
    }
    setPlaybackSpeed(speed);
  }

  function playChannel(channel: Channel, titleKey?: string, continuation?: EpisodeContinuation) {
    if (!validMediaUrl(channel.url)) {
      setError("媒体 URL 无效或包含不允许的凭据。");
      return;
    }
    if (channel.headersRequired) { setError("此频道的私密请求头未保存在媒体库，请重新加载订阅后播放。"); return; }
    setError("");
    setLocalVideo(null);
    replaceEpisodeOwner(continuation);
    setTitleTrackKey(titleKey);
    applyPlaybackSpeed(continuation && !channel.replay && !channel.timeshift ? readTrackPreferences(titleKey).speed ?? 1 : 1);
    setPlaybackGeneration(value=>value+1);
    setSelected(channel);
    clearPlaybackResources();
    // The original TV initially selects the first provider-listed danmaku.
    // Limit automatic fetches to fresh subscription results and explicit opt-in.
    const source = continuation && !channel.replay && Array.isArray(channel.danmaku) ? channel.danmaku[0] : undefined;
    const preferences = providerDanmakuPreferences.current;
    if (preferences.display && !channel.replay) {
      const query = !channel.timeshift && preferences.search ? continuation?.danmakuQuery : undefined;
      const attachedURL = source && preferences.auto && validMediaUrl(source.url) ? source.url : undefined;
      if (source && query && preferences.withAttached !== "only-attached") {
        void loadCombinedDanmaku(attachedURL, query, preferences.withAttached);
      } else if (attachedURL) {
        void loadDanmakuSource(attachedURL, "attached");
      } else if (!source && query) {
        void loadDanmakuSource(query, "search");
      }
    }
    setLibrary((state) => addRecent(state, channel));
  }

  useEffect(() => {
    const video = videoRef.current;
    if (!video) return;
    video.pause();
    video.removeAttribute("src");
    video.load();
    setPlayerError("");
    setHlsAudio(null);
    setNativeAudio(null);
    setNativeSubtitles(null);
    setHlsSubtitles(null);
    if (!selected && !localVideo) return;
    const isLocal = !!localVideo;
    if(!isLocal&&relay.required&&!relay.url){setPlayerError(relay.error||"正在适配播放请求头…");return;}
    const url = localVideo?.url ?? relay.url ?? selected!.url;
    const positionKey=selected?.url ?? url;
    if (!isLocal && !validMediaUrl(url)) return;
    // A replay can use MP4 even when the live source was HLS.
    const isHls = !isLocal && mediaUsesHls(selected!.url, relay.hls, selected!.hlsHint);
    let hls: Hls | null = null;
    let disposeNativeAudio: (() => void) | undefined;
    let lastSavedAt = 0;
    const ownerAtLoad = episodeOwner.current;
    // Relay/session changes can attach a fresh media source for the same episode.
    let handoffResumeApplied = false;
    let openingEvaluated = false;

    const remember = (force: boolean) => {
      if (selected?.replay || isLocal || !Number.isFinite(video.duration) || !Number.isFinite(video.currentTime)) return;
      const now = Date.now();
      if (!force && now - lastSavedAt < 8000) return;
      lastSavedAt = now;
      setLibrary((state) => setPosition(state, positionKey, video.currentTime, video.duration));
    };
    const resumeHandoff = () => {
      const handoff = ownerAtLoad?.continuation.resumeAt;
      if (!ownerAtLoad || episodeOwner.current !== ownerAtLoad || ownerAtLoad.controller.signal.aborted ||
          handoffResumeApplied || handoff === undefined || isLocal || selected?.replay || selected?.timeshift ||
          video.readyState < 1 || !Number.isFinite(video.duration) || video.duration <= 0) return;
      handoffResumeApplied = true;
      if (handoff >= 0 && handoff < video.duration) {
        try { video.currentTime = handoff; } catch { /* non-seekable stream */ }
      }
    };
    const resume = () => {
      if (isLocal || selected?.replay) return;
      if (ownerAtLoad?.continuation.resumeAt !== undefined) {
        resumeHandoff();
        return;
      }
      if (ownerAtLoad?.continuation.skipSavedPosition) return;
      const position = libraryRef.current.positions[positionKey];
      const saved = position && Number.isFinite(video.duration) && video.duration - position > 15 ? position : undefined;
      const expectedURL = new URL(url, document.baseURI).href;
      const hlsVod = isHls && hls !== null && hlsOwner.current === hls && hls.media === video &&
        ownedHlsVod(hlsSkipSource.current, expectedURL, video.currentSrc);
      const direct = !isHls && video.currentSrc === expectedURL;
      const preferences = !openingEvaluated && (direct || hlsVod) && !selected?.timeshift && ownerAtLoad &&
        episodeOwner.current === ownerAtLoad && !ownerAtLoad.controller.signal.aborted
        ? readTrackPreferences(titleTrackKey) : undefined;
      const opening = preferences?.automaticOpening && preferences.openingMark;
      const candidate = subscriptionOpeningStart(video.duration, saved, opening);
      let start = candidate;
      if (hlsVod && candidate !== undefined && candidate !== saved) {
        const ranges = video.seekable;
        start = saved;
        for (let i = 0; i < ranges.length; i++) {
          if (ranges.start(i) <= candidate && candidate <= ranges.end(i)) {
            start = candidate;
            break;
          }
        }
      }
      openingEvaluated = true;
      if (start !== undefined) {
        try { video.currentTime = start; } catch { /* non-seekable stream */ }
      }
    };
    const onError = () => setPlayerError("播放失败：媒体地址不可访问、跨域限制或编解码不兼容。");
    const onTimeUpdate = () => remember(false);
    const onPause = () => remember(true);
    // React effects may not flush during pagehide. Persist the latest clock synchronously.
    const onPageHide = () => {
      if (isLocal || selected?.replay) return;
      const next = setPosition(libraryRef.current, positionKey, video.currentTime, video.duration);
      libraryRef.current = next;
      saveLibrary(next);
      setLibrary(next);
    };
    const onVisibilityChange = () => {
      if (document.visibilityState === "hidden") onPageHide();
    };
    const onEnded = (event: Event) => {
      if (!isLocal && !selected?.replay && Number.isFinite(video.duration)) {
        setLibrary((state) => setPosition(state, positionKey, video.duration, video.duration));
        if (ownerAtLoad && !ownerAtLoad.ended && episodeOwner.current === ownerAtLoad) {
          const signal = ownerAtLoad.controller.signal;
          const requestedEnd = !isHls && !selected?.timeshift &&
            video.currentSrc === new URL(url, document.baseURI).href && consumeSubscriptionEnd(event, video, signal);
          if (!signal.aborted && (video.ended || requestedEnd)) {
            ownerAtLoad.ended = true;
            ownerAtLoad.continuation.onEnded(signal);
          }
        }
      }
    };
    const startContinuation = () => {
      if (ownerAtLoad?.continuation.startAutomatically && !ownerAtLoad.attemptedStart &&
          episodeOwner.current === ownerAtLoad) {
        ownerAtLoad.attemptedStart = true;
        // Request playback after attaching the source; metadata preload may never reach canplay.
        // If autoplay is blocked, the resolved next episode remains selected.
        void video.play().catch(() => {});
      }
    };

    window.addEventListener("pagehide", onPageHide);
    document.addEventListener("visibilitychange", onVisibilityChange);
    video.addEventListener("loadedmetadata", resume);
    video.addEventListener("durationchange", resumeHandoff);
    video.addEventListener("error", onError);
    video.addEventListener("timeupdate", onTimeUpdate);
    video.addEventListener("pause", onPause);
    video.addEventListener("ended", onEnded);

    const loadNative = () => {
      disposeNativeAudio = observeNativeAudio(video, url, titleTrackKey, setNativeAudio);
      nativeSubtitleOwner.current = observeNativeSubtitles(video, url, titleTrackKey,
        () => externalSubtitleRef.current?.track, setNativeSubtitles);
      video.src = url;
      startContinuation();
    };
    const playbackHeaders=relay.url?{}:selected?.headers||{};
    // Newly recognized extensionless HLS must not send private headers directly
    // to child playlists or segments; the relay scopes those by origin.
    const hintedOnlyHls = selected?.hlsHint === true && !mediaUsesHls(selected.url);
    if (Object.keys(playbackHeaders).length && (hintedOnlyHls || !(isHls && Hls.isSupported()))) {
      setPlayerError("此来源要求额外请求头；请先登录家庭服务器，启用当前浏览器的媒体中转适配。");
    } else if (isHls && !Object.keys(playbackHeaders).length && (!hintedOnlyHls || !Hls.isSupported()) && video.canPlayType("application/vnd.apple.mpegurl")) {
      loadNative();
    } else if (isHls && Hls.isSupported()) {
      hls = new Hls({ enableWorker: true, xhrSetup: (xhr) => { for (const [key, value] of Object.entries(playbackHeaders)) xhr.setRequestHeader(key, value); } });
      const owner = hls;
      hlsOwner.current = owner;
      const updateAudio = () => {
        if (hlsOwner.current === owner) {
          setHlsAudio({owner, tracks: [...owner.audioTracks], selected: owner.audioTrack});
        }
      };
      const preferences = readTrackPreferences(titleTrackKey);
      const override = {audio: false, subtitle: false};
      hlsTrackOverride.current = override;
      let restoreAudio = Boolean(preferences.audio);
      let restoreSubtitles = Boolean(preferences.subtitle);
      owner.on(Hls.Events.AUDIO_TRACKS_UPDATED, () => {
        updateAudio();
        if (!restoreAudio || override.audio || !owner.audioTracks.length) return;
        // Apply after hls.js finishes the current group's default selection.
        // A later level can expose a different group, so stay pending until a unique match.
        queueMicrotask(() => {
          if (!restoreAudio || override.audio || hlsOwner.current !== owner) return;
          const index = matchingTrack(owner.audioTracks, preferences.audio);
          if (index < 0) return;
          restoreAudio = false;
          owner.audioTrack = index;
          updateAudio();
        });
      });
      owner.on(Hls.Events.AUDIO_TRACK_SWITCHING, updateAudio);
      owner.on(Hls.Events.AUDIO_TRACK_SWITCHED, updateAudio);
      const updateSubtitles = () => {
        if (hlsOwner.current === owner) {
          setHlsSubtitles({owner, tracks: [...owner.subtitleTracks], selected: owner.subtitleTrack});
        }
      };
      owner.on(Hls.Events.SUBTITLE_TRACKS_UPDATED, () => {
        updateSubtitles();
        if (!restoreSubtitles || override.subtitle || !owner.subtitleTracks.length) return;
        queueMicrotask(() => {
          if (!restoreSubtitles || override.subtitle || hlsOwner.current !== owner || externalSubtitleRef.current) return;
          const choice = preferences.subtitle;
          const index = matchingTrack(owner.subtitleTracks, choice === "off" ? undefined : choice);
          if (choice !== "off" && index < 0) return;
          restoreSubtitles = false;
          owner.subtitleDisplay = index >= 0;
          owner.subtitleTrack = index;
          updateSubtitles();
        });
      });
      owner.on(Hls.Events.SUBTITLE_TRACK_SWITCH, updateSubtitles);
      hls.on(Hls.Events.MEDIA_ATTACHED, (_, {media}) => {
        if (hlsOwner.current !== owner || media !== video) return;
        startContinuation();
        if (media.currentSrc.startsWith("blob:")) {
          hlsSkipSource.current = {url: new URL(url, document.baseURI).href, objectURL: media.currentSrc,
            live: hls?.latestLevelDetails?.live ?? null};
        }
      });
      hls.on(Hls.Events.LEVEL_LOADED, (_, {details}) => {
        if (hlsOwner.current !== owner || owner.media !== video || !video.currentSrc.startsWith("blob:")) return;
        hlsSkipSource.current = {url: new URL(url, document.baseURI).href,
          objectURL: video.currentSrc, live: details.live};
      });
      hls.loadSource(url);
      hls.attachMedia(video);
      hls.on(Hls.Events.ERROR, (_, detail) => {
        if (detail.fatal) setPlayerError("HLS 播放失败，请检查源地址、格式和跨域限制。");
      });
    } else if (isHls) {
      setPlayerError("当前浏览器不支持该 HLS 视频。");
    } else {
      loadNative();
    }

    return () => {
      disposeNativeAudio?.();
      nativeSubtitleOwner.current?.dispose();
      nativeSubtitleOwner.current = null;
      remember(true);
      window.removeEventListener("pagehide", onPageHide);
      document.removeEventListener("visibilitychange", onVisibilityChange);
      video.removeEventListener("loadedmetadata", resume);
      video.removeEventListener("durationchange", resumeHandoff);
      video.removeEventListener("error", onError);
      video.removeEventListener("timeupdate", onTimeUpdate);
      video.removeEventListener("pause", onPause);
      video.removeEventListener("ended", onEnded);
      if (hls) {
        hlsOwner.current = null;
        hls.destroy();
      }
      hlsSkipSource.current = null;
      video.pause();
      video.removeAttribute("src");
      video.load();
    };
  }, [selected, localVideo, titleTrackKey, playbackGeneration,relay.required,relay.url,relay.hls,relay.error]);

  function selectHlsAudio(value: string) {
    if (value === "" || !hlsAudio || hlsAudio.owner !== hlsOwner.current) return;
    const {owner, tracks} = hlsAudio;
    const index = Number(value);
    const track = tracks[index];
    // An HLS level change can replace the audio group before React renders it.
    if (!Number.isInteger(index) || !track || owner.audioTracks[index] !== track) return;
    hlsTrackOverride.current.audio = true;
    owner.audioTrack = index;
    const identity = trackIdentity(track);
    saveTrackPreference(titleTrackKey, "audio", matchingTrack(tracks, identity) === index ? identity : undefined);
    setHlsAudio({owner, tracks: [...owner.audioTracks], selected: owner.audioTrack});
  }

  function selectHlsSubtitle(value: string) {
    if (subtitleUrl || !hlsSubtitles || hlsSubtitles.owner !== hlsOwner.current) return;
    const {owner, tracks} = hlsSubtitles;
    const index = Number(value);
    if (value === "" || !Number.isInteger(index) ||
        (index !== -1 && (!tracks[index] || owner.subtitleTracks[index] !== tracks[index]))) return;
    resourceRequests.current.subtitle?.abort();
    hlsTrackOverride.current.subtitle = true;
    owner.subtitleDisplay = index !== -1;
    owner.subtitleTrack = index;
    const identity = trackIdentity(tracks[index]);
    saveTrackPreference(titleTrackKey, "subtitle",
      index === -1 ? "off" : matchingTrack(tracks, identity) === index ? identity : undefined);
    setHlsSubtitles({owner, tracks: [...owner.subtitleTracks], selected: owner.subtitleTrack});
  }

  function playLocalFiles(files: FileList | null) {
    if (!files?.length) return;
    try {
      const {media, subtitles} = localPlaybackFiles(Array.from(files));
      const url = URL.createObjectURL(media);
      setError("");
      setPlaybackGeneration(value => value + 1);
      setSelected(null);
      replaceEpisodeOwner();
      setTitleTrackKey(undefined);
      applyPlaybackSpeed(1);
      clearPlaybackResources();
      setLocalVideo({url, name: media.name, subtitles});
    } catch (err) {
      setError(err instanceof Error ? err.message : "无法打开本地媒体。");
    }
    // Browser object URLs do not survive refresh, and must never appear in recent/favorites.
  }

  async function importSubtitle(file: File | undefined) {
    if (!file) return;
    const signal = beginResourceRequest("subtitle");
    if (file.size > 1_048_576) {
      setError("字幕文件不可超过 1 MiB。");
      return;
    }
    try {
      const bytes = await file.arrayBuffer();
      if (signal.aborted) return;
      const vtt = toWebVtt(decodeCaptionFile(new Uint8Array(bytes), captionEncoding), file.name);
      setSubtitleOffset(0);
      setSubtitleOriginal(vtt);
      setSubtitleName(file.name);
      setError("");
    } catch (err) {
      if (!signal.aborted) setError(err instanceof Error ? err.message : "无法读取字幕");
    }
  }

  async function loadSubtitleSource(url: string, name: string) {
    const signal = beginResourceRequest("subtitle");
    try {
      const result = await requestJson<{content: string}>("/api/v1/resources/text", {url}, signal);
      if (signal.aborted) return;
      const supported = captionFileExtension;
      const filename = supported.test(name) ? name : new URL(url).pathname;
      setSubtitleOriginal(toWebVtt(result.content, supported.test(filename) ? filename : "remote.srt"));
      setSubtitleOffset(0);
      setSubtitleName(name);
    } catch (err) {
      if (!signal.aborted) setError(err instanceof Error ? err.message : "字幕加载失败");
    }
  }

  async function loadDanmakuFile(file: File) {
    const signal = beginResourceRequest("danmaku");
    setProviderDanmakuNotice(null);
    try {
      if (file.size > 2_097_152) throw new Error("弹幕最多 2 MiB");
      const text = await file.text();
      if (signal.aborted) return;
      setDanmaku(parseDanmaku(text));
      setError("");
    } catch (err) {
      if (!signal.aborted) setError(err instanceof Error ? err.message : "弹幕导入失败");
    }
  }

  async function automaticMatch(query: EpisodeDanmakuQuery, signal: AbortSignal) {
    const {name, episode} = query;
    if (!name.trim() || [name, episode].some(value => value.length > 160 || /[\x00-\x1f\x7f-\x9f]/.test(value))) return;
    const {providerId} = query;
    const approved = providerDanmakuPreferences.current.useApproved &&
      typeof providerId === "string" && providerId.length === 64 && /^[a-f0-9]+$/.test(providerId);
    const first = (await requestJson<DanmakuSource[]>("/api/v1/danmaku/search",
      {name: name.trim(), episode: episode.trim(), ...(approved ? {providerId} : {})}, signal))[0];
    return !signal.aborted && first && validMediaUrl(first.url) ? first.url : undefined;
  }

  async function loadComments(url: string, signal: AbortSignal) {
    const result = await requestJson<{content: string}>("/api/v1/resources/text", {url}, signal);
    return signal.aborted ? [] : parseDanmaku(result.content);
  }

  async function loadCombinedDanmaku(attachedURL: string | undefined, query: EpisodeDanmakuQuery,
                                      mode: "merge" | "replace") {
    const signal = beginResourceRequest("danmaku");
    automaticDanmakuRequest.current = {kind: "combined", signal};
    let attached: DanmakuComment[] = [], searched: DanmakuComment[] = [];
    function update() {
      if (signal.aborted) return;
      setDanmaku(mode === "replace" ? (searched.length ? searched : attached) : combineDanmaku(attached, searched));
    }
    const results = await Promise.allSettled([
      (async () => {
        if (!attachedURL) return;
        attached = await loadComments(attachedURL, signal);
        update();
      })(),
      (async () => {
        const url = await automaticMatch(query, signal);
        if (!url || url === attachedURL || signal.aborted) return;
        searched = await loadComments(url, signal);
        update();
      })()
    ]);
    if (!signal.aborted && results.some(result => result.status === "rejected")) {
      setProviderDanmakuNotice({kind: "combined", message: "部分自动弹幕未能加载，可手动选择来源重试。"});
    }
    if (automaticDanmakuRequest.current?.signal === signal) automaticDanmakuRequest.current = null;
  }

  async function loadDanmakuSource(source: string | EpisodeDanmakuQuery, automatic?: AutomaticDanmakuKind) {
    const signal = beginResourceRequest("danmaku");
    if (automatic) automaticDanmakuRequest.current = {kind: automatic, signal};
    setProviderDanmakuNotice(null);
    try {
      const url = typeof source === "string" ? source : await automaticMatch(source, signal);
      if (!url || signal.aborted) return;
      const comments = await loadComments(url, signal);
      if (!signal.aborted) setDanmaku(comments);
    } catch (err) {
      if (signal.aborted) return;
      if (automatic) setProviderDanmakuNotice({kind: automatic, message: automatic === "attached"
        ? "未能自动加载站点弹幕，可手动选择来源重试。"
        : "未能自动搜索弹幕，可检查服务器配置或手动搜索。"});
      else setError(err instanceof Error ? err.message : "弹幕加载失败");
    } finally {
      if (automaticDanmakuRequest.current?.signal === signal) automaticDanmakuRequest.current = null;
    }
  }

  function stopAutomaticDanmaku(kind?: AutomaticDanmakuKind) {
    const pending = automaticDanmakuRequest.current;
    if (pending && (!kind || pending.kind === kind || pending.kind === "combined")) {
      const request = resourceRequests.current.danmaku;
      if (request?.signal === pending.signal) request.abort();
      automaticDanmakuRequest.current = null;
    }
    setProviderDanmakuNotice(current => !kind || current?.kind === kind ||
      (current?.kind === "combined" && kind !== "combined") ? null : current);
  }

  function changeApprovedDanmakuProvider(enabled: boolean) {
    providerDanmakuPreferences.current.useApproved = enabled;
    setUseApprovedDanmakuProvider(enabled);
    stopAutomaticDanmaku("search");
    try { localStorage.setItem(approvedDanmakuProviderKey, enabled ? "on" : "off"); } catch { /* session only */ }
  }

  function changeDanmakuWithAttached(value: string) {
    const mode = withAttached(value);
    providerDanmakuPreferences.current.withAttached = mode;
    setDanmakuWithAttached(mode);
    stopAutomaticDanmaku("combined");
    try { localStorage.setItem(danmakuWithAttachedKey, mode); } catch { /* session only */ }
  }

  function changeAutomaticDanmaku(kind: "attached" | "search", enabled: boolean) {
    if (kind === "attached") {
      providerDanmakuPreferences.current.auto = enabled;
      setProviderDanmakuAuto(enabled);
    } else {
      providerDanmakuPreferences.current.search = enabled;
      setProviderDanmakuSearch(enabled);
    }
    try {
      localStorage.setItem(kind === "attached" ? providerDanmakuAutoKey : providerDanmakuSearchKey, enabled ? "on" : "off");
    } catch { /* session only */ }
    if (!enabled) stopAutomaticDanmaku(kind);
  }

  async function enterFullscreen() {
    const video = videoRef.current;
    if (!video) return;
    if (!video.parentElement?.requestFullscreen) {
      setPlayerError("此浏览器请使用视频原生的全屏按钮。");
      return;
    }
    try { await video.parentElement!.requestFullscreen(); } catch {
      setPlayerError("浏览器拒绝进入全屏，请检查权限和用户交互限制。");
    }
  }

  async function enterPictureInPicture() {
    const video = videoRef.current;
    if (!video || !document.pictureInPictureEnabled || !video.requestPictureInPicture) {
      setPlayerError("此浏览器不支持网页画中画，请使用视频原生控件。");
      return;
    }
    try { await video.requestPictureInPicture(); } catch {
      setPlayerError("画中画无法启动，请先播放视频并检查浏览器限制。");
    }
  }

  async function importPlaylist() {
    setBusy(true);
    setError("");
    try {
      const parsed = await postText<PlaylistResult>("/api/v1/playlists/parse", rawText);
      const decision = replacePlaylistChannels(libraryRef.current, parsed);
      if (decision.warning) setError(decision.warning);
      if (!decision.applied) return;
      const channels = decision.state.channels;
      setLibrary((state) => ({ ...state, channels }));
      setPlaylistGuide(parsed.epgSuggestion ? { channels, url: parsed.epgSuggestion } : null);
      cancelResourceRequests(resourceRequests.current);
      setSelected(null);
      setCollection("all");
      setFilter("");
    } catch (err) {
      setError(err instanceof Error ? err.message : "导入失败");
    } finally {
      setBusy(false);
    }
  }

  async function inspectConfig() {
    setBusy(true);
    setError("");
    setCatalog(null);
    setPreview(null);
    try {
      const [inspection, normalized] = await Promise.all([
        postText<ConfigPreview>("/api/v1/configs/inspect", configText),
        postText<CatalogPreview>("/api/v1/catalog/preview", configText)
      ]);
      setPreview(inspection);
      setCatalog(normalized);
    } catch (err) {
      setError(err instanceof Error ? err.message : "配置解析失败");
    } finally {
      setBusy(false);
    }
  }

  function openManual() {
    const url = manualUrl.trim();
    if (!validMediaUrl(url)) {
      setError("请输入完整的 HTTP(S) 地址，且不要在 URL 中嵌入用户名或密码。");
      return;
    }
    playChannel({ name: "自定义播放地址", group: "Manual", url });
  }

  async function importFile(file: File | undefined) {
    if (!file) return;
    setError("");
    if (file.size > 1_048_576) {
      setError("文件不可超过 1 MiB。");
      return;
    }
    try {
      const content = await file.text();
      if (tab === "playlist") setRawText(content);
      else setConfigText(content);
    } catch {
      setError("无法读取所选文件。");
    }
  }

  function downloadPlaylist() {
    if (!channels.length) {
      setError("尚无频道可导出。");
      return;
    }
    const url = URL.createObjectURL(new Blob([exportM3u(channels)], { type: "audio/x-mpegurl;charset=utf-8" }));
    const anchor = document.createElement("a");
    anchor.href = url;
    anchor.download = "tv-next-playlist.m3u";
    document.body.appendChild(anchor);
    anchor.click();
    anchor.remove();
    window.setTimeout(() => URL.revokeObjectURL(url), 30_000);
    // Export includes source URLs and query-string tokens. Treat the file as private.
  }

  function resetLibrary() {
    if (!window.confirm("清空当前浏览器内的频道、收藏、最近播放及进度？此操作不可撤销。")) return;
    cancelResourceRequests(resourceRequests.current);
    setSelected(null);
    setPlaylistGuide(null);
    setLibrary(emptyLibrary());
    setRawText("");
    setFilter("");
  }

  return (
    <div className="layout">
      <a className="skip-link" href="#main-content">跳转到主要内容</a>
      <aside className="sidebar">
        <div className="brand"><span className="brand-mark">▶</span><div><strong>TV-Next</strong><small>Personal media workspace</small></div></div>
        <p className="side-heading">LIBRARY</p>
        <button className={tab === "playlist" && collection === "all" ? "nav active" : "nav"} aria-pressed={tab === "playlist" && collection === "all"} onClick={() => { setTab("playlist"); setCollection("all"); setError(""); }}>☷ <span>播放列表</span></button>
        <button className={tab === "playlist" && collection === "favorites" ? "nav active" : "nav"} aria-pressed={tab === "playlist" && collection === "favorites"} onClick={() => { setTab("playlist"); setCollection("favorites"); setError(""); }}>☆ <span>我的收藏</span> <small>{library.favorites.length}</small></button>
        <button className={tab === "playlist" && collection === "recent" ? "nav active" : "nav"} aria-pressed={tab === "playlist" && collection === "recent"} onClick={() => { setTab("playlist"); setCollection("recent"); setError(""); }}>◷ <span>最近播放</span></button>
        <p className="side-heading">TOOLS</p>
        <button className={tab === "config" ? "nav active" : "nav"} aria-pressed={tab === "config"} onClick={() => { setTab("config"); setError(""); }}>⚙ <span>配置检查</span></button>
        <button className={tab === "media" ? "nav active" : "nav"} aria-pressed={tab === "media"} onClick={() => { setTab("media"); setError(""); }}>▣ <span>影视目录</span></button>
        <button className={tab === "epg" ? "nav active" : "nav"} aria-pressed={tab === "epg"} onClick={() => { setTab("epg"); setError(""); }}>▤ <span>直播节目表</span></button>
        <button className={tab === "home" ? "nav active" : "nav"} aria-pressed={tab === "home"} onClick={() => setTab("home")}>⌂ <span>家庭服务器</span></button>
        <div className="side-bottom"><p>Phase 1 · Local library</p><small>资料仅保存在此浏览器。不会自动同步到服务器。</small></div>
      </aside>
      <main id="main-content" tabIndex={-1}>
        <header><div><p className="eyebrow">TV-NEXT / PLAYER</p><h1>你的媒体，随处播放。</h1><p className="subtitle">M3U 频道 · 收藏 · 最近播放 · 点播断点续播</p></div><span className="tag">P1 PREVIEW</span></header>
        {error && <div className="alert" role="alert">{error}</div>}
        {storageWarning && <div className="alert" role="status">{storageWarning}</div>}
        <section className="player-card">
          <div className="player-header"><span className="small-dot" /> {localVideo?.name || selected?.name || "尚未选择媒体"} <span className="player-type">{localVideo ? "LOCAL / NOT SAVED" : "HTTP(S) · HLS / MP4"}</span></div>
          <div className="video-stage">
          <video ref={videoRef} controls playsInline preload="metadata" aria-label="视频播放器" style={{objectFit: videoFit}}>
            {subtitleUrl && <track key={subtitleUrl} ref={externalSubtitleRef} kind="subtitles" label="外置字幕" srcLang="zh" src={subtitleUrl} default />}
          </video>
          <DanmakuOverlay video={videoRef} comments={danmaku} settings={danmakuSettings} modeMask={danmakuModes} timing={danmakuTiming} lineLimits={danmakuLines}/>
          </div>
          {playerError && <p className="player-error" role="alert">{playerError}</p>}
          {(selected || localVideo) && <div className="player-actions">
            <button className="secondary" onClick={() => void enterFullscreen()}>⛶ 全屏</button>
            <button className="secondary" onClick={() => void enterPictureInPicture()}>▣ 画中画</button>
            <HoldPlaybackSpeed key={JSON.stringify([playbackGeneration, selected?.url, localVideo?.url, relay.url, playbackSpeed])} video={videoRef} />
            <label>画面比例
              <select value={videoFit} onChange={event => {
                const fit = pictureFit(event.target.value);
                setVideoFit(fit);
                try { localStorage.setItem(pictureFitKey, fit); } catch { /* Still usable with storage disabled. */ }
              }}>
                <option value="contain">适应（保持比例）</option>
                <option value="fill">拉伸（铺满）</option>
                <option value="cover">裁切（保持比例）</option>
              </select>
            </label>
            {liveNeighbors && <>
              <button className="secondary" disabled={!liveNeighbors.previous}
                onClick={() => { if (liveNeighbors.previous) playChannel(liveNeighbors.previous); }}>上一频道</button>
              <button className="secondary" disabled={!liveNeighbors.next}
                onClick={() => { if (liveNeighbors.next) playChannel(liveNeighbors.next); }}>下一频道</button>
            </>}
            {activeLiveLine >= 0 && <label>
              <input type="checkbox" checked={liveAcrossGroups} onChange={event => {
                const enabled = event.target.checked;
                setLiveAcrossGroups(enabled);
                try { localStorage.setItem(liveAcrossGroupsKey, enabled ? "on" : "off"); } catch { /* Still usable with storage disabled. */ }
              }}/>
              跨分组切台
            </label>}
            {liveLines.length > 1 && activeLiveLine >= 0 && <label>直播线路
              <select value={activeLiveLine} onChange={event => {
                const line = liveLines[Number(event.target.value)];
                if (line && line !== selected) playChannel(line);
              }}>
                {liveLines.map((_, index) => <option key={index} value={index}>线路 {index + 1}</option>)}
              </select>
            </label>}
            {hlsAudio && hlsAudio.tracks.length > 1 && <label>HLS 音轨
              <select value={hlsAudio.tracks[hlsAudio.selected] ? String(hlsAudio.selected) : ""}
                onChange={event => selectHlsAudio(event.target.value)}>
                <option value="" disabled>等待音轨</option>
                {hlsAudio.tracks.map((track, index) => <option key={index} value={index}>
                  {index + 1}. {track.name || "未命名"}{track.lang ? `（${track.lang}）` : ""}
                </option>)}
              </select>
            </label>}
            {nativeAudio && <label>音轨
              <select value={nativeAudio.selected >= 0 ? String(nativeAudio.selected) : ""}
                onChange={event => { if (event.target.value !== "") nativeAudio.choose(Number(event.target.value)); }}>
                <option value="" disabled>等待音轨</option>
                {nativeAudio.tracks.map((track, index) => <option key={index} value={index}>
                  {index + 1}. {track.name || "未命名"}{track.lang ? `（${track.lang}）` : ""}
                </option>)}
              </select>
            </label>}
            {!!hlsSubtitles?.tracks.length && <label>HLS 字幕
              <select disabled={!!subtitleUrl}
                value={!subtitleUrl && hlsSubtitles.tracks[hlsSubtitles.selected] ? String(hlsSubtitles.selected) : "-1"}
                onChange={event => selectHlsSubtitle(event.target.value)}>
                <option value="-1">{subtitleUrl ? "正在使用外置字幕" : "关闭内嵌字幕"}</option>
                {hlsSubtitles.tracks.map((track, index) => <option key={index} value={index}>
                  {index + 1}. {track.name || "未命名"}{track.lang ? `（${track.lang}）` : ""}
                </option>)}
              </select>
            </label>}
            {nativeSubtitles && <label>内嵌字幕
              <select disabled={!!subtitleUrl || nativeSubtitles.external} value={String(nativeSubtitles.selected)}
                onChange={event => {
                  if (event.target.value === "") return;
                  resourceRequests.current.subtitle?.abort();
                  nativeSubtitles.choose(Number(event.target.value));
                }}>
                <option value="-1">{subtitleUrl ? "正在使用外置字幕" : "关闭内嵌字幕"}</option>
                {nativeSubtitles.tracks.map((track, index) => <option key={index} value={index}>
                  {index + 1}. {track.name || "未命名"}{track.lang ? `（${track.lang}）` : ""}
                </option>)}
              </select>
            </label>}
            <label>本地字幕编码 <select value={captionEncoding} onChange={event =>
              setCaptionEncoding(event.target.value === "gb18030" ? "gb18030" : "unicode")}>
              <option value="unicode">Unicode（UTF-8 / 带 BOM 的 UTF-16）</option>
              <option value="gb18030">GB18030 / GBK</option>
            </select></label>
            <label className="file-picker">加载 SRT / VTT / ASS / SSA / TTML
              <input type="file" accept=".srt,.vtt,.ass,.ssa,.ttml,.dfxp,.xml,text/vtt,application/x-subrip" onChange={(e) => { void importSubtitle(e.target.files?.[0]); e.target.value = ""; }} />
            </label>
            {!!localVideo?.subtitles.length && <details>
              <summary>选择随片字幕</summary>
              {localVideo.subtitles.map((file, index) => <button key={index} onClick={() => void importSubtitle(file)}>
                {file.name}
              </button>)}
            </details>}
            {selected?.subtitles?.map((source,i)=><button key={i} onClick={()=>void loadSubtitleSource(source.url,source.name)}>{source.name}</button>)}
            {subtitleUrl && <label>字幕偏移（正值延后） <input aria-label="字幕偏移" type="range" min="-10" max="10" step="0.5" value={subtitleOffset} onChange={(e) => setSubtitleOffset(Number(e.target.value))} /> {subtitleOffset.toFixed(1)} 秒</label>}
            {subtitleUrl && <button className="secondary" onClick={() => {
              resourceRequests.current.subtitle?.abort();
              setSubtitleOriginal(""); setSubtitleUrl(null); setSubtitleName(""); setSubtitleOffset(0);
            }} title={subtitleName}>移除字幕</button>}
            {subtitleOriginal && !selected?.timeshift && !selected?.replay &&
              <CaptionTranscript key={playbackGeneration + ":" + subtitleName} vtt={subtitleOriginal} offset={subtitleOffset}
                videoRef={videoRef} playbackTime={() => {
                  const video = videoRef.current;
                  return video && video.readyState >= 1 && Number.isFinite(video.duration) ? video.currentTime : undefined;
                }}
                seek={position => !!videoRef.current && seekToTranscriptCue(videoRef.current, position)} />}
          </div>}
          {(selected || localVideo) && <details className="danmaku-controls"><summary>弹幕 · {danmaku.length} 条</summary>
            <label className="file-picker">导入弹幕 XML / JSON<input type="file" accept=".xml,.json" onChange={e=>{const f=e.target.files?.[0]; if(f)void loadDanmakuFile(f);e.target.value="";}}/></label>
            {selected?.danmaku?.map((source,i)=><button key={i} onClick={()=>void loadDanmakuSource(source.url)}>{source.name}</button>)}
            <label><input type="checkbox" checked={danmakuSettings.enabled} onChange={e=>{
              const enabled = e.target.checked;
              providerDanmakuPreferences.current.display = enabled;
              setDanmakuSettings(s=>({...s,enabled}));
              if (!enabled) stopAutomaticDanmaku();
            }}/>显示弹幕</label>
            <fieldset>
              <legend>弹幕类型</legend>
              {danmakuModeChoices.map(({mode, bit, label}) => <label key={mode}>
                <input type="checkbox" checked={(danmakuModes & bit) !== 0} onChange={e => {
                  const checked = e.target.checked;
                  setDanmakuModes(current => checked ? current | bit : current & ~bit);
                }}/>{label}
              </label>)}
            </fieldset>
            <label><input type="checkbox" checked={providerDanmakuAuto} onChange={e=>changeAutomaticDanmaku("attached", e.target.checked)}/>自动加载站点附带弹幕</label>
            <p className="hint">下次选集时，通过服务器加载该集附带的第一个弹幕源。</p>
            <label><input type="checkbox" checked={providerDanmakuSearch} onChange={e=>changeAutomaticDanmaku("search", e.target.checked)}/>无附带弹幕时自动搜索</label>
            <label><input type="checkbox" checked={useApprovedDanmakuProvider} disabled={!providerDanmakuSearch}
              onChange={e=>changeApprovedDanmakuProvider(e.target.checked)}/>优先使用获准的订阅弹幕接口</label>
            <p className="hint">开启后，下次自动搜索会把片名和集数发给管理员批准的订阅接口；没有获准接口时仍使用服务器默认接口。</p>
            <label>已有站点弹幕时<select value={danmakuWithAttached} disabled={!providerDanmakuSearch}
              onChange={e=>changeDanmakuWithAttached(e.target.value)}>
              <option value="only-attached">不自动搜索</option><option value="merge">搜索并合并</option><option value="replace">搜索并优先显示结果</option>
            </select></label>
            <p className="hint">自动搜索会把片名和集数发送到服务器配置的弹幕接口。默认只搜索没有附带弹幕的剧集。</p>
            <DanmakuSearch key={playbackGeneration} playback={playbackSelection.current.signal}
              onSelect={url => void loadDanmakuSource(url)}/>
            {providerDanmakuNotice && <p className="hint" role="status">{providerDanmakuNotice.message}</p>}
            {!!danmaku.length && !selected?.replay && !selected?.timeshift &&
              <DanmakuTranscript key={playbackGeneration} comments={danmaku} offset={danmakuSettings.offset}
                modeMask={danmakuModes} blocked={danmakuSettings.blocked}
                seek={position => !!videoRef.current && seekToTranscriptCue(videoRef.current, position)} />}
            <label>透明度<input type="range" min="0.1" max="1" step="0.1" value={danmakuSettings.opacity} onChange={e=>setDanmakuSettings(s=>({...s,opacity:Number(e.target.value)}))}/></label>
            <label>字号<input type="range" min="12" max="40" value={danmakuSettings.fontSize} onChange={e=>setDanmakuSettings(s=>({...s,fontSize:Number(e.target.value)}))}/></label>
            <label>显示区域<select value={danmakuSettings.area} onChange={e=>setDanmakuSettings(s=>({...s,area:Number(e.target.value)}))}><option value="0.25">1/4 屏</option><option value="0.5">半屏</option><option value="1">全屏</option></select></label>
            <label>滚动弹幕时长<input type="range" min="3" max="15" value={danmakuSettings.duration} onChange={e=>setDanmakuSettings(s=>({...s,duration:Number(e.target.value)}))}/></label>
            <label>固定弹幕时长（秒）<input type="range" step="1"
              min={danmakuTimingLimits.fixedDuration.min} max={danmakuTimingLimits.fixedDuration.max}
              value={danmakuTiming.fixedDuration} onChange={e=>{const value = Number(e.target.value);
                setDanmakuTiming(s=>({...s,fixedDuration:boundedDanmakuTiming("fixedDuration", value)}));}}/></label>
            <label>同屏弹幕上限<input type="range" step="1"
              min={danmakuTimingLimits.maxOnScreen.min} max={danmakuTimingLimits.maxOnScreen.max}
              value={danmakuTiming.maxOnScreen} onChange={e=>{const value = Number(e.target.value);
                setDanmakuTiming(s=>({...s,maxOnScreen:boundedDanmakuTiming("maxOnScreen", value)}));}}/></label>
            {danmakuLineChoices.map(({key, label, max}) => <label key={key}>{label}
              <select value={danmakuLines[key]} onChange={e=>{const value = Number(e.target.value);
                setDanmakuLines(current=>({...current, [key]:value}));}}>
                <option value="0">自动</option>
                {Array.from({length:max}, (_, index) => <option key={index+1} value={index+1}>{index+1}</option>)}
              </select></label>)}
            <label>偏移（秒）<input type="number" min="-120" max="120" value={danmakuSettings.offset} onChange={e=>setDanmakuSettings(s=>({...s,offset:Math.max(-120,Math.min(120,Number(e.target.value)||0))}))}/></label>
            <label>屏蔽词（逗号分隔）<input maxLength={1000} value={danmakuSettings.blocked} onChange={e=>setDanmakuSettings(s=>({...s,blocked:e.target.value}))}/></label>
            <button onClick={() => {
              resourceRequests.current.danmaku?.abort();
              setProviderDanmakuNotice(null);
              setDanmaku([]);
            }}>清空弹幕</button>
          </details>}
          {selected && <LiveReplayControls channel={selected} session={homeSession} onPlay={playChannel}
            cancellationKey={playbackGeneration} playbackSignal={playbackSelection.current.signal}
            offerRetry={Boolean(playerError) && !relay.pending} />}
          {selected && !localVideo && !selected.replay && !selected.timeshift && <ProviderSkipControls
            key={`${playbackGeneration}:${relay.url ?? ""}`} video={videoRef} segments={selected.skipSegments} hlsSource={hlsSkipSource}
            mediaURL={relay.required ? relay.url ?? null : selected.url} />}
          {selected && titleTrackKey && episodeOwner.current && !localVideo && !selected.replay && !selected.timeshift &&
            <SubscriptionOpeningControls key={`${titleTrackKey}:${playbackGeneration}:${relay.url ?? ""}`}
              titleKey={titleTrackKey} video={videoRef} signal={episodeOwner.current.controller.signal}
              automaticOpeningAvailable={!mediaUsesHls(selected.url, relay.hls, selected.hlsHint)}
              mediaURL={relay.required ? relay.url ?? null : selected.url} hlsSource={hlsSkipSource} />}
          {selected && <div className="player-actions">
            <button className="secondary" onClick={() => setLibrary((state) => toggleFavorite(state, selected.url))}>
              {library.favorites.includes(selected.url) ? "★ 取消收藏" : "☆ 收藏此频道"}
            </button>
            <label>播放速度 <select value={playbackSpeed} onChange={(event) => {
              const speed = Number(event.target.value);
              if (!isPlaybackSpeed(speed)) return;
              applyPlaybackSpeed(speed);
              if (episodeOwner.current && !selected.replay && !selected.timeshift) {
                saveTrackPreference(titleTrackKey, "speed", speed === 1 ? undefined : speed);
              }
            }}>
              {playbackSpeeds.map(speed => <option key={speed} value={speed}>{speed}×</option>)}
            </select></label>
            {library.positions[selected.url] && <span className="resume-note">已保存进度 {Math.floor(library.positions[selected.url] / 60)} 分钟</span>}
          </div>}
        </section>
        <div className="quick-play"><label htmlFor="manual-url">快速播放</label><div className="inline-controls"><input id="manual-url" type="url" placeholder="https://example.org/video.m3u8" value={manualUrl} onChange={(e) => setManualUrl(e.target.value)} onKeyDown={(e) => { if (e.key === "Enter") openManual(); }}/><button className="primary" onClick={openManual}>播放 URL →</button></div>
          <div className="local-file-actions">
            <label className="file-picker">从本机播放视频 / 音频
              <input type="file" multiple accept="video/mp4,video/quicktime,video/webm,video/ogg,audio/*,.m4v,.mov,.mp4,.webm,.ogv,.ogg,.mp3,.m4a,.aac,.srt,.vtt,.ass,.ssa,.ttml,.dfxp,.xml" onChange={(e) => { playLocalFiles(e.target.files); e.target.value = ""; }}/>
            </label>
            <span className="hint">可同时选择一个媒体文件和多份字幕。文件仅在本机使用。</span>
          </div>
        </div>
        {tab === "home" ? <HomeServerPanel library={library} onRestore={state=>{setPlaylistGuide(null);setLibrary(state);}} session={homeSession} onSessionChange={setHomeSession} remoteState={remoteState}/> : tab === "media" ? <><SubscriptionBrowser session={homeSession} onPlay={playChannel} getPlaybackOwner={getPlaybackOwner} getPlaybackSignal={()=>playbackSelection.current.signal} onImport={(entries, url, sourceTimeZone)=>{
          const channels=entries.slice(0,1500);
          setLibrary(state=>({...state,channels}));
          setPlaylistGuide(channels.length&&(url||sourceTimeZone) ? {channels,url,sourceTimeZone} : null);
        }}/><CloudBrowser onPlay={playChannel}/><MediaBrowser onPlay={playChannel} /></> : tab === "epg" ? <EpgGuide channels={channels} onPlay={playChannel} session={homeSession} cancellationKey={playbackGeneration} suggestion={playlistGuide?.channels===channels ? playlistGuide.url : undefined} timeZoneSuggestion={playlistGuide?.channels===channels ? playlistGuide.sourceTimeZone : undefined} /> : tab === "config" ? <>
          <div className="section-heading"><h2>检查 FongMi JSON 配置</h2><span>STATIC INSPECTION ONLY</span></div>
          <section className="panel">
            <p className="hint">只展示站点、直播分组及 Spider 声明，不会运行 Java/JS/Python 插件或获取远程内容。</p>
            <textarea aria-label="JSON 配置内容" rows={7} spellCheck={false} value={configText} onChange={(event) => setConfigText(event.target.value)} placeholder={'{"sites":[],"lives":[]}'}/>
            <div className="panel-actions"><label className="file-picker">选择 JSON 文件<input type="file" accept=".json,application/json,text/plain" onChange={(event) => { void importFile(event.target.files?.[0]); event.target.value = ""; }}/></label><button disabled={busy} className="primary" onClick={() => void inspectConfig()}>{busy ? "检查中…" : "检查配置"}</button></div>
          </section>
          {preview && <section className="results"><div className="section-heading"><h2>配置概况</h2><span>NO CODE EXECUTION</span></div><div className="stats"><div><strong>{preview.sites.length}</strong><small>站点预览（最多 1000）</small></div><div><strong>{preview.liveGroupCount}</strong><small>直播分组</small></div><div><strong>{preview.spiderDeclared ? "Yes" : "No"}</strong><small>声明 Spider</small></div></div><div className="channel-list">{preview.sites.map((site, i) => <div className="channel" key={site.key + i}><span className="channel-avatar">◈</span><span className="channel-name"><strong>{site.name || site.key || "Unnamed"}</strong><small>type {site.type ?? "unknown"} · {site.key}</small></span></div>)}</div></section>}
          {catalog && <section className="results">
            <div className="section-heading"><h2>FongMi 站点目录</h2><span>{catalog.sites.length} SITES · PREVIEW ONLY</span></div>
            <p className="hint">这些站点尚未连接 Spider，不能搜索、展示影视内容或执行脚本。隐藏站点以灰色标记。</p>
            <div className="channel-list">{catalog.sites.map((site) =>
              <div className="channel" key={site.key}>
                <span className="channel-avatar">◈</span>
                <span className="channel-name">
                  <strong>{site.name}</strong>
                  <small>{site.key} · type {site.type ?? "unknown"} · {site.searchable ? "支持搜索（原配置声明）" : "原配置禁止搜索"}
                    {site.hidden ? " · 已隐藏" : ""}</small>
                  {site.categories.length > 0 && <small>分类：{site.categories.join(" / ")}</small>}
                </span>
              </div>
            )}</div>
            <div className="section-heading"><h2>直播目录</h2><span>{catalog.directPlayableChannelCount} DIRECT URLS</span></div>
            <p className="hint">仅纯 HTTP(S) 播放地址提供播放按钮；含特殊路由语法、额外请求头或 Spider 依赖的线路仍不能播放。</p>
            {catalog.liveSources.map((source, index) =>
              <div key={source.name + index} className="catalog-source">
                <h3>{source.name}</h3>
                {source.groups.map((group, groupIndex) =>
                  <div key={group.name + groupIndex}>
                    <p className="catalog-group-title">{group.name} · {group.channels.length} 个频道</p>
                    <div className="channel-list">
                      {group.channels.map((channel, channelIndex) =>
                        <div className="channel-line" key={channel.name + channelIndex}>
                          <div className="channel catalog-channel">
                            <span className="channel-name"><strong>{channel.name}</strong>
                              <small>{channel.sourceCount} 条配置线路</small>
                            </span>
                          </div>
                          {channel.directUrl
                            ? <button className="secondary" onClick={() => playChannel({
                                name: channel.name,
                                url: channel.directUrl!,
                                group: group.name
                              })}>播放</button>
                            : <span className="catalog-unavailable">需适配</span>}
                        </div>
                      )}
                    </div>
                  </div>
                )}
              </div>
            )}
            {catalog.warnings.map((warning, i) => <p className="hint" key={i}>{warning}</p>)}
          </section>}
        </> : <>
          <div className="section-heading"><h2>导入 M3U / TXT 播放列表</h2><span>{channels.length} CHANNELS</span></div>
          <section className="panel">
            <p className="hint">导入 .m3u 或无需请求头的 .txt 直播列表；新列表会替换当前频道，但不会清空收藏和历史。最多保存 1500 个频道。</p>
            <textarea aria-label="播放列表内容" spellCheck={false} rows={5} value={rawText} onChange={(event) => setRawText(event.target.value)} placeholder={'#EXTM3U\n#EXTINF:-1 group-title="Demo",My Channel\nhttps://example.org/stream.m3u8'}/>
            <div className="panel-actions"><label className="file-picker">选择播放列表文件<input type="file" accept=".m3u,.txt,text/plain" onChange={(event) => { void importFile(event.target.files?.[0]); event.target.value = ""; }}/></label><div className="inline-controls"><button className="secondary" disabled={!channels.length} onClick={downloadPlaylist}>导出 M3U</button><button disabled={busy} className="primary" onClick={() => void importPlaylist()}>{busy ? "解析中…" : "导入频道"}</button></div></div>
          </section>
          <section className="results">
            <div className="section-heading"><h2>{collection === "favorites" ? "我的收藏" : collection === "recent" ? "最近播放" : "频道列表"}</h2><span>{collection === "all" ? groups.length + " GROUPS" : displayed.length + " ITEMS"}</span></div>
            <div className="library-toolbar">
              <input className="filter-input" aria-label="搜索频道" placeholder="按名称、分组或频道号搜索…" value={filter} onChange={(event) => setFilter(event.target.value)} onKeyDown={(event) => {
                if (event.key === "Enter" && !event.repeat && !event.nativeEvent.isComposing && numberedTarget) {
                  event.preventDefault();
                  playChannel(numberedTarget);
                }
              }}/>
              {numberedTarget && <button className="secondary" onClick={() => playChannel(numberedTarget)}>播放此频道号</button>}
              <button className="secondary danger" onClick={resetLibrary}>清空本地媒体库</button>
            </div>
            {displayed.length === 0 && <p className="hint">{collection === "favorites" ? "还没有收藏的频道。" : collection === "recent" ? "还没有播放记录。" : "频道列表为空，请导入 M3U。"}</p>}
            <div className="channel-list">{displayed.map((channel, index) => {
              const number = numbers.get(channel) ?? declaredChannelNumber(channel.channelNumber);
              return <div className="channel-line" key={channel.url + index}>
                <button className={selected?.url === channel.url ? "channel selected" : "channel"} aria-pressed={selected?.url === channel.url} onClick={() => playChannel(channel)}>
                  <span className="channel-avatar">▶</span><span className="channel-name"><strong>{channel.name}</strong><small>{number && `频道 ${number} · `}{channel.group}{library.positions[channel.url] ? " · 已保存播放进度" : ""}</small></span><span className="channel-arrow">↗</span>
                </button>
                <button className="favorite-toggle" aria-label={library.favorites.includes(channel.url) ? "取消收藏 " + channel.name : "收藏 " + channel.name} aria-pressed={library.favorites.includes(channel.url)} onClick={() => setLibrary((state) => toggleFavorite(state, channel.url))}>
                  {library.favorites.includes(channel.url) ? "★" : "☆"}
                </button>
              </div>;
            })}</div>
          </section>
        </>}
        <footer>仅限你有权使用的媒体。收藏和播放进度保存在当前浏览器，可随时清空；共享设备请注意隐私。© 2026 TV-Next</footer>
      </main>
    </div>
  );
}
