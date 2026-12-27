/**
 * simulator/engine.mjs
 * 模拟设备状态机：能力校验、状态派生、传感器漂移、门锁自动回锁。
 *
 * 这里只模拟“设备自身”的行为，不涉及中心网关的权限。
 */

import { EventEmitter } from 'node:events';
import { createDevice, createGatewayDevices, DEVICE_TYPES } from './catalog.mjs';

const SENSOR_TICK_MS = 1000;
const CLIMATE_TICK_MS = 5000;
const LOCK_MIN_SECONDS = 0;
const LOCK_MAX_SECONDS = 60;

export class SimulatorEngine extends EventEmitter {
  /**
   * @param {{ devices?: any[], gateway?: boolean, name?: string, now?: () => number, random?: () => number }} opts
   */
  constructor({ devices, gateway = true, name = '模拟家庭网关', now = () => Date.now(), random = Math.random } = {}) {
    super();
    this.now = now;
    this.random = random;
    this.gateway = gateway;
    this.name = name;
    this.devices = new Map();
    this.timers = new Map();
    this.tickTimer = null;
    this.environments = new Map();
    this.lastEnvironmentAt = new Map();

    const list = devices ?? (gateway ? createGatewayDevices() : [createDevice('light')]);
    for (const def of list) this.addDevice(def);
    this.start();
  }

  addDevice(def) {
    if (this.devices.has(def.id)) throw new Error(`重复设备 ID: ${def.id}`);
    const state = { ...def.initial };
    const entry = {
      def,
      state,
      online: true,
      lastReportAt: this.now(),
      timers: [],
    };
    this.devices.set(def.id, entry);
    this.ensureEnvironment(def);
    this.syncEnvironmentalState(entry);
    this.emit('availability', { deviceId: def.id, online: true, at: this.now() });
    this.emit('state', { deviceId: def.id, state: this.publicState(entry), at: this.now() });
    return entry;
  }

  removeDevice(deviceId) {
    const entry = this.devices.get(deviceId);
    if (!entry) return false;
    entry.timers.forEach((t) => clearTimeout(t));
    this.devices.delete(deviceId);
    this.emit('removed', { deviceId, at: this.now() });
    return true;
  }

  has(deviceId) {
    return this.devices.has(deviceId);
  }

  /* ------------------------------ 读取 ------------------------------ */

  manifest() {
    return {
      protocolVersion: 1,
      kind: this.gateway ? 'gateway' : 'device',
      id: this.gateway ? 'sim-gateway-1' : this.devices.values().next().value?.def.id ?? 'sim-device-1',
      name: this.name,
      vendor: 'OpenHarmony SimHome',
      devices: [...this.devices.values()].map((entry) => ({
        id: entry.def.id,
        name: entry.def.name,
        category: entry.def.category,
        area: entry.def.area,
        brand: entry.def.brand,
        model: entry.def.model,
        capabilities: entry.def.capabilities,
      })),
    };
  }

  snapshot() {
    const devices = {};
    for (const [deviceId, entry] of this.devices) {
      devices[deviceId] = {
        online: entry.online,
        state: this.publicState(entry),
      };
    }
    return { at: this.now(), devices };
  }

  publicState(entry) {
    return { ...entry.state };
  }

  getDevice(deviceId) {
    const entry = this.devices.get(deviceId);
    if (!entry) return null;
    return {
      id: entry.def.id,
      name: entry.def.name,
      category: entry.def.category,
      area: entry.def.area,
      brand: entry.def.brand,
      model: entry.def.model,
      online: entry.online,
      capabilities: entry.def.capabilities,
      state: this.publicState(entry),
    };
  }

  /* ------------------------------ 控制 ------------------------------ */

  /**
   * 写入一个能力值。会做类型、范围、枚举校验，并派生联动状态。
   * @returns {{ ok: true, deviceId: string, capability: string, value: any, state: any }}
   */
  set(deviceId, capability, value, { source = 'api' } = {}) {
    const entry = this.devices.get(deviceId);
    if (!entry) throw new Error(`设备不存在: ${deviceId}`);
    if (!entry.online) throw new Error(`设备离线: ${deviceId}`);
    const descriptor = entry.def.capabilities.find((c) => c.kind === capability);
    if (!descriptor) throw new Error(`设备 ${deviceId} 不支持能力 ${capability}`);
    if (!descriptor.writable) throw new Error(`能力 ${capability} 是只读的`);

    const normalized = normalize(descriptor, value);
    entry.state[capability] = normalized;
    this.applySideEffects(entry, capability, normalized);

    const state = this.publicState(entry);
    this.emit('state', { deviceId, state, capability, source, at: this.now() });
    return { ok: true, deviceId, capability, value: normalized, state };
  }

