import { postIosMessage } from "./detect";
import { getIosLocalOrigin } from "./proxyFetch";

export interface IosNativeAudioEvent {
  type:
    | "loadedmetadata"
    | "durationchange"
    | "canplay"
    | "playing"
    | "pause"
    | "waiting"
    | "timeupdate"
    | "seeked"
    | "ended"
    | "error";
  loadId?: number;
  currentTime?: number;
  duration?: number | null;
  bufferedEnd?: number;
  rate?: number;
  readyState?: number;
  paused?: boolean;
  ended?: boolean;
  code?: number;
  message?: string;
}

declare global {
  interface Window {
    __linerIosAudioEvent?: (event: IosNativeAudioEvent) => void;
  }
}

type IosAudioWindow = Window;

function inferExtFromMime(mimeType: string): string {
  const mime = mimeType.toLowerCase();
  if (mime.includes("mpeg") || mime.includes("mp3")) return "mp3";
  if (mime.includes("mp4") || mime.includes("m4a")) return "m4a";
  if (mime.includes("aac")) return "aac";
  if (mime.includes("wav")) return "wav";
  if (mime.includes("flac")) return "flac";
  return "m4a";
}

function clampVolume(value: number): number {
  if (!Number.isFinite(value)) return 1;
  return Math.max(0, Math.min(1, value));
}

export class IosNativeAudioElement extends EventTarget {
  public id = "liner-audio";
  public crossOrigin: string | null = "anonymous";
  public preload: "" | "none" | "metadata" | "auto" = "auto";

  private _src = "";
  private _loadId = 0;
  private _pendingBlobLoadId: number | null = null;
  private _pendingPlayLoadId: number | null = null;
  private _paused = true;
  private _ended = false;
  private _readyState = 0;
  private _networkState = 0;
  private _volume = 1;
  private _muted = false;
  private _playbackRate = 1;
  private _defaultPlaybackRate = 1;
  private _preservesPitch = true;
  private _duration = Number.NaN;
  private _bufferedEnd = 0;
  private _baseTimeSec = 0;
  private _anchorPerfMs = 0;
  private _isBuffering = false;
  private _error: { code: number; message: string } | null = null;

  constructor() {
    super();
    if (typeof window !== "undefined") {
      (window as IosAudioWindow).__linerIosAudioEvent = (ev) => {
        this.handleNativeEvent(ev);
      };
    }
  }

  public get src(): string {
    return this._src;
  }

  public set src(value: string) {
    const next = typeof value === "string" ? value : "";
    const seq = ++this._loadId;
    this._src = next;
    this._error = null;
    this._readyState = 0;
    this._networkState = next ? 2 : 0;
    this._ended = false;
    this._duration = Number.NaN;
    this._bufferedEnd = 0;
    this._baseTimeSec = 0;
    this._anchorPerfMs = performance.now();
    this._isBuffering = false;
    this._pendingBlobLoadId = null;
    this._pendingPlayLoadId = null;

    if (!next) {
      postIosMessage({ action: "audioStop" });
      return;
    }

    if (next.startsWith("blob:")) {
      this._pendingBlobLoadId = seq;
      void this.uploadBlobAndLoad(next, seq);
      return;
    }

    postIosMessage({ action: "audioLoad", url: next, loadId: seq });
  }

  public get currentSrc(): string {
    return this._src;
  }

  private async uploadBlobAndLoad(blobUrl: string, seq: number): Promise<void> {
    try {
      const blobRes = await fetch(blobUrl);
      const blob = await blobRes.blob();
      const ext = inferExtFromMime(blob.type || "");
      const localOrigin = getIosLocalOrigin() || window.location.origin;
      const uploadRes = await fetch(
        `${localOrigin}/__liner_temp_audio?ext=${ext}`,
        {
          method: "POST",
          body: await blob.arrayBuffer(),
        },
      );
      if (!uploadRes.ok) {
        throw new Error(
          `Temp audio upload failed with HTTP ${uploadRes.status}`,
        );
      }
      const parsed = (await uploadRes.json()) as { fileUrl?: string };
      if (!parsed.fileUrl) {
        throw new Error("Temp audio upload returned no fileUrl");
      }
      if (this._loadId !== seq) return;
      this._pendingBlobLoadId = null;
      postIosMessage({ action: "audioLoad", url: parsed.fileUrl, loadId: seq });
      if (this._pendingPlayLoadId === seq) {
        this._pendingPlayLoadId = null;
        postIosMessage({ action: "audioPlay" });
      }
    } catch (err) {
      if (this._loadId !== seq) return;
      this._pendingBlobLoadId = null;
      this._pendingPlayLoadId = null;
      this._error = {
        code: 4,
        message: err instanceof Error ? err.message : String(err),
      };
      this.dispatchEvent(new Event("error"));
    }
  }

  public load(): void {
    // src setter initiates native AVPlayer loading
  }

  public async play(): Promise<void> {
    this._paused = false;
    this._ended = false;
    this._anchorPerfMs = performance.now();
    if (this._pendingBlobLoadId === this._loadId) {
      this._pendingPlayLoadId = this._loadId;
      return;
    }
    postIosMessage({ action: "audioPlay" });
  }

  public pause(): void {
    this._baseTimeSec = this.currentTime;
    this._paused = true;
    this._pendingPlayLoadId = null;
    postIosMessage({ action: "audioPause" });
  }

