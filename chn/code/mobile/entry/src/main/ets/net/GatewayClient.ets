/**
 * mobile/entry/src/main/ets/net/GatewayClient.ets
 * 双端通信客户端：WebSocket + X25519 协商 + 信封加密。
 * 协议与 gateway/services/ws-client.mjs 完全对称。
 */

import { webSocket } from '@kit.NetworkKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { util } from '@kit.ArkTS';
import {
  Envelope,
  ApiResponse,
  ControlParams,
  LoginParams,
  LoginResult,
  Role,
  UserSummary,
  DeviceListResult,
  GatewayRecord,
  GatewayDriverManifest,
  GatewayAddParams,
  GatewayIdParams,
  GatewayDeviceList,
  GatewaySelectParams,
  DeviceAcl,
  DeviceAclParams,
  DeviceIdParams,
  DeviceRenameParams,
  MemberRecord,
  MemberCreateParams,
  MemberUpdateParams,
  MemberIdParams,
  MemberResetParams,
  ChangePasswordParams,
  AutomationRecord,
  AutomationIdParams,
  AutomationSaveParams,
  AutomationToggleParams,
  AutomationAclParams,
} from '../model/Types';
import { generateX25519, deriveSecret, deriveSessionKey, seal, open, base64ToBytes, bytesToBase64 } from './crypto';

const TEXT_ENCODER = new util.TextEncoder();
const TEXT_DECODER = util.TextDecoder.create('utf-8');

/** ArkTS 不允许用对象字面量声明类型，改为 interface */
interface Pending {
  resolve: (value: ApiResponse<Object>) => void;
  reject: (err: Error) => void;
  timer: number;
}

/** 加密前的请求体（显式声明，避免裸字面量） */
interface RequestBody {
  method: string;
  params: Object;
  token: string;
}

/** 推送帧（服务端主动下发，如 device.changed） */
interface PushEvent {
  event: string;
  at: number;
  data: Object;
  eventId?: string;
  seq?: number;
}

interface EventCursorParams {
  lastSeq: number;
}

interface LoginConnection {
  url: string;
  name: string;
  password: string;
  caPath: string;
}

type GatewayEventListener = (event: string, data: Object) => void;

export class GatewayClient {
  private ws: webSocket.WebSocket | null = null;
  private key: Uint8Array | null = null;
  private seq: number = 0;
  private token: string = '';
  private roleValue: Role = 'member';
  private userName: string = '';
  private displayName: string = '';
  private pending: Map<string, Pending> = new Map();
  private readyResolve: (() => void) | null = null;
  private readyReject: ((err: Error) => void) | null = null;
  private handshakeTimer: number = -1;
  private retryTimer: number = -1;
  private retryDelay: number = 1000;
  private connection: LoginConnection | null = null;
  private sendTail: Promise<void> = Promise.resolve();
  private eventListeners: GatewayEventListener[] = [];
  private lastEventSeq: number = 0;
  private pendingAckSeq: number = 0;
  private ackTimer: number = -1;

  /** 状态变化/告警推送回调（HomePage 订阅后实时刷新） */
  public onEvent: GatewayEventListener | null = null;

  addEventListener(listener: GatewayEventListener): void {
    if (this.eventListeners.indexOf(listener) < 0) this.eventListeners.push(listener);
  }

  removeEventListener(listener: GatewayEventListener): void {
    const index: number = this.eventListeners.indexOf(listener);
    if (index >= 0) this.eventListeners.splice(index, 1);
  }

  subscribe(listener: GatewayEventListener): () => void {
    this.addEventListener(listener);
    return () => this.removeEventListener(listener);
  }

  private dispatchEvent(event: string, data: Object): void {
    this.onEvent?.(event, data);
    for (const listener of this.eventListeners.slice()) {
      try {
        listener(event, data);
      } catch (e) {
        console.error('[GW] 事件处理失败: ' + (e as Error).message);
      }
    }
  }

  get isReady(): boolean {
    return this.key !== null;
  }

