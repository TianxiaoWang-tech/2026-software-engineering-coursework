/**
 * gateway/drivers/lan/driver.mjs
 * 局域网网关/设备驱动。
 *
 * 南向协议（模拟器或真实厂商网关都可实现）：
 *   GET  /api/manifest          设备与能力清单
 *   GET  /api/state             当前状态快照
 *   POST /api/control           { deviceId, capability, value }
 *   GET  /api/events            SSE 状态事件流
 *
 * 这个驱动只做协议转换，不关心用户/权限；权限在 ApiService/ControlService 之上。
 */

import http from 'node:http';
import https from 'node:https';
import { URL } from 'node:url';

const DEFAULT_TIMEOUT_MS = 5000;
const RECONNECT_MIN_MS = 1000;
const RECONNECT_MAX_MS = 15000;
const HEARTBEAT_MS = 20000;

export class LanDriver {
  /**
   * @param {{ endpoint: string, name?: string, logger?: any, now?: () => number, timeoutMs?: number }} opts
   */
  constructor({ endpoint, name = '局域网网关', logger = null, now = () => Date.now(), timeoutMs = DEFAULT_TIMEOUT_MS, heartbeatMs = HEARTBEAT_MS }) {
    const parsed = new URL(endpoint.includes('://') ? endpoint : `http://${endpoint}`);
    if (!['http:', 'https:'].includes(parsed.protocol)) {
      throw new Error(`LAN 端点只支持 http/https: ${endpoint}`);
    }
    this.endpoint = parsed.toString().replace(/\/$/, '');
    this.name = name;
    this.logger = logger;
    this.now = now;
    this.timeoutMs = timeoutMs;
    this.heartbeatMs = heartbeatMs;
    this.id = `lan:${parsed.host}`;
    this.protocols = ['lan'];
    this.ctx = null;
    this.manifest = null;
    this.devices = new Map();
    this.eventReq = null;
    this.eventRes = null;
    this.eventBuffer = '';
    this.reconnectTimer = null;
    this.reconnectMs = RECONNECT_MIN_MS;
    this.heartbeatTimer = null;
    this.offlineDevices = new Set();
    this.refreshPending = null;
    this.stopped = true;
  }

  async start(ctx) {
    this.ctx = ctx;
    this.stopped = false;
    this.logger?.info(`LAN driver started: ${this.endpoint}`);
    // 事件流独立于 discover；没有设备时也保持连接，便于首次发现。
    this.connectEvents();
    this.startHeartbeat();
  }

  async stop() {
    this.stopped = true;
    if (this.reconnectTimer) clearTimeout(this.reconnectTimer);
    this.reconnectTimer = null;
    if (this.heartbeatTimer) clearInterval(this.heartbeatTimer);
    this.heartbeatTimer = null;
    this.closeEvents();
    this.refreshPending = null;
    this.devices.clear();
    this.offlineDevices.clear();
    this.logger?.info(`LAN driver stopped: ${this.endpoint}`);
  }

  /**
   * SSE 连接本身代表“网关在线”。灯/空调/门锁这类设备可能长时间没有状态变化，
   * 不能只靠 state 事件刷新 onlineAt，否则会被 Registry 的 90 秒离线扫描误判。
   */
  startHeartbeat() {
    if (this.heartbeatTimer) return;
    this.heartbeatTimer = setInterval(() => {
      if (this.stopped || !this.eventRes) return;
      for (const deviceId of this.devices.keys()) {
        if (this.offlineDevices.has(deviceId)) continue;
        this.ctx?.emitAvailability(deviceId, true);
      }
    }, this.heartbeatMs);
    if (typeof this.heartbeatTimer.unref === 'function') this.heartbeatTimer.unref();
  }

