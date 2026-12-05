import { BotGuardClient } from "bgutils-js/botguard";
import { buildURL, GOOG_API_KEY } from "bgutils-js/utils";
import { WebPoMinter } from "bgutils-js/webpo";
import { parseScript, type ESTree } from "meriyah";
import {
  findUrlFactory,
  type UrlFactory,
} from "../../electron/youtube/n-factory";
import { evalPlayerScript } from "../../electron/youtube/player-eval";
import type { SolveResult } from "../../electron/youtube/n-solver";
import type { TvSession } from "../../electron/youtube/tv-session";

const REQUEST_KEY = "O43z0dpjhgX20SCx4KAo";
const WEB_CLIENT_VERSION = "2.20250925.01.00";
const REFRESH_MARGIN_MS = 10 * 60 * 1000;
const DEFAULT_TTL_SECONDS = 6 * 60 * 60;
const MINT_CACHE_LIMIT = 256;
const N_CACHE_LIMIT = 1024;

const TV_USER_AGENT =
  "Mozilla/5.0 (ChromiumStylePlatform) Cobalt/25.lts.30.1034943-gold (unlike Gecko), Unknown_TV_Unknown_0/Unknown (Unknown, Unknown)";
const TV_API_KEY = "AIzaSyDyT5W0Jh49F30Pqqtyfdf7pDLFKLJoAnw";
const PLAYER_VARIANTS = [
  "tv-player-ias-tcl.vflset/tv-player-ias-tcl.js",
  "tv-player-ias.vflset/tv-player-ias.js",
];
const SKIPPED_METHODS = new Set(["constructor", "set", "get", "clone"]);
const PROBE_URL = "https://youtube.com/watch?v=liner";

interface RawChallenge {
  interpreterUrl?: {
    privateDoNotAccessOrElseTrustedResourceUrlWrappedValue?: string;
  };
  interpreterJavascript?: {
    privateDoNotAccessOrElseSafeScriptWrappedValue?: string;
  };
  program?: string;
  globalName?: string;
}

interface BotguardChallenge {
  program: string;
  globalName: string;
  interpreterUrl?: string;
  interpreterScript?: string;
}

interface IntegrityToken {
  token: string;
  ttlSeconds?: number;
}

interface MinterEntry {
  minter: WebPoMinter;
  expiresAt: number;
}

interface PlayerUrl {
  set: (key: string, value: string) => void;
  get: (key: string) => unknown;
}

type UrlFactoryFn = (...args: Array<number | string>) => PlayerUrl;

interface LoadedPlayer {
  signatureTimestamp: number;
  factory: UrlFactory;
  create: UrlFactoryFn;
}

interface WorkerMessageHandler {
  postMessage: (message: unknown) => void;
}

type WorkerWindow = Window & {
  webkit?: {
    messageHandlers?: {
      linerYoutubeWorker?: WorkerMessageHandler;
    };
  };
  __linerYtWorkerDispatch?: (
    id: number,
    method: string,
    payload: Record<string, unknown>,
  ) => void;
  __linerYtWorkerFetchResult?: (
    fetchId: number,
    status: number,
    text: string,
    error?: string,
  ) => void;
};

function postToSwift(payload: Record<string, unknown>): void {
  const win = window as WorkerWindow;
  win.webkit?.messageHandlers?.linerYoutubeWorker?.postMessage(payload);
}

interface PendingFetch {
  resolve: (res: { ok: boolean; status: number; text: string }) => void;
  reject: (err: Error) => void;
  timer: ReturnType<typeof setTimeout>;
}

const pendingFetches = new Map<number, PendingFetch>();
let nextFetchId = 1;

