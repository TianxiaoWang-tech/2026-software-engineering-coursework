/**
 * gateway/drivers/mqtt/client.mjs
 * MQTT 3.1.1 客户端（QoS 0/1、遗嘱、心跳、可选 TLS 和连接恢复）。
 */

import net from 'node:net';
import tlsSockets from 'node:tls';
import { EventEmitter } from 'node:events';
import * as p from './packet.mjs';

const TRANSIENT_CONNECT_ERRORS = new Set([
  'ECONNREFUSED', 'ECONNRESET', 'ETIMEDOUT', 'EHOSTUNREACH', 'ENETUNREACH', 'EAI_AGAIN',
]);

export class MqttClient extends EventEmitter {
  constructor({
    host = '127.0.0.1',
    port = 1883,
    clientId = `gw_${Math.random().toString(16).slice(2, 10)}`,
    keepalive = 30,
    will = null,
    username,
    password,
    tls = null,
    connectTimeoutMs = 5000,
    logger = null,
  } = {}) {
    super();
    this.host = host;
    this.port = port;
    this.clientId = clientId;
    this.keepalive = keepalive;
    this.will = will;
    this.username = username;
    this.password = password;
    this.tls = tls;
    this.connectTimeoutMs = connectTimeoutMs;
    this.logger = logger;

    this.socket = null;
    this.parser = new p.PacketParser();
    this.state = 'idle';
    this.nextPacketId = 1;
    /** @type {Map<number, {resolve:Function, reject:Function, timer:any}>} */
    this.pending = new Map();
    this.keepaliveTimer = null;
    this.awaitingPing = false;
    this.restore = null;
    this.retryTimer = null;
    this.retryDelay = 500;
    this.subscriptions = new Map();
  }

  connect() {
    if (this.state === 'connected') return Promise.resolve(this);
    if (this.state === 'connecting') return Promise.reject(new Error('MQTT connection already in progress'));
    this.parser = new p.PacketParser();

    return new Promise((resolve, reject) => {
      const address = { host: this.host, port: this.port };
      const socket = this.tls
        ? tlsSockets.connect({
          ...address,
          ca: this.tls.ca,
          minVersion: 'TLSv1.2',
          rejectUnauthorized: true,
          servername: net.isIP(this.host) ? undefined : this.host,
        })
        : net.createConnection(address);
      this.state = 'connecting';
      this.socket = socket;
      socket.setNoDelay(true);

      const timer = setTimeout(() => {
        socket.destroy();
        reject(Object.assign(new Error(`MQTT connect timeout (${this.host}:${this.port})`), { code: 'ETIMEDOUT' }));
      }, this.connectTimeoutMs);

      socket.once(this.tls ? 'secureConnect' : 'connect', () => {
        socket.write(
          p.buildConnect({
            clientId: this.clientId,
            keepalive: this.keepalive,
            will: this.will ?? undefined,
            username: this.username,
            password: this.password,
          }),
        );
      });

      socket.on('data', (chunk) => {
        if (this.socket !== socket) return;
        try {
          for (const pkt of this.parser.push(chunk)) this.handlePacket(pkt, { timer, resolve, reject });
        } catch (err) {
          this.logger?.error(`mqtt parse error: ${err.message}`);
          socket.destroy();
        }
      });

      socket.on('close', () => {
        clearTimeout(timer);
        reject(new Error('MQTT connection closed'));
        if (this.socket !== socket) return;
        this.socket = null;
        this.stopKeepalive();
        this.failPending(new Error('MQTT connection closed'));
        if (this.state !== 'closed') {
          this.state = 'closed';
          this.emit('close');
        }
        this.scheduleReconnect();
      });

      socket.on('error', (err) => {
        if (this.socket !== socket || this.state === 'closed') return;
        this.logger?.warn(`mqtt socket error: ${err.message}`);
        if (this.state === 'connecting') {
          clearTimeout(timer);
          reject(err);
          socket.destroy();
          return;
        }
        // 没有监听者时不能 emit('error')，否则 Node 会抛未捕获异常
        if (this.listenerCount('error') > 0) this.emit('error', err);
      });
    });
  }

  /** 连接成功后自动恢复订阅。网关可在首次网络故障时继续提供本地服务。 */
  async start(restore, { retryInitial = false } = {}) {
    try {
      await this.connect();
      await restore();
      if (this.state !== 'connected') throw new Error('MQTT connection closed during setup');
      this.restore = restore;
    } catch (err) {
      if (retryInitial && TRANSIENT_CONNECT_ERRORS.has(err.code)) {
        this.logger?.warn(`mqtt unavailable at startup, will reconnect: ${err.message}`);
        this.restore = restore;
        this.scheduleReconnect();
        return;
      }
      this.destroy();
      throw err;
    }
  }