  /** 拉取 manifest，转换成中心网关的 DeviceDescriptor 列表。 */
  async discover() {
    const manifest = await this.requestJson('GET', '/api/manifest');
    if (!manifest || !Array.isArray(manifest.devices)) {
      throw new Error(`网关 ${this.endpoint} 的 manifest 非法`);
    }
    this.manifest = manifest;
    return manifest.devices.map((def) => ({
      id: def.id,
      name: def.name ?? def.id,
      category: def.category ?? 'sensor',
      brand: def.brand,
      model: def.model,
      protocol: 'lan',
      driver: this.id,
      capabilities: Array.isArray(def.capabilities) ? def.capabilities : [],
      vendorRef: {
        endpoint: this.endpoint,
        gatewayId: manifest.id ?? this.id,
        gatewayName: manifest.name ?? this.name,
        externalId: def.id,
        area: def.area,
      },
    }));
  }

  /** 设备接入后开始跟踪；事件流在 start() 时已经建立。 */
  async attach(device) {
    this.devices.set(device.id, device);
    // 主动拉一次快照，避免 SSE 首帧丢失时状态为空。
    try {
      await this.refreshState(device.id, true);
    } catch (err) {
      this.logger?.warn(`LAN attach snapshot failed ${device.id}: ${err.message}`);
    }
  }

  // 离线快照可能包含最后一次上报的缓存。emitState 会让注册表判定设备上线。
  applySnapshot(deviceId, item) {
    if (!this.devices.has(deviceId)) return;
    const online = !!item && item.online !== false;
    if (online && item.state) this.ctx?.emitState(deviceId, item.state);
    this.setAvailability(deviceId, online);
  }

  /** 同一网关的并发补偿读共用一次 HTTP 快照，只更新各自请求的设备。 */
  async refreshState(deviceId, attaching = false) {
    const read = this.refreshPending ??= { request: this.requestJson('GET', '/api/state'), superseded: new Set() };
    try {
      const snapshot = await read.request;
      // 等待 HTTP 时若已收到更新的 SSE 事件，不能再用旧快照覆盖。
      if (read.superseded.has(deviceId)) return null;
      const item = snapshot?.devices?.[deviceId];
      this.applySnapshot(deviceId, item);
      return item ?? null;
    } catch (err) {
      if (attaching && !read.superseded.has(deviceId) && this.devices.has(deviceId)) {
        this.setAvailability(deviceId, false);
      }
      throw err;
    } finally {
      if (this.refreshPending === read) this.refreshPending = null;
    }
  }

  async detach(deviceId) {
    this.refreshPending?.superseded.add(deviceId);
    this.devices.delete(deviceId);
    this.offlineDevices.delete(deviceId);
    if (this.devices.size === 0) this.closeEvents();
  }

  async set(deviceId, capability, value) {
    const result = await this.requestJson('POST', '/api/control', { deviceId, capability, value });
    // 模拟器/网关返回 ok 或直接返回状态；只有显式 ok=false 才算失败。
    if (result?.ok === false) throw new Error(result.error ?? '设备拒绝控制');
    if (result?.state && !this.offlineDevices.has(deviceId)) this.ctx?.emitState(deviceId, result.state);
    return result;
  }

  /** 管理员刷新时使用：返回 manifest 中的设备，不直接改注册表。 */
  async refresh() {
    return this.discover();
  }

  /* ------------------------------ HTTP ------------------------------ */

  requestJson(method, path, body = null) {
    const url = new URL(path, `${this.endpoint}/`);
    const data = body === null ? null : Buffer.from(JSON.stringify(body), 'utf8');
    const transport = url.protocol === 'https:' ? https : http;
    return new Promise((resolve, reject) => {
      const req = transport.request(
        url,
        {
          method,
          headers: data
            ? { 'content-type': 'application/json', 'content-length': data.length }
            : undefined,
        },
        (res) => {
          let raw = '';
          res.setEncoding('utf8');
          res.on('data', (chunk) => { raw += chunk; });
          res.on('end', () => {
            if (res.statusCode < 200 || res.statusCode >= 300) {
              reject(new Error(`HTTP ${res.statusCode}: ${raw.slice(0, 200)}`));
              return;
            }
            try {
              resolve(raw ? JSON.parse(raw) : {});
            } catch (err) {
              reject(new Error(`网关返回非 JSON: ${err.message}`));
            }
          });
        },
      );
      req.setTimeout(this.timeoutMs, () => {
        req.destroy(new Error(`请求超时 ${this.timeoutMs}ms`));
      });
      req.on('error', reject);
      if (data) req.write(data);
      req.end();
    });
  }

