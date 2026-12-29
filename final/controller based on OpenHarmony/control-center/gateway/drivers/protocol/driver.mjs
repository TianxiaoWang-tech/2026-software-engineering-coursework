/**
 * gateway/drivers/protocol/driver.mjs
 * 通用「协议库 Driver」：通过一个很薄的 Python protocol-host 复用第三方协议库。
 *
 * 这不是 Home Assistant 运行时：
 *   - Python 进程只 import 厂商协议库（如 greeclimate），负责发现/读状态/下发命令；
 *   - 设备模型、权限 ACL、持久化、自动化、状态权威和推送全部留在 Node 中心网关；
 *   - 双方通过 stdio 上的 NDJSON RPC 通信，不开放额外网络端口。
 */

import { spawn, spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { AppError, ErrorCode, FailReason } from '../../core/errors.mjs';

const HOST_SCRIPT = fileURLToPath(new URL('../python/host.py', import.meta.url));
const RESTART_MIN_MS = 1000;
const RESTART_MAX_MS = 15000;

const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

let cachedDefaultPython = null;

/** Pick a real Python interpreter (Windows Store alias may exist but exit non-zero). */
export function resolvePython(explicit = null) {
  if (explicit) return explicit;
  if (process.env.GATEWAY_PYTHON) return process.env.GATEWAY_PYTHON;
  if (cachedDefaultPython) return cachedDefaultPython;
  const candidates = [];
  // Project-local venv (ignored by git) lets users install optional protocol
  // libraries without touching the system Python.
  const projectVenvs = [
    fileURLToPath(new URL('../../../.runtime/venv/Scripts/python.exe', import.meta.url)),
    fileURLToPath(new URL('../../../.runtime/venv/bin/python', import.meta.url)),
  ];
  for (const candidate of projectVenvs) {
    if (fs.existsSync(candidate)) candidates.push(candidate);
  }
  if (process.platform === 'win32') {
    const dirs = (process.env.PATH || '').split(path.delimiter);
    for (const dir of dirs) {
      if (!dir) continue;
      for (const name of ['python.exe', 'python3.exe']) {
        const full = path.join(dir, name);
        if (fs.existsSync(full)) candidates.push(full);
      }
    }
    candidates.push('python', 'python3');
  } else {
    candidates.push('python3', 'python');
  }
  for (const cmd of candidates) {
    try {
      const probe = spawnSync(cmd, ['-c', 'import sys; sys.exit(0)'], {
        stdio: 'ignore',
        windowsHide: true,
        timeout: 3000,
      });
      if (probe.status === 0) {
        cachedDefaultPython = cmd;
        return cmd;
      }
    } catch {
      /* try next */
    }
  }
  cachedDefaultPython = process.platform === 'win32' ? 'python' : 'python3';
  return cachedDefaultPython;
}

export class ProtocolDriver {
  /**
   * @param {{ driverId: string, manifest?: any, config?: object, name?: string,
   *           id?: string, endpoint?: string, logger?: any, now?: () => number,
   *           python?: string, hostScript?: string, requestTimeoutMs?: number,
   *           startTimeoutMs?: number }} opts
   */
  constructor({
    driverId,
    manifest = {},
    config = {},
    name = null,
    id = null,
    endpoint = null,
    logger = null,
    now = () => Date.now(),
    python = null,
    hostScript = null,
    requestTimeoutMs = 20000,
    startTimeoutMs = 20000,
  } = {}) {
    if (!driverId) throw new TypeError('driverId is required');
    this.driverId = driverId;
    this.protocol = manifest.protocol ?? 'lan';
    // id 置空，重复判断按“发现到的设备重叠”做，不同网关地址不会因为同一个协议 id 被误判重复。
    this.manifest = {
      id: null,
      name: manifest.label ?? driverId,
      kind: manifest.kind ?? 'protocol',
      protocol: this.protocol,
    };
    this.config = { ...(config ?? {}) };
    this.id = id ?? `${driverId}:${this.config.host || 'default'}`;
    this.endpoint = endpoint ?? `${driverId}://${this.id.slice(driverId.length + 1)}`;
    this.name = name ?? manifest.label ?? driverId;
    this.protocols = [this.protocol];
    this.logger = logger;
    this.now = now;
    this.python = resolvePython(python);
    this.hostScript = hostScript ?? HOST_SCRIPT;
    this.requestTimeoutMs = requestTimeoutMs;
    this.startTimeoutMs = startTimeoutMs;

    this.ctx = null;
    this.proc = null;
    this.ready = false;
    this.stopping = true;
    this.everReady = false;
    this.readyPromise = null;
    this.restartTimer = null;
    this.restartMs = RESTART_MIN_MS;
    this.nextId = 1;
    this.stdoutBuffer = '';
    this.stderrBuffer = '';
    /** @type {Map<number, {resolve:Function, reject:Function, timer:any, method:string}>} */
    this.pending = new Map();
    /** @type {Map<string, any>} */
    this.descriptors = new Map();
    /** @type {Map<string, any>} */
    this.devices = new Map();
  }

  /* ------------------------------ lifecycle ------------------------------ */

  async start(ctx) {
    this.ctx = ctx;
    this.stopping = false;
    await this.ensureStarted();
  }

  async stop() {
    this.stopping = true;
    if (this.restartTimer) clearTimeout(this.restartTimer);
    this.restartTimer = null;
    this.ready = false;

    const proc = this.proc;
    if (proc && proc.exitCode === null) {
      let exitWait;
      try {
        exitWait = new Promise((resolve) => proc.once('exit', resolve));
      } catch {
        exitWait = null;
      }
      try {
        await this.request('shutdown', {}, 1500);
      } catch {
        /* 进程可能已经退出，继续强制收尾 */
      }
      try {
        proc.stdin?.end();
      } catch {
        /* ignore */
      }
      if (exitWait) await Promise.race([exitWait, delay(1500)]);
      if (proc.exitCode === null) {
        try {
          proc.kill();
        } catch {
          /* ignore */
        }
        if (exitWait) await Promise.race([exitWait, delay(1000)]);
      }
    }
    if (this.proc === proc) this.proc = null;
    this.rejectPending(new AppError('协议驱动已停止', { code: ErrorCode.OFFLINE, reason: FailReason.OFFLINE }));
    this.devices.clear();
    this.descriptors.clear();
  }

  async ensureStarted() {
    if (this.stopping) {
      throw new AppError('协议驱动已停止', { code: ErrorCode.OFFLINE, reason: FailReason.OFFLINE });
    }
    if (this.proc && this.ready) return;
    if (this.readyPromise) return this.readyPromise;
    this.readyPromise = this.spawnAndInitialize().finally(() => {
      this.readyPromise = null;
    });
    return this.readyPromise;
  }

  async spawnAndInitialize() {
    this.ready = false;
    this.stdoutBuffer = '';
    this.stderrBuffer = '';
    this.logger?.info(`protocol driver ${this.driverId} starting (${this.python} ${this.hostScript})`);

    let proc;
    try {
      proc = spawn(this.python, ['-u', this.hostScript, '--driver', this.driverId], {
        stdio: ['pipe', 'pipe', 'pipe'],
        env: {
          ...process.env,
          PYTHONIOENCODING: 'utf-8',
          PYTHONUNBUFFERED: '1',
          PYTHONDONTWRITEBYTECODE: '1',
        },
        windowsHide: true,
      });
    } catch (err) {
      throw new AppError(`无法启动协议进程: ${err.message}`, {
        code: ErrorCode.INTERNAL,
        reason: FailReason.INTERNAL,
      });
    }

    this.proc = proc;
    proc.stdout.setEncoding('utf8');
    proc.stdout.on('data', (chunk) => this.onStdout(chunk));
    proc.stderr.setEncoding('utf8');
    proc.stderr.on('data', (chunk) => this.onStderr(chunk));
    proc.stdin.on('error', (err) => this.logger?.warn(`protocol stdin error: ${err.message}`));
    proc.on('error', (err) => this.onProcessGone(proc, `spawn error: ${err.message}`));
    proc.on('exit', (code, signal) => this.onProcessGone(proc, `exit code=${code} signal=${signal}`));

    try {
      await this.request('initialize', { driver: this.driverId, config: this.config }, this.startTimeoutMs);
    } catch (err) {
      await this.stop().catch(() => {});
      throw err;
    }
    if (this.proc !== proc) {
      throw new AppError('协议驱动进程在初始化期间退出', {
        code: ErrorCode.OFFLINE,
        reason: FailReason.OFFLINE,
      });
    }
    this.ready = true;
    this.everReady = true;
    this.restartMs = RESTART_MIN_MS;
    this.logger?.info(`protocol driver ${this.driverId} ready (${this.id})`);
  }

  /* ------------------------------- requests ------------------------------ */

  async request(method, params = {}, timeoutMs = this.requestTimeoutMs) {
    const proc = this.proc;
    if (!proc || proc.exitCode !== null || !proc.stdin || !proc.stdin.writable) {
      throw new AppError('协议驱动进程未运行', { code: ErrorCode.OFFLINE, reason: FailReason.OFFLINE });
    }
    const id = this.nextId;
    this.nextId += 1;
    const line = `${JSON.stringify({ id, method, params })}\n`;

    return new Promise((resolve, reject) => {
      const timer = setTimeout(() => {
        const waiter = this.pending.get(id);
        if (!waiter) return;
        this.pending.delete(id);
        reject(new AppError(`协议驱动请求超时: ${method}`, {
          code: ErrorCode.TIMEOUT,
          reason: FailReason.TIMEOUT,
        }));
      }, timeoutMs);
      if (typeof timer.unref === 'function') timer.unref();
      this.pending.set(id, { resolve, reject, timer, method });
      try {
        proc.stdin.write(line, 'utf8', (err) => {
          if (!err) return;
          const waiter = this.pending.get(id);
          if (!waiter) return;
          clearTimeout(waiter.timer);
          this.pending.delete(id);
          waiter.reject(new AppError(`协议驱动写入失败: ${err.message}`, {
            code: ErrorCode.OFFLINE,
            reason: FailReason.OFFLINE,
          }));
        });
      } catch (err) {
        const waiter = this.pending.get(id);
        if (waiter) {
          clearTimeout(waiter.timer);
          this.pending.delete(id);
        }
        reject(new AppError(`协议驱动写入失败: ${err.message}`, {
          code: ErrorCode.OFFLINE,
          reason: FailReason.OFFLINE,
        }));
      }
    });
  }

  onStdout(chunk) {
    this.stdoutBuffer += chunk;
    for (;;) {
      const index = this.stdoutBuffer.indexOf('\n');
      if (index < 0) break;
      const raw = this.stdoutBuffer.slice(0, index).trim();
      this.stdoutBuffer = this.stdoutBuffer.slice(index + 1);
      if (!raw) continue;
      let msg;
      try {
        msg = JSON.parse(raw);
      } catch (err) {
        this.logger?.warn(`protocol stdout non-JSON: ${raw.slice(0, 200)}`);
        continue;
      }
      this.handleMessage(msg);
    }
  }

  onStderr(chunk) {
    this.stderrBuffer += chunk;
    for (;;) {
      const index = this.stderrBuffer.indexOf('\n');
      if (index < 0) break;
      const line = this.stderrBuffer.slice(0, index).trim();
      this.stderrBuffer = this.stderrBuffer.slice(index + 1);
      if (line) this.logger?.debug(`[python:${this.driverId}] ${line}`);
    }
  }

  handleMessage(msg) {
    if (!msg || typeof msg !== 'object') return;
    if (msg.type === 'response') {
      const waiter = this.pending.get(msg.id);
      if (!waiter) return;
      clearTimeout(waiter.timer);
      this.pending.delete(msg.id);
      if (msg.ok) waiter.resolve(msg.result ?? {});
      else waiter.reject(hostError(msg.error));
      return;
    }
    if (msg.type === 'event') {
      this.handleEvent(msg.event, msg.data ?? {});
      return;
    }
    if (msg.type === 'log') {
      const level = ['debug', 'info', 'warn', 'error'].includes(msg.level) ? msg.level : 'info';
      this.logger?.[level]?.(`[python:${this.driverId}] ${msg.message}`);
    }
  }

  handleEvent(event, data) {
    if (!this.ctx) return;
    if (event === 'state' && data?.deviceId && data.state && typeof data.state === 'object') {
      if (!this.devices.has(data.deviceId)) return;
      this.ctx.emitState(data.deviceId, data.state);
      return;
    }
    if (event === 'availability' && data?.deviceId) {
      if (!this.devices.has(data.deviceId)) return;
      this.ctx.emitAvailability(data.deviceId, Boolean(data.online));
    }
  }

  onProcessGone(proc, reason) {
    if (this.proc !== proc) return;
    this.proc = null;
    this.ready = false;
    this.rejectPending(new AppError(`协议驱动进程已退出: ${reason}`, {
      code: ErrorCode.OFFLINE,
      reason: FailReason.OFFLINE,
    }));
    if (this.stopping) return;
    for (const deviceId of this.devices.keys()) {
      this.ctx?.emitAvailability(deviceId, false);
    }
    this.logger?.warn(`protocol driver ${this.id} process gone: ${reason}`);
    if (this.everReady) this.scheduleRestart();
  }

  rejectPending(err) {
    for (const [, waiter] of this.pending) {
      clearTimeout(waiter.timer);
      waiter.reject(err);
    }
    this.pending.clear();
  }

  scheduleRestart() {
    if (this.stopping || this.restartTimer) return;
    const wait = this.restartMs;
    this.restartMs = Math.min(RESTART_MAX_MS, Math.round(this.restartMs * 1.6));
    this.logger?.info(`protocol driver ${this.id} restart in ${wait}ms`);
    this.restartTimer = setTimeout(async () => {
      this.restartTimer = null;
      if (this.stopping) return;
      try {
        await this.ensureStarted();
        for (const device of this.devices.values()) {
          await this.attachRemote(device);
        }
        this.logger?.info(`protocol driver ${this.id} restarted`);
      } catch (err) {
        this.logger?.warn(`protocol driver ${this.id} restart failed: ${err.message}`);
        this.scheduleRestart();
      }
    }, wait);
    if (typeof this.restartTimer.unref === 'function') this.restartTimer.unref();
  }

  /* ------------------------------- Driver SPI ---------------------------- */

  async discover() {
    await this.ensureStarted();
    const result = await this.request('discover', {});
    const items = Array.isArray(result?.devices) ? result.devices : [];
    const descriptors = [];
    for (const raw of items) {
      const descriptor = this.normalizeDescriptor(raw);
      this.descriptors.set(descriptor.id, descriptor);
      descriptors.push(descriptor);
    }
    return descriptors;
  }

  async refresh() {
    return this.discover();
  }

  normalizeDescriptor(raw) {
    if (!raw || typeof raw.id !== 'string' || !raw.id) {
      throw new AppError('协议驱动返回了缺少 id 的设备', { code: ErrorCode.INTERNAL });
    }
    if (!Array.isArray(raw.capabilities) || raw.capabilities.length === 0) {
      throw new AppError(`协议设备 ${raw.id} 未声明能力`, { code: ErrorCode.INTERNAL });
    }
    return {
      ...raw,
      id: raw.id,
      name: raw.name ?? raw.id,
      category: raw.category ?? 'sensor',
      brand: raw.brand,
      model: raw.model,
      protocol: raw.protocol ?? this.protocol,
      driver: this.id,
      capabilities: raw.capabilities,
      vendorRef: {
        ...(raw.vendorRef ?? {}),
        protocolDriver: this.driverId,
      },
    };
  }

  async attach(device) {
    this.devices.set(device.id, device);
    await this.attachRemote(device);
  }

  async attachRemote(device) {
    try {
      await this.ensureStarted();
      const result = await this.request('attach', {
        deviceId: device.id,
        vendorRef: device.vendorRef ?? null,
      });
      this.applySnapshot(device.id, result);
    } catch (err) {
      // 发现成功但首次连接失败时，设备仍以离线状态保留，便于管理员稍后刷新。
      this.logger?.warn(`protocol attach failed ${device.id}: ${err.message}`);
      this.ctx?.emitAvailability(device.id, false);
    }
  }

  async detach(deviceId) {
    this.devices.delete(deviceId);
    try {
      if (this.proc && this.ready) await this.request('detach', { deviceId });
    } catch (err) {
      this.logger?.debug(`protocol detach failed ${deviceId}: ${err.message}`);
    }
  }

  async refreshState(deviceId) {
    try {
      await this.ensureStarted();
      const result = await this.request('refreshState', { deviceId });
      this.applySnapshot(deviceId, result);
      return { state: result?.state ?? null, online: result?.online !== false };
    } catch (err) {
      this.ctx?.emitAvailability(deviceId, false);
      throw err;
    }
  }

  async set(deviceId, capability, value) {
    try {
      await this.ensureStarted();
      const result = await this.request('set', { deviceId, capability, value });
      if (result?.ok === false) {
        throw new AppError(result.error ?? '设备拒绝控制', { code: ErrorCode.INTERNAL });
      }
      if (result?.state) this.ctx?.emitState(deviceId, result.state);
      else this.ctx?.emitAvailability(deviceId, true);
      return result;
    } catch (err) {
      const offline = err instanceof AppError && [FailReason.OFFLINE, FailReason.TIMEOUT].includes(err.reason);
      if (offline) this.ctx?.emitAvailability(deviceId, false);
      throw err;
    }
  }

  applySnapshot(deviceId, result) {
    if (!result) return;
    const state = result.state;
    if (state && typeof state === 'object' && Object.keys(state).length > 0) {
      this.ctx?.emitState(deviceId, state);
    } else if (result.online === true) {
      this.ctx?.emitAvailability(deviceId, true);
    }
    if (result.online === false) this.ctx?.emitAvailability(deviceId, false);
  }
}

function hostError(error) {
  const reasonRaw = error?.reason ?? 'internal';
  const reason = ['offline', 'timeout', 'unsupported', 'forbidden', 'internal'].includes(reasonRaw)
    ? reasonRaw
    : 'internal';
  const code = reason === 'offline'
    ? ErrorCode.OFFLINE
    : reason === 'timeout'
      ? ErrorCode.TIMEOUT
      : reason === 'unsupported'
        ? ErrorCode.UNSUPPORTED
        : reason === 'forbidden'
          ? ErrorCode.FORBIDDEN
          : ErrorCode.INTERNAL;
  return new AppError(error?.message ?? '协议驱动调用失败', { code, reason });
}
