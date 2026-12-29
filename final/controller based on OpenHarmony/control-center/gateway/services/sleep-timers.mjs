import { AppError, ErrorCode } from '../core/errors.mjs';
import { randomId } from '../security/crypto.mjs';

function validDuration(seconds) {
  return seconds === 0 || seconds === 10 ||
    (Number.isInteger(seconds) && seconds >= 60 && seconds <= 180 * 60 && seconds % 60 === 0);
}

// One timer per device, owned by the gateway. Never replay a stale shutdown.
export class SleepTimers {
  constructor(app) {
    this.app = app;
    this.jobs = new Map();
    const on = (type, fn) => app.bus.on(type, ({ data }) => fn(data));
    on('state_changed', ({ deviceId, capability, newValue }) => {
      if (capability === 'switch' && newValue === false) this.cancel(deviceId);
    });
    on('device_removed', ({ deviceId }) => this.cancel(deviceId));
    on('availability', ({ deviceId, online }) => { if (!online) this.cancel(deviceId); });
    on('acl_changed', ({ deviceId }) => {
      const job = this.jobs.get(deviceId);
      if (job && !this.allowed(job)) this.cancel(deviceId);
    });
  }

  allowed({ deviceId, userId, role }) {
    const user = this.app.users.getById(userId);
    const device = this.app.registry.devices.get(deviceId);
    return user?.enabled && user.role === role && ['admin', 'member'].includes(role) &&
      ['light', 'ac'].includes(device?.category) &&
      device.capabilities.some(c => c.kind === 'switch' && c.writable && c.role !== 'setting') &&
      this.app.permissions.canControl(role, deviceId, 'switch');
  }

  // Called on device.list. Deadlines are relative to avoid phone/gateway clock drift.
  describe(devices, session) {
    for (const d of devices) {
      const job = this.jobs.get(d.id);
      if (job && this.allowed({ ...session, deviceId: d.id })) {
        d.sleepTimerId = job.id;
        d.sleepDueAt = job.due;
        d.sleepRemainingMs = Math.max(0, job.due - this.app.now());
      }
    }
  }

  cancel(deviceId, notify = true) {
    const job = this.jobs.get(deviceId);
    if (!job) return;
    clearTimeout(job.handle);
    this.jobs.delete(deviceId);
    if (notify) this.app.bus.emit('sleep_changed', { deviceId });
  }

  cancelUser(id) {
    for (const job of this.jobs.values()) if (job.userId === id) this.cancel(job.deviceId);
  }

  set({ deviceId, seconds, expectedTimerId }, { userId, role }) {
    if (!validDuration(seconds)) throw new AppError('请选择 10 秒或 1 至 180 整分钟', { code: ErrorCode.BAD_PARAMS });
    const job = { deviceId, userId, role, due: this.app.now() + seconds * 1000 };
    if (!this.allowed(job)) throw new AppError('仅支持有开关权限的灯和空调', { code: ErrorCode.FORBIDDEN });
    // The deadline alone is ambiguous when two clients choose the same duration.
    if (expectedTimerId !== undefined && this.jobs.get(deviceId)?.id !== expectedTimerId) {
      throw new AppError('倒计时已变更，请核对最新设置', { code: ErrorCode.BAD_PARAMS });
    }
    if (seconds && !this.app.registry.getDevice(deviceId).online) {
      throw new AppError('设备离线', { code: ErrorCode.OFFLINE });
    }
    if (seconds && this.app.registry.getState(deviceId).switch !== true) {
      throw new AppError('请先打开设备', { code: ErrorCode.BAD_PARAMS });
    }
    this.cancel(deviceId, false);
    if (seconds) {
      job.id = randomId('sleep_');
      this.jobs.set(deviceId, job);
      job.handle = setTimeout(() => this.finish(job).catch(err => this.app.logger.warn(err.message)), seconds * 1000);
      job.handle.unref?.();
    }
    this.app.recordAudit({ userId, action: seconds ? 'sleep.set' : 'sleep.cancel', target: deviceId });
    this.app.bus.emit('sleep_changed', { deviceId });
    return { deviceId, remainingMs: seconds * 1000, ...(seconds ? { timerId: job.id } : {}) };
  }

  async finish(job) {
    const { deviceId, userId } = job;
    if (this.jobs.get(deviceId) !== job) return;
    this.cancel(deviceId);
    if (!this.allowed(job) || !this.app.registry.getDevice(deviceId).online ||
        this.app.registry.getState(deviceId).switch !== true) return;
    const result = await this.app.control.control({ deviceId, capability: 'switch', value: false, actor: 'sleep-timer' });
    this.app.recordAudit({ userId, action: 'sleep.off', target: deviceId, result: result.ok ? 'success' : 'failure' });
  }

  stop() {
    for (const id of this.jobs.keys()) this.cancel(id, false);
  }
}