  /* ------------------------------ SSE ------------------------------ */

  connectEvents() {
    if (this.stopped || this.eventReq) return;
    const url = new URL('/api/events', `${this.endpoint}/`);
    const transport = url.protocol === 'https:' ? https : http;
    const req = transport.get(url, (res) => {
      if (res.statusCode !== 200) {
        res.resume();
        this.scheduleReconnect(`SSE HTTP ${res.statusCode}`);
        return;
      }
      this.eventReq = req;
      this.eventRes = res;
      this.eventBuffer = '';
      this.reconnectMs = RECONNECT_MIN_MS;
      this.logger?.info(`LAN SSE connected: ${this.endpoint}`);
      res.setEncoding('utf8');
      res.on('data', (chunk) => this.onSseChunk(chunk));
      res.on('end', () => this.onSseClosed('SSE ended'));
      res.on('error', (err) => this.onSseClosed(`SSE error: ${err.message}`));
    });
    req.setTimeout(0);
    req.on('error', (err) => this.onSseClosed(`SSE request error: ${err.message}`));
  }

  closeEvents() {
    if (this.eventRes) {
      try { this.eventRes.destroy(); } catch { /* ignore */ }
    }
    if (this.eventReq) {
      try { this.eventReq.destroy(); } catch { /* ignore */ }
    }
    this.eventRes = null;
    this.eventReq = null;
  }

  onSseChunk(chunk) {
    this.eventBuffer += chunk.replace(/\r\n/g, '\n');
    for (;;) {
      const index = this.eventBuffer.indexOf('\n\n');
      if (index < 0) break;
      const block = this.eventBuffer.slice(0, index);
      this.eventBuffer = this.eventBuffer.slice(index + 2);
      this.handleSseBlock(block);
    }
  }

  handleSseBlock(block) {
    let event = 'message';
    const dataLines = [];
    for (const line of block.split('\n')) {
      if (line.startsWith(':')) continue;
      if (line.startsWith('event:')) event = line.slice(6).trim();
      else if (line.startsWith('data:')) dataLines.push(line.slice(5).trim());
    }
    if (dataLines.length === 0) return;
    let data;
    try {
      data = JSON.parse(dataLines.join('\n'));
    } catch (err) {
      this.logger?.warn(`LAN SSE JSON parse failed: ${err.message}`);
      return;
    }

    if (event === 'snapshot') {
      for (const [deviceId, item] of Object.entries(data.devices ?? {})) {
        this.applySnapshot(deviceId, item);
      }
      return;
    }

    if (event === 'state' && data.deviceId && data.state) {
      if (this.offlineDevices.has(data.deviceId) && data.online !== true) return;
      this.applySnapshot(data.deviceId, data);
      return;
    }

    if (event === 'availability' && data.deviceId) {
      if (!this.devices.has(data.deviceId)) return;
      this.setAvailability(data.deviceId, Boolean(data.online));
    }
  }

  setAvailability(deviceId, online) {
    this.refreshPending?.superseded.add(deviceId);
    if (online) this.offlineDevices.delete(deviceId);
    else this.offlineDevices.add(deviceId);
    this.ctx?.emitAvailability(deviceId, online);
  }

  onSseClosed(reason) {
    this.eventReq = null;
    this.eventRes = null;
    this.eventBuffer = '';
    if (this.stopped) return;
    for (const deviceId of this.devices.keys()) this.setAvailability(deviceId, false);
    this.logger?.warn(`LAN SSE closed: ${reason}`);
    this.scheduleReconnect(reason);
  }

  scheduleReconnect(reason) {
    if (this.stopped || this.reconnectTimer) return;
    const wait = this.reconnectMs;
    this.reconnectMs = Math.min(RECONNECT_MAX_MS, Math.round(this.reconnectMs * 1.6));
    this.logger?.info(`LAN SSE reconnect in ${wait}ms (${reason})`);
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = null;
      this.connectEvents();
    }, wait);
    if (typeof this.reconnectTimer.unref === 'function') this.reconnectTimer.unref();
  }
}
