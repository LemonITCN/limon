import limon from 'liblimon.so';
import { Client } from 'liblimon.so';

/** 内核错误：kind 为 api / network / invalid；api 时 status、code 是服务器给的（docs/api.md 通用约定）。 */
export class ApiError extends Error {
  kind: string;
  status: number;
  code: string;

  constructor(kind: string, status: number, code: string, message: string) {
    super(message);
    this.name = 'ApiError';
    this.kind = kind;
    this.status = status;
    this.code = code;
  }
}

interface ErrorJson {
  kind: string;
  status: number;
  code: string;
  message: string;
}

/** 内核抛出的 Error（message 是 JSON）或任何其他异常 → ApiError。 */
export function apiError(e: Object | undefined | null): ApiError {
  if (e instanceof ApiError) {
    return e;
  }
  const msg = (e as Error)?.message ?? String(e);
  if (msg.startsWith('{')) {
    try {
      const j = JSON.parse(msg) as ErrorJson;
      return new ApiError(j.kind ?? 'other', j.status ?? 0, j.code ?? '', j.message ?? msg);
    } catch (_) {
      // 不是 JSON：原样显示
    }
  }
  return new ApiError('other', 0, '', msg);
}

export function errorText(e: Object | undefined | null): string {
  return apiError(e).message;
}

/** 当前服务器的客户端。换服务器、退出登录时重建。 */
export class Api {
  readonly client: Client;

  constructor(server: string, clientName: string) {
    this.client = new limon.Client(server, clientName);
  }

  setToken(token: string): void {
    this.client.setToken(token.length > 0 ? token : null);
  }

  async raw(method: string, path: string, body?: Object): Promise<string> {
    try {
      return await this.client.request(method, path, body === undefined ? null : JSON.stringify(body));
    } catch (e) {
      throw apiError(e as Object);
    }
  }

  async get<T>(path: string): Promise<T> {
    const s = await this.raw('GET', path);
    return JSON.parse(s) as T;
  }

  async post<T>(path: string, body?: Object): Promise<T> {
    const s = await this.raw('POST', path, body ?? new EmptyBody());
    return (s.length > 0 ? JSON.parse(s) : new EmptyBody()) as T;
  }

  async put<T>(path: string, body: Object): Promise<T> {
    const s = await this.raw('PUT', path, body);
    return (s.length > 0 ? JSON.parse(s) : new EmptyBody()) as T;
  }

  async patch<T>(path: string, body: Object): Promise<T> {
    const s = await this.raw('PATCH', path, body);
    return (s.length > 0 ? JSON.parse(s) : new EmptyBody()) as T;
  }

  async del(path: string): Promise<void> {
    await this.raw('DELETE', path);
  }

  async upload(name: string, mime: string, data: Uint8Array): Promise<string> {
    try {
      return await this.client.upload(name, mime, data);
    } catch (e) {
      throw apiError(e as Object);
    }
  }

  async uploadProgress(name: string, mime: string, data: Uint8Array, onProgress: (sent: number) => void): Promise<string> {
    try {
      return await this.client.uploadWithProgress(name, mime, data, (s: string) => onProgress(Number(s)));
    } catch (e) {
      throw apiError(e as Object);
    }
  }

  async putBytes<T>(method: string, path: string, contentType: string, data: Uint8Array): Promise<T> {
    try {
      const s = await this.client.requestBytes(method, path, contentType, data);
      return (s.length > 0 ? JSON.parse(s) : new EmptyBody()) as T;
    } catch (e) {
      throw apiError(e as Object);
    }
  }

  async download(path: string): Promise<Uint8Array> {
    try {
      return await this.client.download(path);
    } catch (e) {
      throw apiError(e as Object);
    }
  }
}

/** 没有请求体的 POST 也发 {}。 */
export class EmptyBody {
}

export function normalizeServerAddress(s: string): string {
  try {
    return limon.normalizeServerAddress(s.trim());
  } catch (e) {
    throw apiError(e as Object);
  }
}

export function coreVersion(): string {
  return limon.coreVersion();
}

export function unlockMessage(tokenId: string, nonce: string): Uint8Array {
  return limon.unlockMessage(tokenId, nonce);
}

/** 路径参数编码。 */
export function enc(s: string): string {
  return encodeURIComponent(s);
}