  get authToken(): string {
    return this.token;
  }

  get role(): Role {
    return this.roleValue;
  }

  get isAdmin(): boolean {
    return this.roleValue === 'admin';
  }

  get currentUserName(): string {
    return this.userName;
  }

  get currentDisplayName(): string {
    return this.displayName;
  }

  /** 连接并完成密钥协商；成功后所有报文均为密文。caPath 非空时用作自签/私有 CA（wss） */
  connect(url: string, caPath: string = ''): Promise<void> {
    if (this.ws) this.drop(this.ws, new Error('已切换网关连接'), false);
    return new Promise<void>((resolve, reject) => {
      this.lastEventSeq = 0;
      this.pendingAckSeq = 0;
      this.readyResolve = resolve;
      this.readyReject = reject;

      const ws = webSocket.createWebSocket();
      this.ws = ws;
      this.handshakeTimer = setTimeout(() => this.drop(ws, new Error('网关握手超时')), 8000);

      ws.on('open', async () => {
        try {
          const kp = await generateX25519();
          if (this.ws !== ws) return;
          this.privateKey = kp.sk;
          if (!await ws.send(JSON.stringify({ type: 'hello', pubKey: bytesToBase64(kp.pubRaw) }))) {
            this.drop(ws, new Error('网关握手发送失败'));
          }
        } catch (e) {
          this.drop(ws, new Error(`网关握手失败：${(e as Error).message}`));
        }
      });

      // [已按 API 26 d.ts 核对] on('message', AsyncCallback<string | ArrayBuffer>)：
      // 回调签名是 (err, data)，不是 MessageEvent 对象。
      ws.on('message', (err: BusinessError, data: string | ArrayBuffer) => {
        if (err || this.ws !== ws) return;
        const text = typeof data === 'string' ? data : TEXT_DECODER.decodeToString(new Uint8Array(data));
        this.onText(ws, text).catch((error: Error) => this.drop(ws, error));
      });

      ws.on('error', (err: BusinessError) => {
        this.drop(ws, new Error(`WebSocket 错误: ${err.message}`));
      });

      ws.on('close', () => {
        this.drop(ws, new Error('网关连接已断开'));
      });

      if (caPath !== '') {
        // wss + 自签/私有 CA：caPath 是应用沙箱内的 PEM 证书路径（API 11+）
        const opts: webSocket.WebSocketRequestOptions = { caPath: caPath };
        ws.connect(url, opts, (err: BusinessError) => {
          if (err) this.drop(ws, new Error(`连接失败: ${err.code} ${err.message}`));
        });
      } else {
        ws.connect(url, (err: BusinessError) => {
          if (err) this.drop(ws, new Error(`连接失败: ${err.code} ${err.message}`));
        });
      }
    });
  }

  private privateKey: bigint | null = null;

  private drop(ws: webSocket.WebSocket, error: Error, retry: boolean = true): void {
    if (this.ws !== ws) return;
    this.ws = null;
    this.key = null;
    this.privateKey = null;
    this.seq = 0;
    this.sendTail = Promise.resolve();
    this.token = '';
    clearTimeout(this.ackTimer);
    this.ackTimer = -1;
    this.lastEventSeq = 0;
    this.pendingAckSeq = 0;
    clearTimeout(this.handshakeTimer);
    this.readyReject?.(error);
    this.readyResolve = null;
    this.readyReject = null;
    this.pending.forEach((waiter: Pending) => {
      clearTimeout(waiter.timer);
      waiter.reject(error);
    });
    this.pending.clear();
    AppStorage.setOrCreate<boolean>('gatewayConnected', false);
    ws.close({ code: 1000, reason: 'closed' }).catch(() => {});
    if (retry) this.scheduleReconnect();
  }

  private scheduleReconnect(): void {
    if (!this.connection || this.retryTimer !== -1) return;
    this.retryTimer = setTimeout(() => {
      this.retryTimer = -1;
      this.reconnect();
    }, this.retryDelay);
    this.retryDelay = Math.min(this.retryDelay * 2, 10000);
  }

