import { AppError, ErrorCode } from '../core/errors.mjs';

const hour = 3600000;
const invalid = message => new AppError(message, { code: ErrorCode.BAD_PARAMS });

// Explicit grants are local to one gateway process. Restarting always fails closed.
export class GuestPasses {
  constructor(app) {
    this.app = app;
    this.entries = new Map();
    app.bus.on('device_removed', ({ data }) => this.removeDevice(data.deviceId));
    app.bus.on('acl_changed', ({ data }) => {
      if (data.deviceId && !this.eligible(data.deviceId)) this.removeDevice(data.deviceId);
    });
  }

  eligible(id) {
    const d = this.app.registry.devices.get(id);
    return ['light', 'ac'].includes(d?.category) && this.app.permissions.canControl('member', id, 'switch');
  }

  change({ userId, deviceId, seconds }, admin) {
    const user = this.app.users.getById(userId);
    if (user?.role !== 'guest' || !user.enabled || typeof deviceId !== 'string' ||
        ![0, 30, 1800, 3600].includes(seconds)) throw invalid('请选择有效访客、设备及期限');
    if (seconds && !this.eligible(deviceId)) throw invalid('仅可授权成员可开关的灯或空调');
    this.remove(userId, deviceId, false);
    if (seconds) {
      const entry = { userId, deviceId, until: this.app.now() + seconds * 1000 };
      entry.timer = setTimeout(() => this.remove(userId, deviceId), seconds * 1000);
      entry.timer.unref?.();
      this.entries.set(JSON.stringify([userId, deviceId]), entry);
    }
    this.app.recordAudit({ userId: admin.userId, action: seconds ? 'guest.grant' : 'guest.revoke',
      target: JSON.stringify([userId, deviceId, seconds]) });
    this.app.bus.emit('guest_changed', { userId });
    return this.list();
  }

  remove(userId, deviceId, notify = true) {
    const key = JSON.stringify([userId, deviceId]);
    const entry = this.entries.get(key);
    if (!entry) return;
    clearTimeout(entry.timer);
    this.entries.delete(key);
    if (notify) this.app.bus.emit('guest_changed', { userId });
  }

  removeDevice(id) {
    for (const e of this.entries.values()) if (e.deviceId === id) this.remove(e.userId, id);
  }

  clear(id) {
    for (const e of this.entries.values()) if (!id || e.userId === id) this.remove(e.userId, e.deviceId);
  }

  active(userId, deviceId) {
    const e = this.entries.get(JSON.stringify([userId, deviceId]));
    return e && e.until > this.app.now() && this.eligible(deviceId) ? e : undefined;
  }

  list() {
    const passes = [];
    for (const e of this.entries.values()) {
      if (this.active(e.userId, e.deviceId)) passes.push({ userId: e.userId, deviceId: e.deviceId, until: e.until });
    }
    return { passes, now: this.app.now() };
  }

  snapshot(snapshot, session) {
    const view = this.app.permissions.snapshotForRole(snapshot, session.role);
    if (session.role === 'guest') {
      for (const d of view.devices) {
        const e = this.active(session.userId, d.id);
        if (!e) continue;
        d.guestSeconds = Math.ceil((e.until - this.app.now()) / 1000);
        d.permissions.canControl = ['switch'];
        for (const c of d.capabilities) if (c.kind === 'switch') c.allowed = true;
      }
    }
    return view;
  }
}

// Rolling hourly averages and daily totals. Only the encrypted gateway snapshot
// stores this data. Never hydrate device state or replay actions from history.
export class HomeMonitor {
  constructor(app) {
    this.app = app;
    this.history = new Map();
    this.limits = new Map();
    this.latest = new Map();
    this.alerts = [];
    this.active = new Map();
    this.events = [];
    this.usage = new Map();
    this.availability = new Map();
    this.started = app.now();
    this.lastCheckpoint = this.started;
    const on = (name, fn) => app.bus.on(name, ({ data }) => fn(data));
    on('environment_sample', d => this.sample(d));
    on('device_added', ({ deviceId }) => this.observe(deviceId, app.registry.getDevice(deviceId).online));
    on('heartbeat', ({ deviceId, online }) => {
      if (online === false) this.alert(deviceId, 'offline', '设备离线', true);
    });
    on('availability', ({ deviceId, online }) => {
      this.observe(deviceId, online);
      this.alert(deviceId, 'offline', '设备离线', !online);
      const state = app.registry.getState(deviceId);
      if (online && state.door_state === 'closed') this.alert(deviceId, 'door', '', false);
      if ('switch' in state) this.track(deviceId, online && state.switch === true);
    });
    on('alarm', d => {
      if (d.type === 'door_ajar') this.alert(d.deviceId, 'door', d.message, true);
    });
    on('state_changed', ({ deviceId, capability, newValue }) => {
      if (capability === 'switch') this.track(deviceId, newValue === true);
      if (capability === 'door_state' && newValue === 'closed') this.alert(deviceId, 'door', '', false);
    });
    on('device_removed', ({ deviceId }) => {
      this.history.delete(deviceId);
      this.limits.delete(deviceId);
      this.latest.delete(deviceId);
      this.usage.delete(deviceId);
      this.availability.delete(deviceId);
      this.daily?.delete(deviceId);
      this.alerts = this.alerts.filter(a => a.deviceId !== deviceId);
      for (const [k, a] of this.active) if (a.deviceId === deviceId) this.active.delete(k);
    });
    for (const kind of ['automation_fired', 'scene_executed']) on(kind, d => {
      this.roll();
      this.runs++;
      this.events.unshift({ at: d.at, name: d.sceneName ?? d.name, ok: d.ok,
        count: d.results.length, failed: d.results.filter(r => !r.ok).length });
      this.events.length = Math.min(50, this.events.length);
      this.changed();
    });
  }