  applySideEffects(entry, capability, value) {
    const { def, state } = entry;

    if (def.category === 'light') {
      if (capability === 'min_brightness') {
        const min = Number(state.min_brightness);
        if (state.brightness < min) state.brightness = min;
      }
      if (capability === 'brightness' || capability === 'min_brightness') {
        const min = Number(state.min_brightness ?? 1);
        state.brightness = clamp(Number(state.brightness), min, 100);
      }
      if (capability === 'brightness' && value > 0) state.switch = true;
      if (capability === 'power_on_state' && !['on', 'off', 'last'].includes(state.power_on_state)) {
        state.power_on_state = 'last';
      }
    }

    if (def.category === 'ac') {
      if (capability === 'target_temp') state.target_temp = clamp(Number(state.target_temp), 16, 30);
      if (capability === 'switch' && state.switch === false) {
        // 关机后不改变目标温度，只停止室温逼近
      }
      if (capability === 'temperature_unit' && !['celsius', 'fahrenheit'].includes(state.temperature_unit)) {
        state.temperature_unit = 'celsius';
      }
    }

    if (def.category === 'lock' && capability === 'lock') {
      const unlocked = value === true;
      state.lock_state = unlocked ? 'unlocked' : 'locked';
      state.door_state = unlocked ? 'open' : 'closed';
      // 自动回锁：开锁后 auto_lock_seconds 秒自动变回上锁
      const old = this.timers.get(def.id);
      if (old) clearTimeout(old);
      if (unlocked) {
        const seconds = clamp(Number(state.auto_lock_seconds ?? 0), LOCK_MIN_SECONDS, LOCK_MAX_SECONDS);
        if (seconds > 0) {
          const timer = setTimeout(() => {
            if (this.devices.get(def.id) !== entry) return;
            const current = this.devices.get(def.id);
            current.state.lock = false;
            current.state.lock_state = 'locked';
            current.state.door_state = 'closed';
            // 门锁本地计时不依赖网络，恢复连接后再上报实际锁态。
            if (!current.online) return;
            this.emit('state', {
              deviceId: def.id,
              state: this.publicState(current),
              capability: 'lock',
              source: 'auto_lock',
              at: this.now(),
            });
          }, seconds * 1000);
          if (typeof timer.unref === 'function') timer.unref();
          this.timers.set(def.id, timer);
        }
      }
    }

    if (def.category === 'sensor' && capability === 'report_interval') {
      state.report_interval = clamp(Number(state.report_interval), 5, 300);
    }
  }

  /* ------------------------------ 周期行为 ------------------------------ */

  start() {
    if (this.tickTimer) return;
    this.tickTimer = setInterval(() => this.tick(), SENSOR_TICK_MS);
    if (typeof this.tickTimer.unref === 'function') this.tickTimer.unref();
  }

  stop() {
    if (this.tickTimer) clearInterval(this.tickTimer);
    this.tickTimer = null;
    for (const timer of this.timers.values()) clearTimeout(timer);
    this.timers.clear();
  }

  /**
   * 每个房间只维护一份温度/湿度环境；空调和温湿度传感器共享同一份数据。
   * 这样空调显示的 current_temp 与传感器 temperature 不会各算各的。
   */
  ensureEnvironment(def) {
    const area = def.area ?? 'default';
    const existing = this.environments.get(area);
    if (existing) {
      // 温湿度传感器是房间环境的权威来源；后加入时修正此前由空调初值建立的临时环境。
      if (def.category === 'sensor' && def.initial?.temperature !== undefined) {
        existing.temperature = Number(def.initial.temperature);
        existing.humidity = Number(def.initial.humidity ?? existing.humidity);
        existing.updatedAt = this.now();
        for (const entry of this.devices.values()) {
          if ((entry.def.area ?? 'default') === area) this.syncEnvironmentalState(entry);
        }
      }
      return existing;
    }
    const env = {
      area,
      temperature: Number(def.initial?.temperature ?? def.initial?.current_temp ?? 25.6),
      humidity: Number(def.initial?.humidity ?? 52),
      updatedAt: this.now(),
    };
    this.environments.set(area, env);
    this.lastEnvironmentAt.set(area, this.now());
    return env;
  }

