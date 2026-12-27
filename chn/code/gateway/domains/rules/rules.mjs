/**
 * gateway/domains/rules/rules.mjs
 * 场景与自动化（SRS M5 / FR-5.1 ~ FR-5.6）
 *
 *   SceneService       —— 一键场景：多个动作按序执行（FR-5.1）
 *   AutomationEngine   —— 定时触发 + 状态触发 + 条件判断 + 冷却防抖（FR-5.2/5.3）
 */

import { randomId } from '../../security/crypto.mjs';
import { OfflineAutomationQueue } from './offline.mjs';

/* ------------------------------ 场景 ------------------------------ */

export class SceneService {
  constructor({ bus, control, logger = null, now = () => Date.now() }) {
    this.bus = bus;
    this.control = control;
    this.logger = logger;
    this.now = now;
    /** @type {Map<string, any>} */
    this.scenes = new Map();
    /** 最近执行记录（FR-5.5） */
    this.executions = [];
  }

  save(scene) {
    const record = { id: scene.id ?? randomId('scene_'), enabled: true, ...scene };
    this.scenes.set(record.id, record);
    return record;
  }

  list() {
    return [...this.scenes.values()];
  }

  get(sceneId) {
    return this.scenes.get(sceneId);
  }

  toJSON() {
    return this.list().map((s) => ({ ...s }));
  }

  load(list) {
    if (!Array.isArray(list)) return;
    this.scenes.clear();
    for (const scene of list) {
      if (scene?.id) this.scenes.set(scene.id, { ...scene });
    }
  }

  /** 一键执行：动作带 delayMs 时按序等待 */
  async run(sceneId, { actor = 'user', retryIndexes } = {}) {
    const scene = this.scenes.get(sceneId);
    if (!scene) throw new Error(`scene not found: ${sceneId}`);

    const startedAt = this.now();
    const actions = retryIndexes ? retryIndexes.map(i => scene.actions[i]) : scene.actions;
    const results = await this.control.controlMany(actions, actor);
    const ok = results.every((r) => r.ok);
    const record = {
      id: randomId('exec_'),
      sceneId,
      sceneName: retryIndexes ? scene.name + '（补做）' : scene.name,
      ok,
      at: startedAt,
      elapsedMs: this.now() - startedAt,
      results,
    };
    this.executions.push(record);
    if (this.executions.length > 100) this.executions.shift();
    this.bus.emit('scene_executed', record);
    return record;
  }
}

/* ---------------------------- 自动化引擎 ---------------------------- */

export const DEFAULT_RULES_CONFIG = { tickMs: 1000 };

export class AutomationEngine {
  constructor({ registry, bus, control, logger = null, now = () => Date.now(), persist = () => true, config = {} }) {
    this.registry = registry;
    this.bus = bus;
    this.control = control;
    this.logger = logger;
    this.now = now;
    this.persist = persist;
    this.config = { ...DEFAULT_RULES_CONFIG, ...config };

    /** @type {Map<string, any>} */
    this.automations = new Map();
    /** 每个自动化上次触发所在分钟，避免同一分钟重复触发 */
    this.firedMinute = new Map();
    this.executions = [];
    this.timer = null;
    this.unsubscribers = [bus.on('state_changed', (evt) => this.onStateChanged(evt.data))];
    this.offlineQueue = new OfflineAutomationQueue({
      registry, bus, control, now, persist,
      getRule: (id) => this.get(id),
      checkConditions: (rule) => this.conditionsMet(rule, new Date(this.now()), true),
    });
  }

  save(automation) {
    const record = { id: automation.id ?? randomId('auto_'), enabled: true, conditions: [], actions: [], ...automation };
    this.automations.set(record.id, record);
    this.offlineQueue.discard(item => item.automationId === record.id);
    return record;
  }

  remove(id) {
    this.automations.delete(id);
    this.firedMinute.delete(id);
    this.offlineQueue.discard(item => item.automationId === id);
  }

  setEnabled(id, enabled) {
    const rule = this.get(id);
    rule.enabled = Boolean(enabled);
    if (!rule.enabled) this.offlineQueue.discard(item => item.automationId === id);
    return rule.enabled;
  }

  list() {
    return [...this.automations.values()];
  }

  get(id) {
    return this.automations.get(id);
  }

  toJSON() {
    return this.list().map((a) => ({ ...a }));
  }

  load(list) {
    if (!Array.isArray(list)) return;
    this.automations.clear();
    for (const automation of list) {
      if (automation?.id) this.automations.set(automation.id, { ...automation });
    }
  }

  start() {
    if (this.timer) return;
    this.offlineQueue.start();
    this.timer = setInterval(() => {
      this.tick().catch(err => this.logger?.warn(`automation tick failed: ${err.message}`));
    }, this.config.tickMs);
    if (typeof this.timer.unref === 'function') this.timer.unref();
  }

  async stop() {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    for (const off of this.unsubscribers) off();
    await this.offlineQueue.stop();
  }