  // Frequent paired sensor readings should not force a disk write per report.
  // Checkpoint running intervals even when a lamp stays on without new events.
  startCheckpoints() {
    if (!this.app.persistence || this.checkpointTimer) return;
    this.checkpointTimer = setInterval(() => this.checkpoint(), 30_000);
    this.checkpointTimer.unref?.();
  }

  checkpoint() {
    if (!this.app.started) return;
    const now = this.app.now();
    if (this.dirty || (this.availability.size && now - this.lastCheckpoint >= 30_000) ||
        [...this.usage.values()].some(u => u.start != null)) {
      if (this.app.persistNow()) this.lastCheckpoint = now;
    }
  }

  stopCheckpoints() {
    clearInterval(this.checkpointTimer);
    this.checkpointTimer = null;
  }

  changed() {
    this.dirty = true;
    if (this.app.started) this.app.schedulePersist();
  }

  elapsed(u, at) {
    return u.ms + (u.start == null ? 0 : Math.max(0, at - u.start));
  }

  toJSON() {
    this.roll();
    const now = this.app.now();
    return {
      version: 1, started: this.started, midnight: this.midnight,
      limits: [...this.limits], history: [...this.history], latest: [...this.latest],
      alerts: this.alerts, active: [...this.active.values()],
      events: this.events, runs: this.runs, daily: [...this.daily],
      // Do not store start timestamps. Count only verified online intervals.
      usage: [...this.usage].map(([id, u]) => [id, this.elapsed(u, now)]),
      availability: [...this.availability].map(([id, a]) => [id, this.totals(a, now)]),
    };
  }

  restore(saved) {
    if (saved?.version !== 1) return;
    const now = this.app.now();
    this.roll();
    this.started = Math.min(saved.started, now);
    this.limits = new Map(saved.limits ?? []);
    const firstHour = Math.floor(now / hour) * hour - 23 * hour;
    for (const [id, bins] of saved.history) {
      const visible = bins.filter(b => b.time >= firstHour && b.time <= now && b.n > 0);
      if (visible.length) this.history.set(id, visible.slice(-24));
    }
    this.latest = new Map(saved.latest.filter(([, s]) => s.at >= firstHour && s.at <= now));
    this.alerts = saved.alerts.slice(0, 100);
    this.events = saved.events.slice(0, 50);
    for (const item of saved.active) {
      this.active.set(JSON.stringify([item.deviceId, item.type]), item);
    }
    if (this.midnight === saved.midnight) {
      this.daily = new Map(saved.daily);
      this.runs = saved.runs;
      this.usage = new Map(saved.usage.map(([id, ms]) => [id, { ms }]));
      this.availability = new Map(saved.availability ?? []);
    }
  }

  roll() {
    const midnight = new Date(this.app.now()).setHours(0, 0, 0, 0);
    if (midnight !== this.midnight) {
      this.midnight = midnight;
      this.runs = 0;
      this.daily = new Map();
      for (const u of this.usage.values()) { u.ms = 0; if (u.start != null) u.start = midnight; }
      for (const [id, a] of this.availability) {
        if (a.since == null) this.availability.delete(id);
        else this.availability.set(id, { since: midnight, online: a.online });
      }
    }
  }

  // Only totals survive restarts. Registration begins a fresh observation
  // interval, so gateway downtime cannot become a device outage.
  totals(a, at) {
    const elapsed = a.since == null ? 0 : Math.max(0, at - a.since);
    return { observedMs: (a.observedMs ?? 0) + elapsed,
      onlineMs: (a.onlineMs ?? 0) + (a.online ? elapsed : 0), outages: a.outages ?? 0 };
  }

  observe(id, online) {
    this.roll();
    const since = this.app.now();
    const previous = this.availability.get(id) ?? {};
    const totals = this.totals(previous, since);
    if (previous.online && !online) totals.outages++;
    this.availability.set(id, { ...totals, since, online });
    this.dirty = true;
  }

  track(id, on) {
    this.roll();
    const u = this.usage.get(id) ?? { ms: 0 };
    if (on && u.start == null) u.start = this.app.now();
    if (!on && u.start != null) { u.ms = this.elapsed(u, this.app.now()); u.start = null; }
    this.usage.set(id, u);
    this.changed();
  }