  private async reconnect(): Promise<void> {
    const connection = this.connection;
    if (!connection) return;
    try {
      await this.connect(connection.url, connection.caPath);
      if (this.connection !== connection) return;
      if (!await this.login(connection.name, connection.password)) {
        this.connection = null;
        if (this.ws) this.drop(this.ws, new Error('会话已失效，请重新登录'));
        return;
      }
      this.retryDelay = 1000;
      this.dispatchEvent('gateway.reconnected', new Object());
    } catch (e) {
      if (this.connection === connection) {
        if (this.ws) this.drop(this.ws, e as Error);
        this.scheduleReconnect();
      }
    }
  }

  async signIn(url: string, name: string, password: string, caPath: string = ''): Promise<boolean> {
    this.connection = null;
    clearTimeout(this.retryTimer);
    this.retryTimer = -1;
    try {
      await this.connect(url, caPath);
      if (!await this.login(name, password)) {
        if (this.ws) this.drop(this.ws, new Error('用户名或口令错误'));
        return false;
      }
      this.connection = { url: url, name: name, password: password, caPath: caPath };
      this.retryDelay = 1000;
      return true;
    } catch (e) {
      if (this.ws) this.drop(this.ws, e as Error);
      throw e as Error;
    }
  }

  private async onText(ws: webSocket.WebSocket, text: string): Promise<void> {
    let msg: Record<string, Object>;
    try {
      msg = JSON.parse(text) as Record<string, Object>;
    } catch {
      return;
    }

    const type = msg.type as string | undefined;
    if (type === 'hello_ack') {
      if (this.privateKey === null || !this.readyResolve) return;
      const serverPub = base64ToBytes(msg.pubKey as string);
      const salt = base64ToBytes(msg.salt as string);
      const secret = await deriveSecret(this.privateKey, serverPub);
      const key = await deriveSessionKey(secret, salt);
      if (this.ws !== ws) return;
      this.key = key;
      this.privateKey = null;
      clearTimeout(this.handshakeTimer);
      this.readyResolve?.();
      this.readyResolve = null;
      this.readyReject = null;
      return;
    }

    if (type === 'error') {
      this.drop(ws, new Error(msg.message as string));
      return;
    }

    const envelope: Envelope = JSON.parse(text) as Envelope;
    const key = this.key;
    if (!key || envelope.v !== 1 || !envelope.payload) {
      console.warn('[GW] 非法信封');
      return;
    }
    console.info('[GW] 收到帧 kind=' + envelope.kind + ' id=' + envelope.id + ' seq=' + envelope.seq);

    const aad = TEXT_ENCODER.encodeInto(`${envelope.id}:${envelope.seq}`);
    let body: Uint8Array;
    try {
      body = await open(key, { nonce: base64ToBytes(envelope.nonce), payload: base64ToBytes(envelope.payload) }, aad);
    } catch (e) {
      console.error('[GW] 解密失败: ' + (e as Error).message);
      return; // 解密失败：报文被篡改或密钥不匹配，静默丢弃
    }
    if (this.ws !== ws) return;
    const bodyText = TEXT_DECODER.decodeToString(body);

    if (envelope.kind === 'evt') {
      const evt: PushEvent = JSON.parse(bodyText) as PushEvent;
      const seq: number = typeof evt.seq === 'number' ? evt.seq : 0;
      if (seq > 0) {
        if (seq <= this.lastEventSeq) {
          this.scheduleAck(this.lastEventSeq);
          return;
        }
        if (evt.event !== 'state.snapshot' && seq !== this.lastEventSeq + 1) {
          // 序号缺口：不应用乱序事件，要求网关补发快照。
          const resyncParams: EventCursorParams = { lastSeq: this.lastEventSeq };
          this.request<Object>('event.resync', resyncParams).catch(() => {});
          return;
        }
        this.lastEventSeq = seq;
        this.scheduleAck(seq);
      }
      this.dispatchEvent(evt.event, evt.data);
      return;
    }

    const parsed: ApiResponse<Object> = JSON.parse(bodyText) as ApiResponse<Object>;
    const waiter = this.pending.get(envelope.id);
    if (waiter) {
      this.pending.delete(envelope.id);
      clearTimeout(waiter.timer);
      waiter.resolve(parsed);
    }
  }