  /** 定时触发检查（每秒一次，命中同一分钟只触发一次） */
  async tick(at = this.now()) {
    const executions = [this.offlineQueue.flush()];
    const d = new Date(at);
    const hhmm = `${String(d.getHours()).padStart(2, '0')}:${String(d.getMinutes()).padStart(2, '0')}`;
    const weekday = d.getDay() === 0 ? 7 : d.getDay();

    for (const automation of this.automations.values()) {
      if (!automation.enabled || automation.trigger?.kind !== 'time') continue;
      const t = automation.trigger;
      if (!timeMatches(t, hhmm, weekday)) continue;
      if (this.firedMinute.get(automation.id) === `${hhmm}@${d.toDateString()}`) continue;
      this.firedMinute.set(automation.id, `${hhmm}@${d.toDateString()}`);
      this.persist();
      executions.push(this.fire(automation, { reason: `定时 ${hhmm}`, scheduled: true }));
    }
    await Promise.all(executions);
  }

  /** 状态触发检查（FR-5.3） */
  onStateChanged({ entityId, capability, newValue, oldValue }) {
    for (const automation of this.automations.values()) {
      if (!automation.enabled || automation.trigger?.kind !== 'state') continue;
      const t = automation.trigger;
      if (t.entity !== entityId) continue;

      const hit = stateMatches(t.on, t.value, newValue, oldValue);
      if (!hit) continue;
      this.fire(automation, { reason: `状态 ${entityId}=${newValue}` });
    }
  }

  /** 条件判断：全部满足才执行（"触发—条件—动作"） */
  conditionsMet(automation, at = new Date(this.now()), fresh = false) {
    for (const cond of automation.conditions ?? []) {
      const entity = this.registry.entities.get(cond.entity);
      if (!entity) return false;
      if (fresh && (!this.registry.devices.get(entity.deviceId)?.online || this.registry.isStale(entity))) return false;
      const value = entity.value;
      if (!compare(value, cond.op, cond.value, cond.value2)) return false;
      if (cond.timeRange && !inTimeRange(at, cond.timeRange)) return false;
    }
    return true;
  }

  blocker(automation, now = this.now()) {
    if (automation.cooldownMs && automation.lastFiredAt != null) {
      const remaining = automation.cooldownMs - (now - automation.lastFiredAt);
      if (remaining > 0) return `冷却中，约 ${Math.ceil(remaining / 1000)} 秒后可重试`;
    }
    const at = new Date(now);
    for (const [i, cond] of (automation.conditions ?? []).entries()) {
      const entity = this.registry.entities.get(cond.entity);
      if (!entity || !this.registry.devices.get(entity.deviceId)?.online || this.registry.isStale(entity)) {
        return `第 ${i + 1} 个条件没有有效读数，请检查设备连接`;
      }
      if (!this.conditionsMet({ conditions: [cond] }, at)) return `第 ${i + 1} 个附加条件未满足`;
    }
    return null;
  }

  async fire(automation, { reason = '', scheduled = false } = {}) {
    const now = this.now();
    const blocked = this.blocker(automation, now);
    if (blocked) {
      this.bus.emit('automation_skipped', { automationId: automation.id, reason: blocked });
      return null;
    }

    automation.lastFiredAt = now;
    const actions = automation.actions ?? [];
    const enqueue = scheduled ? (action, result) => this.offlineQueue.consider(automation, action, result, now) : undefined;
    const results = await this.control.controlMany(actions, `automation:${automation.id}`, enqueue);
    const record = {
      automationId: automation.id,
      name: automation.name,
      reason,
      at: now,
      actions,
      results,
      ok: results.every((r) => r.ok),
    };
    this.executions.push(record);
    this.bus.emit('automation_fired', record);
    return record;
  }
}

/* ------------------------------ 工具 ------------------------------ */

export function timeMatches(trigger, hhmm, weekday) {
  if (trigger.at !== hhmm) return false;
  if (trigger.weekdays?.length && !trigger.weekdays.includes(weekday)) return false;
  return true;
}

export function stateMatches(on, expected, newValue, oldValue) {
  switch (on) {
    case 'change':
      return newValue !== oldValue;
    case 'above':
      return typeof newValue === 'number' && newValue > expected;
    case 'below':
      return typeof newValue === 'number' && newValue < expected;
    case 'equals':
      return newValue === expected;
    default:
      return false;
  }
}

export function compare(value, op, expected, expected2) {
  switch (op) {
    case 'eq':
      return value === expected;
    case 'ne':
      return value !== expected;
    case 'gt':
      return value > expected;
    case 'lt':
      return value < expected;
    case 'between':
      return value >= expected && value <= expected2;
    default:
      return false;
  }
}

export function inTimeRange(date, range) {
  const [start, end] = range.split('-');
  const minutes = date.getHours() * 60 + date.getMinutes();
  const toMin = (s) => {
    const [h, m] = s.split(':').map(Number);
    return h * 60 + m;
  };
  const s = toMin(start);
  const e = toMin(end);
  return s <= e ? minutes >= s && minutes < e : minutes >= s || minutes < e;
}
