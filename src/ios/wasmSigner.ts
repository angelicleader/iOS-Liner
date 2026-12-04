import { SIGNER_WASM_BASE64 } from "../../electron/signer";

export interface SignRequestInput {
  method: string;
  path: string;
  body?: string | null;
  timestamp?: number;
}

export interface SignedRequestHeaders {
  signature: string;
  timestamp: number;
  nonce: string;
}

interface WasmSignerExports {
  liner_alloc: (len: number) => number;
  liner_dealloc: (ptr: number, len: number) => void;
  liner_get_result_ptr: () => number;
  liner_get_result_len: () => number;
  liner_sign_cover_url: (ptr: number, len: number) => number;
  liner_sign_request: (
    method_ptr: number,
    method_len: number,
    path_ptr: number,
    path_len: number,
    body_ptr: number,
    body_len: number,
    timestamp: bigint,
    nonce_ptr: number,
    nonce_len: number,
  ) => number;
  liner_sign_raw_payload: (ptr: number, len: number) => number;
  memory: WebAssembly.Memory;
}

const textEncoder = new TextEncoder();
const textDecoder = new TextDecoder("utf-8");

let serverTimeOffsetMs = 0;
let wasmExportsInstance: WasmSignerExports | null = null;
let wasmInitPromise: Promise<WasmSignerExports> | null = null;

function decodeBase64(base64: string): Uint8Array {
  const binary = atob(base64);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i++) {
    bytes[i] = binary.charCodeAt(i);
  }
  return bytes;
}

function randomNonceHex(): string {
  const bytes = new Uint8Array(8);
  if (typeof crypto !== "undefined" && crypto.getRandomValues) {
    crypto.getRandomValues(bytes);
  } else {
    for (let i = 0; i < bytes.length; i++) {
      bytes[i] = Math.floor(Math.random() * 256);
    }
  }
  let hex = "";
  for (let i = 0; i < bytes.length; i++) {
    hex += bytes[i]!.toString(16).padStart(2, "0");
  }
  return hex;
}

async function getWasmExports(): Promise<WasmSignerExports> {
  if (wasmExportsInstance) return wasmExportsInstance;
  if (!wasmInitPromise) {
    wasmInitPromise = (async () => {
      const wasmBytes = decodeBase64(SIGNER_WASM_BASE64);
      const { instance } = await WebAssembly.instantiate(
        wasmBytes.buffer as ArrayBuffer,
        {},
      );
      wasmExportsInstance = instance.exports as unknown as WasmSignerExports;
      return wasmExportsInstance;
    })().catch((err) => {
      wasmInitPromise = null;
      throw err;
    });
  }
  return wasmInitPromise;
}

function passBytesToWasm(
  exports: WasmSignerExports,
  bytes: Uint8Array,
): { ptr: number; len: number; free: () => void } {
  const ptr = exports.liner_alloc(bytes.length);
  const memoryView = new Uint8Array(exports.memory.buffer, ptr, bytes.length);
  memoryView.set(bytes);
  return {
    ptr,
    len: bytes.length,
    free: () => exports.liner_dealloc(ptr, bytes.length),
  };
}

function passStringToWasm(
  exports: WasmSignerExports,
  str: string,
): { ptr: number; len: number; free: () => void } {
  return passBytesToWasm(exports, textEncoder.encode(str));
}

function readResultFromWasm(exports: WasmSignerExports): string {
  const ptr = exports.liner_get_result_ptr();
  const len = exports.liner_get_result_len();
  if (!ptr || len === 0) return "";
  const memoryView = new Uint8Array(exports.memory.buffer, ptr, len);
  return textDecoder.decode(memoryView);
}

export function setServerTimeOffset(offsetMs: number): void {
  if (Number.isFinite(offsetMs)) {
    serverTimeOffsetMs = offsetMs;
  }
}

export function syncServerTime(dateHeaderOrMs: string | number | Date): number {
  const serverMs =
    typeof dateHeaderOrMs === "number"
      ? dateHeaderOrMs
      : typeof dateHeaderOrMs === "string"
        ? Date.parse(dateHeaderOrMs)
        : dateHeaderOrMs.getTime();

  if (!Number.isNaN(serverMs) && serverMs > 0) {
    serverTimeOffsetMs = serverMs - Date.now();
  }
  return serverTimeOffsetMs;
}

export function getServerTimeOffset(): number {
  return serverTimeOffsetMs;
}

export function getAdjustedTimestamp(): number {
  return Math.floor((Date.now() + serverTimeOffsetMs) / 1000);
}

export async function signCoverUrlWasm(payload: string): Promise<string> {
  const wasm = await getWasmExports();
  const payloadBuf = passStringToWasm(wasm, payload);
  try {
    const code = wasm.liner_sign_cover_url(payloadBuf.ptr, payloadBuf.len);
    if (code !== 0) {
      throw new Error(`wasm sign_cover_url failed with code ${code}`);
    }
    return readResultFromWasm(wasm);
  } finally {
    payloadBuf.free();
  }
}

export async function signRequestWasm(
  input: SignRequestInput,
): Promise<SignedRequestHeaders> {
  const timestamp = input.timestamp ?? getAdjustedTimestamp();
  const nonce = randomNonceHex();
  const wasm = await getWasmExports();

  const methodBuf = passStringToWasm(wasm, input.method);
  const pathBuf = passStringToWasm(wasm, input.path);
  const bodyBuf = passStringToWasm(wasm, input.body ?? "");
  const nonceBuf = passStringToWasm(wasm, nonce);

  try {
    const code = wasm.liner_sign_request(
      methodBuf.ptr,
      methodBuf.len,
      pathBuf.ptr,
      pathBuf.len,
      bodyBuf.ptr,
      bodyBuf.len,
      BigInt(timestamp),
      nonceBuf.ptr,
      nonceBuf.len,
    );

    if (code !== 0) {
      throw new Error(`wasm sign_request failed with code ${code}`);
    }

    const signature = readResultFromWasm(wasm);
    return { signature, timestamp, nonce };
  } finally {
    methodBuf.free();
    pathBuf.free();
    bodyBuf.free();
    nonceBuf.free();
  }
}

export async function signRawPayloadWasm(
  payload: number[] | Uint8Array,
): Promise<string> {
  const wasm = await getWasmExports();
  const bytes =
    payload instanceof Uint8Array ? payload : Uint8Array.from(payload);
  const buf = passBytesToWasm(wasm, bytes);
  try {
    const code = wasm.liner_sign_raw_payload(buf.ptr, buf.len);
    if (code !== 0) {
      throw new Error(`wasm sign_raw_payload failed with code ${code}`);
    }
    return readResultFromWasm(wasm);
  } finally {
    buf.free();
  }
}
