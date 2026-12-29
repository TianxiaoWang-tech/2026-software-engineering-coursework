const RETRY_ACTOR = 'automation-retry:';
const LIGHT_CAPABILITIES = new Map([['switch', 'boolean'], ['brightness', 'number'], ['color_temp', 'number']]);
const MAX_PENDING = 64;
const LIFETIME_MS = 60 * 60_000;

const keyOf = ({ deviceId, capability }) => JSON.stringify([deviceId, capability]);
const ruleVersion = ({ trigger, conditions, actions }) => JSON.stringify([trigger, conditions, actions]);

function isLightAction({ value, capability } = {}) {
  return typeof value === LIGHT_CAPABILITIES.get(capability) && (typeof value !== 'number' || Number.isFinite(value));
}

export class OfflineAutomationQueue {
  constructor({ registry, control, bus, now, persist, getRule, checkConditions }) {
    Object.assign(this, { registry, control, bus, now, persist, getRule, checkConditions });
    this.items = new Map();
    this.active = null;
    this.sending = null;
    this.running = false;
    this.off = [
      bus.on('control_dispatching', ({ data }) => {
        if (data.recovering) return;
        const key = keyOf(data);
        if (this.items.has(key) || this.sending) this.discard(item => keyOf(item.action) === key);
      }),
      bus.on('device_removed', ({ data }) => this.discard(item => item.action.deviceId === data.deviceId)),
    ];
  }

  start() {
    this.running = true;
  }

  async stop() {
    this.running = false;
    for (const off of this.off) off();
    await this.active;
  }

  load(entries) {
    for (const item of Array.isArray(entries) ? entries.slice(-MAX_PENDING) : []) {
      if (!item?.action || !isLightAction(item.action) || typeof item.action.deviceId !== 'string'
        || !Number.isFinite(item.firedAt) || item.expiresAt !== item.firedAt + LIFETIME_MS
        || item.expiresAt <= this.now()) continue;
      this.items.set(keyOf(item.action), item);
    }
  }

  toJSON() {
    return [...this.items.values()];
  }

  get size() {
    return this.items.size;
  }

  consider(rule, action, result, firedAt) {
    if (!this.running || result.notDispatched !== true || !isLightAction(action) || this.now() >= firedAt + LIFETIME_MS
      || this.getRule(rule.id) !== rule || !rule.enabled) return;
    const device = this.registry.devices.get(action.deviceId);
    const descriptor = this.registry.findEntity(action.deviceId, action.capability)?.descriptor;
    if (device?.protocol !== 'mqtt' || device.category !== 'light' || !descriptor?.writable) return;
    try {
      this.registry.normalize(descriptor, action.value);
    } catch {
      return;
    }
    const key = keyOf(action);
    if (this.items.get(key)?.firedAt > firedAt) return;
    this.items.delete(key);
    if (this.items.size >= MAX_PENDING) this.items.delete(this.items.keys().next().value);
    this.items.set(key, {
      automationId: rule.id,
      version: ruleVersion(rule),
      driver: device.driver,
      model: device.model ?? null,
      action: { deviceId: action.deviceId, capability: action.capability, value: action.value },
      firedAt,
      expiresAt: firedAt + LIFETIME_MS,
    });
    this.persist();
  }

  discard(matches) {
    if (this.sending && matches(this.sending.item)) this.sending.cancelled = true;
    let changed = false;
    for (const [key, item] of this.items) {
      if (matches(item)) changed = this.items.delete(key) || changed;
    }
    if (changed) this.persist();
  }

  flush() {
    if (!this.running || this.items.size === 0) return;
    this.active ??= Promise.resolve().then(() => this.sendReady()).finally(() => { this.active = null; });
    return this.active;
  }

  async sendReady() {
    for (const [key, item] of [...this.items]) {
      if (!this.running) return;
      if (this.items.get(key) !== item) continue;
      const rule = this.getRule(item.automationId);
      const device = this.registry.devices.get(item.action.deviceId);
      if (this.now() >= item.expiresAt || !rule?.enabled || ruleVersion(rule) !== item.version
        || (device && (device.category !== 'light' || device.protocol !== 'mqtt'
          || device.driver !== item.driver || (device.model ?? null) !== item.model))) {
        this.items.delete(key);
        this.persist();
        continue;
      }
      if (!device?.online) continue;
      this.items.delete(key);
      if (!this.persist()) {
        this.items.set(key, item);
        return;
      }
      if (!this.checkConditions(rule)) continue;
      const attempt = { item, cancelled: false };
      this.sending = attempt;
      let result;
      try {
        result = await this.control.control({ ...item.action, actor: RETRY_ACTOR + item.automationId }, { recovering: true });
      } finally {
        this.sending = null;
      }
      if (result.notDispatched && !attempt.cancelled && !this.items.has(key) && this.getRule(rule.id) === rule && rule.enabled
        && ruleVersion(rule) === item.version && this.items.size < MAX_PENDING) {
        this.items.set(key, item);
        this.persist();
      } else {
        this.bus.emit('offline_automation_result', { automationId: item.automationId, action: item.action, result });
      }
    }
  }
}
