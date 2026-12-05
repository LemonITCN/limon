// Limon 内核（Rust）在鸿蒙上的接口：native/limon-ohos（napi-ohos）导出，见那里的 src/lib.rs。
// 约定：内核错误抛出 Error，message 是 JSON {"kind":"api|network|invalid","status","code","message"}（core/Api.ets 解开）。

/** 规范化服务器地址（host:port#sha256-…），格式不对抛错。 */
export const normalizeServerAddress: (address: string) => string;
export const coreVersion: () => string;
/** 生物识别解锁要签名的内容。 */
export const unlockMessage: (tokenId: string, nonce: string) => Uint8Array;

export class Client {
  /** server 形如 host:8443#sha256-…；clientName 形如 harmony/0.1.0 */
  constructor(server: string, clientName: string);
  serverAddress(): string;
  baseUrl(): string;
  setToken(token?: string | null): void;
  /** body 与返回值都是 JSON 文本 */
  request(method: string, path: string, body?: string | null): Promise<string>;
  /** 返回 {id,name,mime,size} JSON */
  upload(fileName: string, mime: string, data: Uint8Array): Promise<string>;
  download(path: string): Promise<Uint8Array>;
  /** 原始字节请求（Skill 附件、导入 zip），返回 JSON 文本 */
  requestBytes(method: string, path: string, contentType: string, data: Uint8Array): Promise<string>;
  /** 上传附件并报进度：onProgress 收已发送字节数（字符串） */
  uploadWithProgress(fileName: string, mime: string, data: Uint8Array, onProgress: (sent: string) => void): Promise<string>;
  /** onEvent 收服务器推来的 JSON；onState 收 connecting / connected / disconnected / locked / unauthorized */
  connectEvents(onEvent: (json: string) => void, onState: (state: string) => void): void;
  disconnectEvents(): void;
  subscribe(sessionId: string): void;
  unsubscribe(sessionId: string): void;
}