function nativeFetchText(
  url: string,
  opts: {
    method?: string;
    headers?: Record<string, string>;
    body?: string;
    userAgent?: string;
  } = {},
): Promise<{ ok: boolean; status: number; text: string }> {
  const fetchId = nextFetchId++;
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pendingFetches.delete(fetchId);
      reject(new Error(`Native fetch timed out for ${url}`));
    }, 20_000);
    pendingFetches.set(fetchId, { resolve, reject, timer });
    postToSwift({
      type: "fetch",
      fetchId,
      url,
      method: opts.method ?? "GET",
      headers: opts.headers ?? {},
      body: opts.body ?? null,
      userAgent: opts.userAgent ?? null,
    });
  });
}

function readChallenge(raw: RawChallenge | undefined): BotguardChallenge {
  const interpreterUrl =
    raw?.interpreterUrl?.privateDoNotAccessOrElseTrustedResourceUrlWrappedValue;
  const interpreterScript =
    raw?.interpreterJavascript?.privateDoNotAccessOrElseSafeScriptWrappedValue;
  if (
    !raw?.program ||
    !raw.globalName ||
    !(interpreterUrl || interpreterScript)
  ) {
    throw new Error("BotGuard challenge is missing");
  }
  return {
    program: raw.program,
    globalName: raw.globalName,
    ...(interpreterUrl ? { interpreterUrl } : {}),
    ...(interpreterScript ? { interpreterScript } : {}),
  };
}

async function loadInterpreter(challenge: BotguardChallenge): Promise<string> {
  if (challenge.interpreterScript) return challenge.interpreterScript;
  const rawUrl = challenge.interpreterUrl ?? "";
  const url = rawUrl.startsWith("//") ? `https:${rawUrl}` : rawUrl;
  const res = await nativeFetchText(url);
  if (!res.ok) {
    throw new Error(`interpreter download failed with ${res.status}`);
  }
  return res.text;
}

