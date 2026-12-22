/**
 * gateway/services/ws-client.mjs
 * 双端通信的参考客户端（C 在 ArkTS 侧按同一协议实现）。
 *
 * 用途：自动化测试、命令行演示、以及给前端同学的对端实现参照。
 * 与 ws.mjs 对称：HTTP Upgrade → ECDH 握手 → 信封加密请求/响应。
 */

import net from 'node:net';
import tls from 'node:tls';
import crypto from 'node:crypto';
import { EventEmitter } from 'node:events';
import { seal, open } from '../security/crypto.mjs';
import { generateX25519KeyPair, deriveX25519Secret, deriveSessionKey } from '../security/x25519.mjs';
import { randomToken } from '../security/crypto.mjs';

const WS_GUID = '258EAFA5-E914-47DA-95CA-C5AB0DC85B11';

function encodeMaskedText(text) {
  const payload = Buffer.from(text, 'utf8');
  const mask = crypto.randomBytes(4);
  const masked = Buffer.alloc(payload.length);
  for (let i = 0; i < payload.length; i += 1) masked[i] = payload[i] ^ mask[i % 4];

  let header;
  if (payload.length < 126) {
    header = Buffer.alloc(2);
    header[1] = 0x80 | payload.length;
  } else {
    header = Buffer.alloc(4);
    header[1] = 0x80 | 126;
    header.writeUInt16BE(payload.length, 2);
  }
  header[0] = 0x81;
  return Buffer.concat([header, mask, masked]);
}

function decodeServerFrame(buf) {
  if (buf.length < 2) return null;
  const opcode = buf[0] & 0x0f;
  let len = buf[1] & 0x7f;
  let offset = 2;
  if (len === 126) {
    if (buf.length < 4) return null;
    len = buf.readUInt16BE(2);
    offset = 4;
  } else if (len === 127) {
    if (buf.length < 10) return null;
    len = Number(buf.readBigUInt64BE(2));
    offset = 10;
  }
  if (buf.length < offset + len) return null;
  return { opcode, payload: buf.subarray(offset, offset + len), totalLength: offset + len };
}

export class GatewayClient extends EventEmitter {
  constructor({ host = '127.0.0.1', port = 8765, secure = false, ca, logger = null } = {}) {
    super();
    this.host = host;
    this.port = port;
    this.secure = secure;
    this.ca = ca;
    this.logger = logger;
    this.socket = null;
    this.buffer = Buffer.alloc(0);
    this.key = null;
    this.seq = 0;
    this.pending = new Map();
    this.token = null;
  }

  connect() {
    if (this.socket) return Promise.reject(new Error('Gateway connection already open'));
    return new Promise((resolve, reject) => {
      const { host, port } = this;
      const socket = this.secure
        ? tls.connect({ host, port, ca: this.ca, servername: net.isIP(host) ? undefined : host })
        : net.createConnection({ host, port });
      this.socket = socket;
      this.kp = generateX25519KeyPair();
      const wsKey = crypto.randomBytes(16).toString('base64');
      const expected = crypto.createHash('sha1').update(wsKey + WS_GUID).digest('base64');
      const authority = net.isIP(host) === 6 ? `[${host}]:${port}` : `${host}:${port}`;
      let upgraded = false;

      const cleanup = () => {
        clearTimeout(timer);
        this.removeListener('ready', onReady);
        this.removeListener('fail', fail);
      };
      const onReady = (info) => {
        cleanup();
        resolve(info);
      };
      const fail = (err) => {
        cleanup();
        if (this.socket === socket) this.close();
        reject(err);
      };
      const timer = setTimeout(() => fail(new Error('握手超时')), 5000);
      this.once('ready', onReady);
      this.once('fail', fail);
      socket.on('error', fail);
      socket.once('close', () => fail(new Error('连接已关闭')));
      socket.once(this.secure ? 'secureConnect' : 'connect', () => {
        socket.write(
          `GET / HTTP/1.1\r\nHost: ${authority}\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n` +
            `Sec-WebSocket-Key: ${wsKey}\r\nSec-WebSocket-Version: 13\r\n\r\n`,
        );
      });

      socket.on('data', (chunk) => {
        if (this.socket !== socket) return;
        this.buffer = Buffer.concat([this.buffer, chunk]);
        if (!upgraded) {
          const end = this.buffer.indexOf('\r\n\r\n');
          if (end < 0) return;
          const [status, ...headers] = this.buffer.subarray(0, end).toString('utf8').split('\r\n');
          if (!/^HTTP\/1\.[01] 101(?: |$)/.test(status)) return fail(new Error(`WebSocket 握手失败: ${status}`));
          const accept = headers.find((header) => /^sec-websocket-accept:/i.test(header))?.split(':')[1].trim();
          if (accept !== expected) return fail(new Error('Sec-WebSocket-Accept 校验失败'));
          upgraded = true;
          this.buffer = this.buffer.subarray(end + 4);
          socket.write(encodeMaskedText(JSON.stringify({ type: 'hello', pubKey: this.kp.publicKeyRaw.toString('base64') })));
        }

        for (;;) {
          const frame = decodeServerFrame(this.buffer);
          if (!frame) break;
          this.buffer = this.buffer.subarray(frame.totalLength);
          if (frame.opcode === 0x01) this.onText(frame.payload.toString('utf8'));
          else if (frame.opcode === 0x08) return this.close();
        }
      });
    });
  }