  /** 发送加密请求（params 必须是显式类型的对象，ArkTS 不接受裸字面量） */
  async request<T>(method: string, params?: Object): Promise<ApiResponse<T>> {
    const ws = this.ws;
    const key = this.key;
    if (!key || !ws) throw new Error('网关未连接');
    return new Promise<ApiResponse<T>>((resolve, reject) => {
      const send = this.sendTail.then(() => this.sendRequest(ws, key, method, params,
        resolve as (value: ApiResponse<Object>) => void, reject));
      this.sendTail = send.catch((error: Error) => reject(error));
    });
  }

  private async sendRequest(ws: webSocket.WebSocket, key: Uint8Array, method: string, params: Object | undefined,
    resolve: (value: ApiResponse<Object>) => void, reject: (err: Error) => void): Promise<void> {
    if (this.ws !== ws) throw new Error('请求已取消，网关连接断开');
    const id = util.generateRandomUUID(false);
    const seq: number = this.seq + 1;
    this.seq = seq;
    const aad = TEXT_ENCODER.encodeInto(`${id}:${seq}`);
    const bodyObj: RequestBody = {
      method: method,
      params: params ?? new Object(),
      token: this.token,
    };
    const body = TEXT_ENCODER.encodeInto(JSON.stringify(bodyObj));
    const sealed = await seal(key, body, aad);
    if (this.ws !== ws) throw new Error('请求已取消，网关连接断开');

    const envelope: Envelope = {
      v: 1,
      id,
      seq: seq,
      kind: 'req',
      nonce: bytesToBase64(sealed.nonce),
      payload: bytesToBase64(sealed.payload),
    };

    const timer = setTimeout(() => {
      this.pending.delete(id);
      reject(new Error(`请求超时: ${method}`));
    }, 8000);
    const pending: Pending = { resolve: resolve, reject: reject, timer: timer };
    this.pending.set(id, pending);
    try {
      if (!await ws.send(JSON.stringify(envelope))) throw new Error('请求发送失败');
    } catch (e) {
      clearTimeout(timer);
      this.pending.delete(id);
      this.drop(ws, new Error('网关发送失败'));
      throw e as Error;
    }
  }

  async login(name: string, password: string): Promise<boolean> {
    const ws = this.ws;
    const params: LoginParams = { name: name, password: password };
    const res = await this.request<LoginResult>('auth.login', params);
    if (this.ws !== ws) throw new Error('登录时网关连接断开');
    if (res.ok && res.data) {
      this.token = res.data.token;
      this.roleValue = res.data.role;
      this.userName = res.data.user.name;
      this.displayName = res.data.user.displayName ?? res.data.user.name;
      AppStorage.setOrCreate<boolean>('gatewayConnected', true);
      return true;
    }
    return false;
  }

  async logout(): Promise<void> {
    this.connection = null;
    clearTimeout(this.retryTimer);
    this.retryTimer = -1;
    try {
      await this.request<Object>('auth.logout');
    } catch (e) {
      // 网络断开时也要清本地状态
    }
    this.close();
  }

  async me(): Promise<UserSummary | undefined> {
    const res = await this.request<Record<string, UserSummary>>('auth.me');
    return res.ok && res.data ? res.data['user'] : undefined;
  }

  async loadDevices(): Promise<DeviceListResult | undefined> {
    const res = await this.request<DeviceListResult>('device.list');
    return res.ok ? res.data : undefined;
  }

  async control(deviceId: string, capability: string, value: boolean | number | string): Promise<ApiResponse<Object>> {
    const params: ControlParams = { deviceId: deviceId, capability: capability, value: value };
    return this.request<Object>('control.set', params);
  }