  public get currentTime(): number {
    if (
      !this._paused &&
      !this._ended &&
      !this._isBuffering &&
      this._readyState >= 3
    ) {
      const elapsed = Math.max(
        0,
        (performance.now() - this._anchorPerfMs) / 1000,
      );
      const est = this._baseTimeSec + elapsed * this._playbackRate;
      if (Number.isFinite(this._duration) && this._duration > 0) {
        return Math.min(this._duration, est);
      }
      return est;
    }
    return this._baseTimeSec;
  }

  public set currentTime(seconds: number) {
    const target = Number.isFinite(seconds) && seconds > 0 ? seconds : 0;
    this._baseTimeSec = target;
    this._anchorPerfMs = performance.now();
    this._ended = false;
    postIosMessage({ action: "audioSeek", seconds: target });
  }

  public get duration(): number {
    return this._duration;
  }

  public get volume(): number {
    return this._volume;
  }

  public set volume(value: number) {
    const clamped = clampVolume(value);
    this._volume = clamped;
    postIosMessage({ action: "audioSetVolume", volume: clamped });
  }

  public get muted(): boolean {
    return this._muted;
  }

  public set muted(value: boolean) {
    const next = Boolean(value);
    this._muted = next;
    postIosMessage({ action: "audioSetMuted", muted: next });
  }

  public get playbackRate(): number {
    return this._playbackRate;
  }

  public set playbackRate(value: number) {
    const next = Number.isFinite(value) && value > 0 ? value : 1;
    this._playbackRate = next;
    postIosMessage({
      action: "audioSetRate",
      rate: next,
      preservesPitch: this._preservesPitch,
    });
    this.dispatchEvent(new Event("ratechange"));
  }

  public get defaultPlaybackRate(): number {
    return this._defaultPlaybackRate;
  }

  public set defaultPlaybackRate(value: number) {
    this._defaultPlaybackRate = Number.isFinite(value) && value > 0 ? value : 1;
  }

  public get preservesPitch(): boolean {
    return this._preservesPitch;
  }

  public set preservesPitch(value: boolean) {
    const next = Boolean(value);
    this._preservesPitch = next;
    postIosMessage({
      action: "audioSetRate",
      rate: this._playbackRate,
      preservesPitch: next,
    });
  }

  public get paused(): boolean {
    return this._paused;
  }

  public get ended(): boolean {
    return this._ended;
  }

  public get readyState(): number {
    return this._readyState;
  }

  public get networkState(): number {
    return this._networkState;
  }

  public get error(): { code: number; message: string } | null {
    return this._error;
  }

  public get buffered(): TimeRanges {
    const end = this._bufferedEnd;
    return {
      length: end > 0 ? 1 : 0,
      start: () => 0,
      end: () => end,
    } as unknown as TimeRanges;
  }

  public setAttribute(_name: string, _value: string): void {
    // no-op compatibility shim for HTMLAudioElement callers
  }

  public removeAttribute(name: string): void {
    if (name === "src") {
      this._src = "";
      this._loadId += 1;
      this._pendingBlobLoadId = null;
      this._pendingPlayLoadId = null;
      this._readyState = 0;
      this._networkState = 0;
      this._duration = Number.NaN;
      this._bufferedEnd = 0;
      this._baseTimeSec = 0;
      postIosMessage({ action: "audioStop" });
    }
  }

  public canPlayType(type: string): CanPlayTypeResult {
    const mime = (type || "").toLowerCase();
    if (!mime || mime.includes("webm") || mime.includes("ogg")) return "";
    if (
      mime.includes("mp4") ||
      mime.includes("mpeg") ||
      mime.includes("mp3") ||
      mime.includes("aac") ||
      mime.includes("wav") ||
      mime.includes("flac") ||
      mime.includes("x-m4a")
    ) {
      return "probably";
    }
    return "maybe";
  }

  public handleNativeEvent(ev: IosNativeAudioEvent): void {
    if (typeof ev.loadId === "number" && ev.loadId !== this._loadId) {
      return;
    }

    if (
      typeof ev.duration === "number" &&
      Number.isFinite(ev.duration) &&
      ev.duration > 0
    ) {
      this._duration = ev.duration;
    }
    if (typeof ev.bufferedEnd === "number" && Number.isFinite(ev.bufferedEnd)) {
      this._bufferedEnd = ev.bufferedEnd;
    }
    if (typeof ev.readyState === "number") {
      this._readyState = ev.readyState;
    }
    if (typeof ev.currentTime === "number" && Number.isFinite(ev.currentTime)) {
      this._baseTimeSec = ev.currentTime;
      this._anchorPerfMs = performance.now();
    }
    if (typeof ev.paused === "boolean") {
      this._paused = ev.paused;
    }
    if (typeof ev.ended === "boolean") {
      this._ended = ev.ended;
    }
    if (
      typeof ev.rate === "number" &&
      Number.isFinite(ev.rate) &&
      ev.rate > 0
    ) {
      this._playbackRate = ev.rate;
    }

    if (ev.type === "waiting") {
      this._isBuffering = true;
    } else if (
      ev.type === "playing" ||
      ev.type === "canplay" ||
      ev.type === "seeked"
    ) {
      this._isBuffering = false;
    } else if (ev.type === "pause") {
      this._paused = true;
      this._isBuffering = false;
    } else if (ev.type === "ended") {
      this._ended = true;
      this._paused = true;
      this._isBuffering = false;
    } else if (ev.type === "error") {
      this._error = {
        code: typeof ev.code === "number" ? ev.code : 4,
        message: ev.message || "Native AVPlayer playback error",
      };
      this._networkState = 3;
      this._isBuffering = false;
    }

    this.dispatchEvent(new Event(ev.type));
  }
}

export function createIosNativeAudioElement(): HTMLAudioElement {
  return new IosNativeAudioElement() as unknown as HTMLAudioElement;
}