  alert(deviceId, type, message, alarming) {
    const key = JSON.stringify([deviceId, type]);
    const item = this.active.get(key);
    if (item && alarming && message !== item.message) {
      item.message = message;
    } else if (item && !alarming) {
      item.resolved = this.app.now();
      this.active.delete(key);
      this.alerts.unshift(item);
      this.alerts.length = Math.min(100, this.alerts.length);
    } else if (!item && alarming) {
      this.roll();
      this.daily.set(deviceId, (this.daily.get(deviceId) ?? 0) + 1);
      this.active.set(key, { deviceId, type, message, at: this.app.now(), resolved: 0 });
    } else return;
    this.changed();
  }

  sample({ deviceId, temperature, humidity, at }) {
    if (![temperature, humidity].every(Number.isFinite)) return;
    this.latest.set(deviceId, { temperature, humidity, at, current: false });
    this.dirty = true;
    const bins = this.history.get(deviceId) ?? [];
    const time = Math.floor(at / hour) * hour;
    if (bins.at(-1)?.time !== time) bins.push({ time, t: 0, h: 0, n: 0 });
    const bin = bins.at(-1);
    bin.t += temperature;
    bin.h += humidity;
    bin.n++;
    if (bins.length > 24) bins.shift();
    this.history.set(deviceId, bins);
    this.evaluate(deviceId, { temperature, humidity });
  }

  thresholds(id) {
    return this.limits.get(id) ?? { heat: 35, wet: 70 };
  }

  setLimits({ deviceId, heat, wet }) {
    const registry = this.app.registry;
    if (registry.devices.get(deviceId)?.category !== 'sensor' ||
        !['temperature', 'humidity'].every(c => registry.findEntity(deviceId, c)) ||
        !Number.isInteger(heat) || heat < 15 || heat > 45 ||
        !Number.isInteger(wet) || wet < 30 || wet > 95) {
      throw invalid('请选择温湿度传感器，温度范围 15–45 ℃，湿度范围 30–95%');
    }
    if (heat === 35 && wet === 70) this.limits.delete(deviceId);
    else this.limits.set(deviceId, { heat, wet });
    const sample = registry.environmentSample(deviceId);
    if (sample?.current) this.evaluate(deviceId, sample);
    this.changed();
    return { deviceId, heat, wet };
  }

  evaluate(deviceId, { temperature, humidity }) {
    const { heat, wet } = this.thresholds(deviceId);
    this.alert(deviceId, 'heat', `温度达到 ${heat} ℃`, temperature >= heat);
    this.alert(deviceId, 'wet', `湿度超过 ${wet}%`, humidity > wet);
  }

  view(session) {
    this.roll();
    const { registry, permissions, now } = this.app;
    const at = now();
    const admin = session.role === 'admin';
    const devices = registry.listDevices().filter(d => permissions.canReadDevice(session.role, d.id));
    const names = new Map(devices.map(d => [d.id, d.name]));
    const sensors = [], usage = [], availability = [];
    for (const d of devices) {
      const a = this.totals(this.availability.get(d.id) ?? {}, at);
      availability.push({ id: d.id, name: d.name, online: d.online,
        onlineSeconds: Math.floor(a.onlineMs / 1000), observedSeconds: Math.floor(a.observedMs / 1000),
        outages: a.outages });
      const u = this.usage.get(d.id);
      if (u && ['light', 'ac'].includes(d.category)) usage.push({ id: d.id, category: d.category, name: d.name,
        seconds: Math.floor(this.elapsed(u, at) / 1000) });
      const s = registry.environmentSample(d.id) ?? this.latest.get(d.id);
      if (!s || !['temperature', 'humidity'].every(c => permissions.canReadCapability(session.role, d.id, c))) continue;
      const bins = this.history.get(d.id) ?? [];
      const points = Array.from({ length: 24 }, (_, i) => {
        const time = Math.floor(at / hour) * hour - (23 - i) * hour;
        const b = bins.find(x => x.time === time);
        return { time, valid: !!b, temp: b ? b.t / b.n : 0, rh: b ? b.h / b.n : 0 };
      });
      sensors.push({ id: d.id, name: d.name, ...s, ...this.thresholds(d.id), points });
    }
    const alerts = [...this.active.values(), ...this.alerts].filter(a => names.has(a.deviceId))
      .map(a => ({ ...a, name: names.get(a.deviceId) }))
      .sort((a,b) => Number(!!a.resolved) - Number(!!b.resolved) || b.at - a.at);
    return { at, started: this.started, online: devices.filter(d => d.online).length, count: devices.length,
      sensors, availability, usage: usage.sort((a,b) => b.seconds - a.seconds), alerts,
      todayAlerts: devices.reduce((sum, d) => sum + (this.daily.get(d.id) ?? 0), 0),
      runs: admin ? this.runs : -1, events: admin ? this.events : [] };
  }
}