  /* ------------------------------ 管理员：网关 ------------------------------ */

  async listGateways(): Promise<GatewayRecord[]> {
    const res = await this.request<Record<string, GatewayRecord[]>>('gateway.list');
    return res.ok && res.data ? res.data['gateways'] : [];
  }

  async listGatewayDrivers(): Promise<GatewayDriverManifest[]> {
    const res = await this.request<Record<string, GatewayDriverManifest[]>>('gateway.drivers');
    return res.ok && res.data ? res.data['drivers'] : [];
  }

  async addGateway(
    endpoint: string,
    name: string,
    expectedKind: string,
    type: string,
    config: Record<string, string | number | boolean>,
  ): Promise<GatewayRecord | undefined> {
    const params: GatewayAddParams = {
      endpoint: endpoint,
      name: name,
      expectedKind: expectedKind,
      type: type,
      config: config,
    };
    const res = await this.request<Record<string, GatewayRecord>>('gateway.add', params);
    if (!res.ok) throw new Error(res.message ?? '接入失败');
    return res.data ? res.data['gateway'] : undefined;
  }

  async removeGateway(gatewayId: string): Promise<boolean> {
    const params: GatewayIdParams = { gatewayId: gatewayId };
    const res = await this.request<Object>('gateway.remove', params);
    return res.ok;
  }

  async refreshGateway(gatewayId: string): Promise<GatewayRecord | undefined> {
    const params: GatewayIdParams = { gatewayId: gatewayId };
    const res = await this.request<Record<string, GatewayRecord>>('gateway.refresh', params);
    return res.ok && res.data ? res.data['gateway'] : undefined;
  }

  async getGatewayDevices(gatewayId: string): Promise<GatewayDeviceList | undefined> {
    const params: GatewayIdParams = { gatewayId: gatewayId };
    const res = await this.request<GatewayDeviceList>('gateway.devices', params);
    return res.ok ? res.data : undefined;
  }

  async selectGatewayDevices(gatewayId: string, deviceIds: string[]): Promise<GatewayRecord | undefined> {
    const params: GatewaySelectParams = { gatewayId: gatewayId, deviceIds: deviceIds };
    const res = await this.request<Record<string, GatewayRecord>>('gateway.selectDevices', params);
    return res.ok && res.data ? res.data['gateway'] : undefined;
  }

  /* ------------------------------ 管理员：设备 ------------------------------ */

  async renameDevice(deviceId: string, name: string): Promise<boolean> {
    const params: DeviceRenameParams = { deviceId: deviceId, name: name };
    const res = await this.request<Object>('device.rename', params);
    return res.ok;
  }

  async removeDevice(deviceId: string): Promise<boolean> {
    const params: DeviceIdParams = { deviceId: deviceId };
    const res = await this.request<Object>('device.remove', params);
    return res.ok;
  }

  async getDeviceAcl(deviceId: string): Promise<DeviceAcl | undefined> {
    const params: DeviceIdParams = { deviceId: deviceId };
    const res = await this.request<Record<string, DeviceAcl>>('device.acl.get', params);
    return res.ok && res.data ? res.data['acl'] : undefined;
  }

  async setDeviceAcl(deviceId: string, visible: boolean, controls: string[]): Promise<DeviceAcl | undefined> {
    const params: DeviceAclParams = { deviceId: deviceId, visibleToMembers: visible, memberControls: controls };
    const res = await this.request<Record<string, DeviceAcl>>('device.acl.set', params);
    return res.ok && res.data ? res.data['acl'] : undefined;
  }

  async resetDeviceAcl(deviceId: string): Promise<DeviceAcl | undefined> {
    const params: DeviceIdParams = { deviceId: deviceId };
    const res = await this.request<Record<string, DeviceAcl>>('device.acl.reset', params);
    return res.ok && res.data ? res.data['acl'] : undefined;
  }

  /* ------------------------------ 管理员：成员 ------------------------------ */