  scheduleReconnect() {
    if (!this.restore || this.retryTimer) return;
    this.retryTimer = setTimeout(async () => {
      this.retryTimer = null;
      const restore = this.restore;
      if (!restore) return;
      try {
        await this.connect();
        if (this.restore !== restore) return;
        await restore();
        if (this.state === 'connected') this.retryDelay = 500;
      } catch (err) {
        if (this.restore !== restore) return;
        this.logger?.warn(`mqtt reconnect failed: ${err.message}`);
        if (this.socket) this.socket.destroy();
        else this.scheduleReconnect();
      }
    }, this.retryDelay);
    this.retryDelay = Math.min(this.retryDelay * 2, 5000);
  }

  cancelReconnect() {
    this.restore = null;
    clearTimeout(this.retryTimer);
    this.retryTimer = null;
  }

  handlePacket({ type, flags, body }, ctx) {
    switch (type) {
      case p.T.CONNACK: {
        const { code } = p.decodeConnack(body);
        if (code !== 0) {
          ctx.reject(new Error(`MQTT CONNACK refused: code=${code}`));
          this.socket.destroy();
          return;
        }
        clearTimeout(ctx.timer);
        this.state = 'connected';
        this.startKeepalive();
        this.emit('connect');
        ctx.resolve(this);
        return;
      }
      case p.T.PUBLISH: {
        const msg = p.decodePublish(flags, body);
        if (msg.qos === 1 && msg.packetId) this.socket.write(p.buildPuback(msg.packetId));
        this.emit('message', msg);
        return;
      }
      case p.T.PUBACK: {
        const packetId = body.readUInt16BE(0);
        this.settle(packetId);
        return;
      }
      case p.T.SUBACK: {
        const { packetId, granted } = p.decodeSuback(body);
        this.settle(packetId, granted);
        return;
      }
      case p.T.PINGRESP:
        this.awaitingPing = false;
        return;
      default:
        this.logger?.debug(`mqtt unhandled packet type ${type}`);
    }
  }

  settle(packetId, value) {
    const entry = this.pending.get(packetId);
    if (!entry) return;
    clearTimeout(entry.timer);
    this.pending.delete(packetId);
    entry.resolve(value);
  }

  takePacketId() {
    const id = this.nextPacketId;
    this.nextPacketId = this.nextPacketId >= 0xffff ? 1 : this.nextPacketId + 1;
    return id;
  }

  waitFor(packetId, label, timeoutMs = 5000) {
    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(packetId);
        reject(new Error(`${label} timeout`));
      }, timeoutMs);
      if (typeof timer.unref === 'function') timer.unref();
      this.pending.set(packetId, { resolve, reject, timer });
    });
  }

  startKeepalive() {
    this.stopKeepalive();
    const period = Math.max(5, this.keepalive / 2) * 1000;
    this.keepaliveTimer = setInterval(() => {
      if (this.state !== 'connected') return;
      if (this.awaitingPing) {
        this.socket?.destroy();
        return;
      }
      this.awaitingPing = true;
      this.socket?.write(p.buildPingreq());
    }, period);
    if (typeof this.keepaliveTimer.unref === 'function') this.keepaliveTimer.unref();
  }

  stopKeepalive() {
    if (this.keepaliveTimer) clearInterval(this.keepaliveTimer);
    this.keepaliveTimer = null;
    this.awaitingPing = false;
  }

  failPending(err) {
    for (const [, entry] of this.pending) {
      clearTimeout(entry.timer);
      entry.reject(err);
    }
    this.pending.clear();
  }

  async subscribe(filter, qos = 1) {
    if (this.state !== 'connected') throw new Error('MQTT not connected');
    const packetId = this.takePacketId();
    const wait = this.waitFor(packetId, `SUBSCRIBE ${filter}`);
    this.socket.write(p.buildSubscribe({ packetId, subs: [{ filter, qos }] }));
    const granted = await wait;
    this.subscriptions.set(filter, qos);
    return granted;
  }

  /** QoS 0 立即返回；QoS 1 等待 PUBACK */
  async publish(topic, payload, { qos = 0, retain = false } = {}) {
    if (this.state !== 'connected') throw new Error('MQTT not connected');
    const packetId = qos > 0 ? this.takePacketId() : undefined;
    const buf = p.buildPublish({ topic, payload, qos, retain, packetId });
    if (qos === 0) {
      this.socket.write(buf);
      return;
    }
    const wait = this.waitFor(packetId, `PUBLISH ${topic}`);
    this.socket.write(buf);
    await wait;
  }

  /** 正常断开（不触发遗嘱） */
  end() {
    this.cancelReconnect();
    const connected = this.state === 'connected';
    this.stopKeepalive();
    this.state = 'closed';
    if (!connected) {
      this.socket?.destroy();
      return;
    }
    try {
      this.socket?.write(p.buildDisconnect());
      this.socket?.end();
    } catch {
      /* 忽略 */
    }
  }

  /** 强制断开（对端会收到遗嘱，用于测试离线检测） */
  destroy() {
    this.cancelReconnect();
    this.stopKeepalive();
    this.state = 'closed';
    this.socket?.destroy();
  }
}