async function createMinter(
  challenge: BotguardChallenge,
  generateIntegrityToken: (botguardResponse: string) => Promise<IntegrityToken>,
): Promise<MinterEntry> {
  new Function(await loadInterpreter(challenge))();
  const botguard = await BotGuardClient.create({
    program: challenge.program,
    globalName: challenge.globalName,
    globalObject: globalThis,
  });
  const webPoSignalOutput: Parameters<typeof WebPoMinter.create>[1] = [];
  const botguardResponse = await botguard.snapshot({ webPoSignalOutput });
  const { token, ttlSeconds } = await generateIntegrityToken(botguardResponse);
  const minter = await WebPoMinter.create(
    { integrityToken: token.replace(/\+/g, "-").replace(/\//g, "_") },
    webPoSignalOutput,
  );
  const ttlMs =
    (ttlSeconds && ttlSeconds > 0 ? ttlSeconds : DEFAULT_TTL_SECONDS) * 1000;
  return {
    minter,
    expiresAt: Date.now() + Math.max(ttlMs - REFRESH_MARGIN_MS, 60_000),
  };
}

// MARK: - Web PO Token Minter

async function fetchWebChallenge(): Promise<BotguardChallenge> {
  const response = await fetch("/youtubei/v1/att/get?prettyPrint=false", {
    method: "POST",
    headers: { "content-type": "application/json" },
    body: JSON.stringify({
      context: {
        client: {
          clientName: "WEB",
          clientVersion: WEB_CLIENT_VERSION,
          hl: "en",
          gl: "US",
        },
      },
      engagementType: "ENGAGEMENT_TYPE_UNBOUND",
    }),
  });
  if (!response.ok) throw new Error(`att/get returned ${response.status}`);
  const body = (await response.json()) as { bgChallenge?: RawChallenge };
  return readChallenge(body.bgChallenge);
}

async function generateWebIntegrityToken(
  botguardResponse: string,
): Promise<IntegrityToken> {
  const url = buildURL("GenerateIT", true);
  const res = await nativeFetchText(url, {
    method: "POST",
    headers: {
      "content-type": "application/json+protobuf",
      "x-goog-api-key": GOOG_API_KEY,
      "x-user-agent": "grpc-web-javascript/0.1",
    },
    body: JSON.stringify([REQUEST_KEY, botguardResponse]),
  });
  if (!res.ok) throw new Error(`GenerateIT returned ${res.status}`);
  const [token, ttlSeconds] = JSON.parse(res.text) as [string | null, number?];
  if (!token) throw new Error("GenerateIT returned no integrity token");
  return { token, ...(ttlSeconds ? { ttlSeconds } : {}) };
}

let cachedWebMinter: MinterEntry | null = null;
let pendingWebMinter: Promise<MinterEntry> | null = null;
const mintCache = new Map<string, { value: string; expiresAt: number }>();

function remember<K, V>(map: Map<K, V>, key: K, value: V, limit: number): void {
  map.delete(key);
  map.set(key, value);
  while (map.size > limit) {
    const oldest = map.keys().next().value as K;
    map.delete(oldest);
  }
}

async function getWebMinter(): Promise<MinterEntry> {
  if (cachedWebMinter && Date.now() < cachedWebMinter.expiresAt) {
    return cachedWebMinter;
  }
  pendingWebMinter ??= createMinter(
    await fetchWebChallenge(),
    generateWebIntegrityToken,
  )
    .then((entry) => {
      cachedWebMinter = entry;
      return entry;
    })
    .finally(() => {
      pendingWebMinter = null;
    });
  return pendingWebMinter;
}

async function mintPoToken(identifier: string): Promise<string> {
  const cached = mintCache.get(identifier);
  if (cached && Date.now() < cached.expiresAt) return cached.value;
  try {
    const { minter, expiresAt } = await getWebMinter();
    const token = await minter.mintAsWebsafeString(identifier);
    remember(
      mintCache,
      identifier,
      { value: token, expiresAt },
      MINT_CACHE_LIMIT,
    );
    return token;
  } catch (err) {
    cachedWebMinter = null;
    throw err;
  }
}

// MARK: - TV Session

let cachedTvSession: { session: TvSession; expiresAt: number } | null = null;
let pendingTvSession: Promise<{
  session: TvSession;
  expiresAt: number;
}> | null = null;

function capture(source: string, pattern: RegExp, label: string): string {
  const value = pattern.exec(source)?.[1];
  if (!value) throw new Error(`YouTube TV page has no ${label}`);
  return value.replace(/\\u003d/g, "=");
}

async function fetchTvText(path: string): Promise<string> {
  const url = path.startsWith("http") ? path : `https://www.youtube.com${path}`;
  const res = await nativeFetchText(url, { userAgent: TV_USER_AGENT });
  if (!res.ok) throw new Error(`${path} returned ${res.status}`);
  return res.text;
}

function readTvChallenge(config: string) {
  const requestKey = capture(
    config,
    /"challengeRequestKey":"(.*?)"/,
    "request key",
  );
  const params = /"challengeParams":\{"R":"(.*?[^\\])","T"/s.exec(config)?.[1];
  if (!params) throw new Error("YouTube TV config has no challenge");
  const raw = JSON.parse(JSON.parse(`{"r":"${params}"}`).r) as {
    bgChallenge?: RawChallenge;
  };
  return { requestKey, challenge: readChallenge(raw.bgChallenge) };
}

async function generateTvIntegrityToken(
  requestKey: string,
  botguardResponse: string,
): Promise<IntegrityToken> {
  const headers = {
    "content-type": "application/json+protobuf",
    "x-goog-api-key": TV_API_KEY,
  };
  const body = JSON.stringify([requestKey, botguardResponse]);
  let text: string;
  try {
    const response = await fetch("/api/jnn/v1/GenerateIT", {
      method: "POST",
      headers,
      body,
    });
    if (!response.ok) {
      throw new Error(`TV GenerateIT returned ${response.status}`);
    }
    text = await response.text();
  } catch {
    const fallback = await nativeFetchText(
      "https://www.youtube.com/api/jnn/v1/GenerateIT",
      {
        method: "POST",
        headers,
        body,
        userAgent: TV_USER_AGENT,
      },
    );
    if (!fallback.ok) {
      throw new Error(`TV GenerateIT returned ${fallback.status}`);
    }
    text = fallback.text;
  }
  const [token, ttlSeconds] = JSON.parse(text) as [unknown, unknown];
  if (typeof token !== "string") {
    throw new Error("TV GenerateIT returned no integrity token");
  }
  return {
    token,
    ...(typeof ttlSeconds === "number" ? { ttlSeconds } : {}),
  };
}

async function createTvSession(): Promise<{
  session: TvSession;
  expiresAt: number;
}> {
  const [page, config] = await Promise.all([
    fetchTvText("/tv"),
    fetchTvText("/tv_config?action_get_config=true&client=lb4&theme=cl"),
  ]);
  const livingRoomPoTokenId = capture(
    page,
    /"LIVING_ROOM_PO_TOKEN_ID":"(.*?)"/,
    "living room id",
  );
  const { requestKey, challenge } = readTvChallenge(config);
  const entry = await createMinter(challenge, (response) =>
    generateTvIntegrityToken(requestKey, response),
  );
  const session: TvSession = {
    poToken: await entry.minter.mintAsWebsafeString(livingRoomPoTokenId),
    livingRoomPoTokenId,
    visitorData: capture(page, /"visitorData":"(.*?)"/, "visitor data"),
    clientVersion: capture(
      page,
      /"INNERTUBE_CLIENT_VERSION":"(.*?)"/,
      "client version",
    ),
    playerId: capture(page, /\/s\/player\/([\w-]+)\//, "player id"),
  };
  return { session, expiresAt: entry.expiresAt };
}

async function getTvSession(): Promise<TvSession> {
  if (cachedTvSession && Date.now() < cachedTvSession.expiresAt) {
    return cachedTvSession.session;
  }
  pendingTvSession ??= createTvSession()
    .then((next) => {
      cachedTvSession = next;
      return next;
    })
    .finally(() => {
      pendingTvSession = null;
    });
  const res = await pendingTvSession;
  return res.session;
}

// MARK: - TV n Solver

const players = new Map<string, Promise<LoadedPlayer>>();
const solvedNCache = new Map<string, string>();
const signatureTimestamps = new Map<string, number>();

async function fetchPlayer(playerId: string): Promise<string> {
  for (const variant of PLAYER_VARIANTS) {
    const response = await fetch(`/s/player/${playerId}/${variant}`);
    if (response.ok) return response.text();
  }
  throw new Error(`YouTube TV player ${playerId} is unavailable`);
}

function wrapperBody(program: ESTree.Program): ESTree.BlockStatement {
  for (const statement of program.body) {
    if (statement.type !== "ExpressionStatement") continue;
    const call = statement.expression;
    if (call.type !== "CallExpression") continue;
    const callee =
      call.callee.type === "MemberExpression"
        ? call.callee.object
        : call.callee;
    if (callee.type === "FunctionExpression" && callee.body) return callee.body;
  }
  throw new Error("YouTube TV player has an unexpected layout");
}

async function loadPlayer(playerId: string): Promise<LoadedPlayer> {
  const source = await fetchPlayer(playerId);
  const signatureTimestamp = Number(
    /signatureTimestamp:(\d+)/.exec(source)?.[1],
  );
  if (!Number.isFinite(signatureTimestamp)) {
    throw new Error("YouTube TV player has no signature timestamp");
  }
  const body = wrapperBody(parseScript(source, { ranges: true }));
  const factory = findUrlFactory(body.body);
  if (!factory) throw new Error("YouTube TV player url factory not found");
  const exportName = `__linerUrlFactory_${playerId.replace(/\W/g, "_")}`;
  const end = (body.range?.[1] ?? source.length) - 1;
  const instrumented = `${source.slice(0, end)};globalThis.${exportName}=${factory.name};${source.slice(end)}`;
  new Function(instrumented).call(globalThis);
  const create: unknown = Reflect.get(globalThis, exportName);
  if (typeof create !== "function") {
    throw new Error("YouTube TV player url factory is not callable");
  }
  return { signatureTimestamp, factory, create: create as UrlFactoryFn };
}

function transformN(player: LoadedPlayer, value: string): string {
  const url = player.create(...player.factory.args, PROBE_URL);
  url.set("n", value);
  const proto: object = Object.getPrototypeOf(url);
  const keys = [...Object.keys(proto), ...Object.getOwnPropertyNames(proto)];
  const method = keys.find(
    (key) =>
      !SKIPPED_METHODS.has(key) && typeof Reflect.get(url, key) === "function",
  );
  const transform: unknown = method ? Reflect.get(url, method) : undefined;
  if (typeof transform !== "function") {
    throw new Error("YouTube TV player url has no transform");
  }
  Reflect.apply(transform, url, []);
  const result = String(url.get("n") ?? "");
  if (!result || result === value || !/^[\w-]+$/.test(result)) {
    throw new Error("YouTube TV player returned an invalid n value");
  }
  return result;
}

async function solveN(
  playerId: string,
  values: string[],
): Promise<SolveResult> {
  const cacheKey = (v: string) => `${playerId}:${v}`;
  const missing = [
    ...new Set(values.filter((v) => !solvedNCache.has(cacheKey(v)))),
  ];
  const knownTimestamp = signatureTimestamps.get(playerId);
  if (missing.length > 0 || knownTimestamp === undefined) {
    let loading = players.get(playerId);
    if (!loading) {
      loading = loadPlayer(playerId);
      players.set(playerId, loading);
      loading.catch(() => players.delete(playerId));
    }
    const player = await loading;
    signatureTimestamps.set(playerId, player.signatureTimestamp);
    for (const v of missing) {
      remember(solvedNCache, cacheKey(v), transformN(player, v), N_CACHE_LIMIT);
    }
  }
  return {
    signatureTimestamp: signatureTimestamps.get(playerId)!,
    values: values.map((v) => solvedNCache.get(cacheKey(v))!),
  };
}

// MARK: - Dispatch

async function runMethod(
  method: string,
  payload: Record<string, unknown>,
): Promise<unknown> {
  if (method === "mint") return mintPoToken(String(payload.identifier ?? ""));
  if (method === "tv-session") return getTvSession();
  if (method === "solve-n") {
    return solveN(
      String(payload.playerId ?? ""),
      Array.isArray(payload.values) ? payload.values.map(String) : [],
    );
  }
  if (method === "player-eval") {
    const env = (payload.env ?? {}) as Record<string, unknown>;
    return evalPlayerScript(String(payload.script ?? ""), {
      n: String(env.n ?? ""),
      sp: String(env.sp ?? ""),
      sig: String(env.sig ?? ""),
    });
  }
  throw new Error(`Unknown YouTube worker method: ${method}`);
}

const win = window as WorkerWindow;

win.__linerYtWorkerFetchResult = (fetchId, status, text, error) => {
  const entry = pendingFetches.get(fetchId);
  if (!entry) return;
  pendingFetches.delete(fetchId);
  clearTimeout(entry.timer);
  if (error) {
    entry.reject(new Error(error));
  } else {
    entry.resolve({ ok: status >= 200 && status < 300, status, text });
  }
};

win.__linerYtWorkerDispatch = (id, method, payload) => {
  void runMethod(method, payload ?? {})
    .then((value) => postToSwift({ type: "result", id, value }))
    .catch((err) =>
      postToSwift({
        type: "result",
        id,
        error: err instanceof Error ? err.message : String(err),
      }),
    );
};

postToSwift({ type: "ready" });