  async listMembers(): Promise<MemberRecord[]> {
    const res = await this.request<Record<string, MemberRecord[]>>('member.list');
    return res.ok && res.data ? res.data['members'] : [];
  }

  async createMember(name: string, password: string, role: Role, displayName: string): Promise<MemberRecord | undefined> {
    const params: MemberCreateParams = { name: name, password: password, role: role, displayName: displayName };
    const res = await this.request<Record<string, MemberRecord>>('member.create', params);
    return res.ok && res.data ? res.data['member'] : undefined;
  }

  async updateMember(userId: string, role: Role, displayName: string, enabled: boolean): Promise<MemberRecord | undefined> {
    const params: MemberUpdateParams = { userId: userId, role: role, displayName: displayName, enabled: enabled };
    const res = await this.request<Record<string, MemberRecord>>('member.update', params);
    return res.ok && res.data ? res.data['member'] : undefined;
  }

  async deleteMember(userId: string): Promise<boolean> {
    const params: MemberIdParams = { userId: userId };
    const res = await this.request<Object>('member.delete', params);
    return res.ok;
  }

  async resetMemberPassword(userId: string, password: string): Promise<boolean> {
    const params: MemberResetParams = { userId: userId, password: password };
    const res = await this.request<Object>('member.resetPassword', params);
    return res.ok;
  }

  async changePassword(oldPassword: string, newPassword: string): Promise<boolean> {
    const params: ChangePasswordParams = { oldPassword: oldPassword, newPassword: newPassword };
    const res = await this.request<Object>('auth.changePassword', params);
    return res.ok;
  }

  /* ------------------------------ 管理员：自动化 ------------------------------ */

  async listAutomations(): Promise<AutomationRecord[]> {
    const res = await this.request<Record<string, AutomationRecord[]>>('automation.list');
    return res.ok && res.data ? res.data['automations'] : [];
  }

  async saveAutomation(automation: Object): Promise<string | undefined> {
    const params: AutomationSaveParams = { automation: automation };
    const res = await this.request<Record<string, string>>('automation.save', params);
    return res.ok && res.data ? res.data['id'] : undefined;
  }

  async removeAutomation(automationId: string): Promise<boolean> {
    const params: AutomationIdParams = { automationId: automationId };
    const res = await this.request<Object>('automation.remove', params);
    return res.ok;
  }

  async toggleAutomation(automationId: string, enabled: boolean): Promise<boolean> {
    const params: AutomationToggleParams = { automationId: automationId, enabled: enabled };
    const res = await this.request<Object>('automation.toggle', params);
    return res.ok;
  }

  async runAutomation(automationId: string): Promise<boolean> {
    const params: AutomationIdParams = { automationId: automationId };
    const res = await this.request<Object>('automation.run', params);
    return res.ok;
  }

  async setAutomationAcl(automationId: string, visibleToMembers: boolean, runnableByMembers: boolean): Promise<boolean> {
    const params: AutomationAclParams = {
      automationId: automationId,
      visibleToMembers: visibleToMembers,
      runnableByMembers: runnableByMembers,
    };
    const res = await this.request<Object>('automation.acl.set', params);
    return res.ok;
  }

  private scheduleAck(seq: number): void {
    this.pendingAckSeq = seq;
    if (this.ackTimer >= 0) return;
    this.ackTimer = setTimeout(() => {
      this.ackTimer = -1;
      const lastSeq: number = this.pendingAckSeq;
      if (lastSeq <= 0) return;
      const ackParams: EventCursorParams = { lastSeq: lastSeq };
      this.request<Object>('event.ack', ackParams).catch(() => {});
    }, 150);
  }

  close(): void {
    this.connection = null;
    clearTimeout(this.retryTimer);
    this.retryTimer = -1;
    if (this.ws) this.drop(this.ws, new Error('已关闭网关连接'));
    this.roleValue = 'member';
    this.userName = '';
    this.displayName = '';
  }
}

/** 全局单例：页面之间共享同一条加密连接 */
export const gateway = new GatewayClient();
