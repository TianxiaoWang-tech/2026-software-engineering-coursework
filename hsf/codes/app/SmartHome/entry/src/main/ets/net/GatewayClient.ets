import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import { ApiResponse, Envelope, LoginParams, LoginResult } from './GatewayTypes';
import { base64ToBytes, bytesToBase64, deriveSecret, deriveSessionKey, generateX25519, open, seal, Sealed } from './crypto';

const encoder = new util.TextEncoder();
const decoder = util.TextDecoder.create('utf-8');

interface HandshakeMessage {
  type: string;
  pubKey?: string;
  salt?: string;
  protocolVersion?: number;
  message?: string;
}

interface RequestBody {
  method: string;
  params: Object;
  token: string;
}

interface PushEvent {
  event: string;
}

interface PendingReply {
  id: string;
  resolve: (value: ApiResponse<Object>) => void;
  reject: (error: Error) => void;
  timer: number;
}

export class GatewayClient {
  private ws: webSocket.WebSocket | null = null;
  private key: Uint8Array | null = null;
  private privateKey: bigint | null = null;
  private token: string = '';
  private seq: number = 0;
  private readyResolve: (() => void) | null = null;
  private readyReject: ((error: Error) => void) | null = null;
  private handshakeTimer: number = -1;
  private pending: PendingReply | null = null;
  private requests: Promise<void> = Promise.resolve();
  onPush: ((kind: string) => void) | null = null;
  onDisconnect: ((message: string) => void) | null = null;

  connect(endpoint: string): Promise<void> {
    if (this.ws !== null) return Promise.reject(new Error('网关连接已存在'));
    const ws = webSocket.createWebSocket();
    this.ws = ws;
    return new Promise<void>((resolve, reject) => {
      this.readyResolve = resolve;
      this.readyReject = reject;
      this.handshakeTimer = setTimeout(() => this.fail(ws, '网关握手超时'), 8000);
      ws.on('open', () => {
        this.sendHello(ws).catch((error: Error) => this.fail(ws, error.message));
      });
      ws.on('message', (err: BusinessError, message: string | ArrayBuffer) => {
        if (err || this.ws !== ws) return;
        const text = typeof message === 'string' ? message : decoder.decodeToString(new Uint8Array(message));
        this.receive(ws, text).catch((error: Error) => this.fail(ws, error.message));
      });
      ws.on('close', () => this.fail(ws, '网关连接已断开'));
      ws.on('error', (error: BusinessError) => this.fail(ws, `网关连接失败 (${error.code}) ${error.message}`));
      ws.connect(endpoint, (error: BusinessError) => {
        if (error) this.fail(ws, `网关连接失败 (${error.code}) ${error.message}`);
      });
    });
  }

  private async sendHello(ws: webSocket.WebSocket): Promise<void> {
    const keys = await generateX25519();
    if (this.ws !== ws) return;
    this.privateKey = keys.sk;
    const hello: HandshakeMessage = { type: 'hello', pubKey: bytesToBase64(keys.pubRaw) };
    if (!await ws.send(JSON.stringify(hello))) throw new Error('网关握手发送失败');
  }

  private async receive(ws: webSocket.WebSocket, text: string): Promise<void> {
    if (this.key === null) {
      const hello = JSON.parse(text) as HandshakeMessage;
      if (hello.type === 'error') throw new Error(hello.message ?? '网关拒绝握手');
      const privateKey = this.privateKey;
      if (hello.type !== 'hello_ack' || hello.protocolVersion !== 1 ||
          !hello.pubKey || !hello.salt || privateKey === null) throw new Error('网关握手格式不兼容');
      const shared = await deriveSecret(privateKey, base64ToBytes(hello.pubKey));
      const key = await deriveSessionKey(shared, base64ToBytes(hello.salt));
      if (this.ws !== ws) return;
      this.key = key;
      this.privateKey = null;
      clearTimeout(this.handshakeTimer);
      const resolve = this.readyResolve;
      this.readyResolve = null;
      this.readyReject = null;
      if (resolve !== null) resolve();
      return;
    }

    const envelope = JSON.parse(text) as Envelope;
    if (envelope.v !== 1 || !envelope.payload) throw new Error('收到不兼容的网关报文');
    const aad = encoder.encodeInto(`${envelope.id}:${envelope.seq}`);
    const cipher: Sealed = { nonce: base64ToBytes(envelope.nonce), payload: base64ToBytes(envelope.payload) };
    const plain = decoder.decodeToString(await open(this.key, cipher, aad));
    if (this.ws !== ws) return;
    if (envelope.kind === 'evt') {
      const event = JSON.parse(plain) as PushEvent;
      this.onPush?.(event.event);
    } else if (envelope.kind === 'res' && this.pending?.id === envelope.id) {
      const result = JSON.parse(plain) as ApiResponse<Object>;
      const pending = this.pending;
      this.pending = null;
      clearTimeout(pending.timer);
      pending.resolve(result);
    }
  }

  async request<T>(method: string, params: Object = new Object()): Promise<ApiResponse<T>> {
    const next = this.requests.then(() => this.transmit(method, params));
    this.requests = next.then(() => {}, () => {});
    return await next as ApiResponse<T>;
  }

  private async transmit(method: string, params: Object): Promise<ApiResponse<Object>> {
    const ws = this.ws;
    const key = this.key;
    if (ws === null || key === null) throw new Error('网关未连接');
    const id = util.generateRandomUUID(false);
    const seq = ++this.seq;
    const body: RequestBody = { method: method, params: params, token: this.token };
    const aad = encoder.encodeInto(`${id}:${seq}`);
    const cipher = await seal(key, encoder.encodeInto(JSON.stringify(body)), aad);
    if (this.ws !== ws) throw new Error('网关连接已关闭');
    const frame: Envelope = { v: 1, id: id, seq: seq, kind: 'req',
      nonce: bytesToBase64(cipher.nonce), payload: bytesToBase64(cipher.payload) };

    return new Promise<ApiResponse<Object>>((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending = null;
        reject(new Error('等待网关回执超时，设备结果未确认'));
      }, 8000);
      this.pending = { id: id, resolve: resolve, reject: reject, timer: timer };
      ws.send(JSON.stringify(frame)).then((sent: boolean) => {
        if (!sent && this.pending?.id === id) this.fail(ws, '网关指令发送失败，设备结果未确认');
      }).catch((error: Error) => {
        if (this.pending?.id === id) this.fail(ws, error.message);
      });
    });
  }

  async login(username: string, password: string): Promise<string> {
    const params: LoginParams = { name: username, password: password };
    const result = await this.request<LoginResult>('auth.login', params);
    if (!result.ok || !result.data?.token) throw new Error(result.message ?? '网关登录失败');
    this.token = result.data.token;
    return result.data.role;
  }

  private fail(ws: webSocket.WebSocket, message: string): void {
    if (this.ws !== ws) return;
    this.close(message);
    this.onDisconnect?.(message);
  }

  close(message: string = '网关连接已关闭'): void {
    const ws = this.ws;
    this.ws = null;
    this.token = '';
    this.key = null;
    this.privateKey = null;
    clearTimeout(this.handshakeTimer);
    const error = new Error(message);
    this.readyReject?.(error);
    this.readyResolve = null;
    this.readyReject = null;
    const pending = this.pending;
    this.pending = null;
    if (pending !== null) {
      clearTimeout(pending.timer);
      pending.reject(error);
    }
    ws?.close({ code: 1000, reason: 'closed' }).catch(() => {});
  }
}