  environmentFor(def) {
    return this.environments.get(def.area ?? 'default');
  }

  syncEnvironmentalState(entry) {
    const env = this.environmentFor(entry.def);
    if (!env) return;
    if (entry.def.category === 'sensor') {
      entry.state.temperature = round1(env.temperature + Number(entry.state.temp_offset ?? 0));
      entry.state.humidity = Math.round(env.humidity);
    }
    if (entry.def.category === 'ac') {
      entry.state.current_temp = round1(env.temperature);
    }
  }

  tick() {
    const now = this.now();

    for (const [area, env] of this.environments) {
      if (now - (this.lastEnvironmentAt.get(area) ?? 0) < CLIMATE_TICK_MS) continue;
      this.lastEnvironmentAt.set(area, now);
      const entries = [...this.devices.values()].filter((e) =>
        e.online && (e.def.area ?? 'default') === area && ['sensor', 'ac'].includes(e.def.category));
      if (!entries.length) continue;

      const ac = entries.find((e) => e.def.category === 'ac' && e.state.switch === true);
      const noise = (this.random() - 0.5) * 0.08;
      if (ac) {
        const target = clamp(Number(ac.state.target_temp ?? 26), 16, 30);
        env.temperature += (target - env.temperature) * 0.08 + noise;
      } else {
        env.temperature += noise;
      }
      // 保留小幅漂移，直到输出读数时再按传感器精度取整。
      env.temperature = clamp(env.temperature, 10, 40);
      env.humidity = clamp(env.humidity + (this.random() - 0.5) * 0.8, 20, 90);
      env.updatedAt = now;

      for (const entry of entries) {
        if (entry.def.category === 'sensor') {
          const reportMs = clamp(Number(entry.state.report_interval ?? 5), 5, 300) * 1000;
          if (now - entry.lastReportAt < reportMs) continue;
          entry.lastReportAt = now;
          this.syncEnvironmentalState(entry);
          // 读数不变也属于有效的新采样，注册表仍会按值去重状态变更。
          this.emit('state', {
            deviceId: entry.def.id,
            state: this.publicState(entry),
            capability: 'temperature',
            source: 'sensor_tick',
            at: now,
          });
        }
        if (entry.def.category === 'ac' && entry.state.current_temp !== round1(env.temperature)) {
          this.syncEnvironmentalState(entry);
          this.emit('state', {
            deviceId: entry.def.id,
            state: this.publicState(entry),
            capability: 'current_temp',
            source: 'ac_tick',
            at: now,
          });
        }
      }
    }
  }

  /** 调试/演示：模拟设备掉线或上线 */
  setOnline(deviceId, online) {
    const entry = this.devices.get(deviceId);
    if (!entry) throw new Error(`设备不存在: ${deviceId}`);
    const reconnected = !entry.online && Boolean(online);
    entry.online = Boolean(online);
    this.emit('availability', { deviceId, online: entry.online, at: this.now() });
    if (reconnected) {
      this.syncEnvironmentalState(entry);
      entry.lastReportAt = this.now();
      this.emit('state', { deviceId, state: this.publicState(entry), source: 'reconnect', at: entry.lastReportAt });
    }
    return { deviceId, online: entry.online };
  }
}

function normalize(descriptor, value) {
  if (descriptor.valueType === 'boolean') {
    if (typeof value !== 'boolean') throw new Error(`${descriptor.kind} 需要 boolean`);
    return value;
  }
  if (descriptor.valueType === 'enum') {
    if (!descriptor.enumValues?.includes(value)) {
      throw new Error(`${descriptor.kind} 需要 ${descriptor.enumValues?.join('|')} 之一`);
    }
    return value;
  }
  if (typeof value !== 'number' || !Number.isFinite(value)) throw new Error(`${descriptor.kind} 需要数字`);
  if (descriptor.min !== undefined && value < descriptor.min) throw new Error(`${descriptor.kind} 不能小于 ${descriptor.min}`);
  if (descriptor.max !== undefined && value > descriptor.max) throw new Error(`${descriptor.kind} 不能大于 ${descriptor.max}`);
  if (descriptor.step && descriptor.step > 0) {
    const base = descriptor.min ?? 0;
    const steps = Math.round((value - base) / descriptor.step);
    return round1(base + steps * descriptor.step);
  }
  return value;
}

function clamp(value, min, max) {
  return Math.max(min, Math.min(max, value));
}

function round1(value) {
  return Math.round(value * 10) / 10;
}

export { DEVICE_TYPES };