  onText(text) {
    let msg;
    try {
      msg = JSON.parse(text);
    } catch {
      return;
    }
    if (!msg || typeof msg !== 'object') return;

    if (msg.type === 'hello_ack') {
      try {
        const serverPub = Buffer.from(msg.pubKey, 'base64');
        const secret = deriveX25519Secret(this.kp.privateKey, serverPub);
        const salt = Buffer.from(msg.salt, 'base64');
        this.key = deriveSessionKey(secret, salt);
        this.emit('ready', { fingerprint: msg.fingerprint, salt: msg.salt });
      } catch (err) {
        this.emit('fail', err);
      }
      return;
    }

    if (msg.type === 'error') {
      this.emit('fail', new Error(msg.message));
      return;
    }

    // 信封
    if (msg.v === 1 && msg.payload) {
      let body;
      try {
        body = open(this.key, msg, { aad: `${msg.id}:${msg.seq}` });
      } catch (err) {
        this.logger?.warn(`client decrypt failed: ${err.message}`);
        return;
      }
      if (msg.kind === 'evt') {
        this.emit('event', body);
        return;
      }
      const waiter = this.pending.get(msg.id);
      if (waiter) {
        clearTimeout(waiter.timer);
        this.pending.delete(msg.id);
        waiter.resolve(body);
      }
    }
  }

  async request(method, params = {}, token = this.token) {
    if (!this.key) throw new Error('尚未完成密钥协商');
    const id = randomToken(8);
    this.seq += 1;
    const aad = `${id}:${this.seq}`;
    const { nonce, payload } = seal(this.key, { method, params, token }, { aad });
    const frame = { v: 1, id, seq: this.seq, kind: 'req', nonce, payload };

    const promise = new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        this.pending.delete(id);
        reject(new Error(`请求超时: ${method}`));
      }, 8000);
      if (typeof timer.unref === 'function') timer.unref();
      this.pending.set(id, { resolve, reject, timer });
    });

    this.socket.write(encodeMaskedText(JSON.stringify(frame)));
    return promise;
  }

  async login(name, password) {
    const res = await this.request('auth.login', { name, password }, null);
    if (res.ok) this.token = res.data.token;
    return res;
  }

  close() {
    this.socket?.destroy();
    this.socket = null;
    this.key = null;
    this.token = null;
    this.seq = 0;
    this.buffer = Buffer.alloc(0);
    for (const waiter of this.pending.values()) {
      clearTimeout(waiter.timer);
      waiter.reject(new Error('连接已关闭'));
    }
    this.pending.clear();
  }
}
