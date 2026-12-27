/**
 * gateway/security/permissions.mjs
 * 管理员 / 普通用户权限模型。
 *
 * 设计：
 *   - 管理员永远全量可见、可控；
 *   - 普通用户的设备可见性和可控制能力由 ACL 决定；
 *   - 设备设置（role=setting）默认只对管理员开放；
 *   - 控制权限必须在 API/ControlService 层校验，不能只靠 UI 隐藏。
 */

import { AppError, ErrorCode } from '../core/errors.mjs';

const DEFAULT_ROLE = 'member';

export class PermissionService {
  constructor({ registry, logger = null, bus = null } = {}) {
    this.registry = registry;
    this.logger = logger;
    this.bus = bus;
    /** @type {Map<string, any>} deviceId -> acl */
    this.deviceAcl = new Map();
    /** @type {Map<string, any>} automationId -> acl */
    this.automationAcl = new Map();
    /** @type {Map<string, any>} sceneId -> acl */
    this.sceneAcl = new Map();
  }

  /* ------------------------------ 设备 ACL ------------------------------ */

  ensureDevice(device) {
    if (!device?.id) return null;
    if (!this.deviceAcl.has(device.id)) {
      this.deviceAcl.set(device.id, {
        deviceId: device.id,
        visibleToMembers: true,
        memberControls: defaultMemberControls(device),
        updatedAt: Date.now(),
      });
    }
    return this.deviceAcl.get(device.id);
  }

  getDeviceAcl(deviceId) {
    const device = this.registry.getDevice(deviceId);
    return this.ensureDevice(device);
  }

  setDeviceAcl(deviceId, { visibleToMembers, memberControls } = {}) {
    const device = this.registry.getDevice(deviceId);
    const current = this.ensureDevice(device);
    const next = {
      ...current,
      visibleToMembers: visibleToMembers === undefined ? current.visibleToMembers : Boolean(visibleToMembers),
      memberControls: memberControls === undefined ? current.memberControls : sanitizeControls(device, memberControls),
      updatedAt: Date.now(),
    };
    this.deviceAcl.set(deviceId, next);
    this.bus?.emit('acl_changed', { deviceId, acl: next });
    return next;
  }

  /** 恢复设备默认权限：普通用户可见，且可控制所有非 setting 能力。 */
  resetDeviceAcl(deviceId) {
    const device = this.registry.getDevice(deviceId);
    if (!device) {
      throw new AppError('设备不存在', { code: ErrorCode.NOT_FOUND });
    }
    return this.setDeviceAcl(deviceId, {
      visibleToMembers: true,
      memberControls: defaultMemberControls(device),
    });
  }

  /** 启动后补齐所有设备的 ACL 条目，避免只存在于内存中的默认权限丢失。 */
  ensureAllDevices(devices) {
    for (const device of devices ?? []) this.ensureDevice(device);
  }

  forgetDevice(deviceId) {
    this.deviceAcl.delete(deviceId);
  }

  /* ------------------------------ 判定 ------------------------------ */

  isAdmin(role) {
    return role === 'admin';
  }

  canReadDevice(role, deviceId) {
    if (this.isAdmin(role)) return true;
    const device = this.registry.devices.get(deviceId);
    if (!device) return false;
    const acl = this.ensureDevice(device);
    return Boolean(acl.visibleToMembers);
  }

  canReadAccessLog(role, entry) {
    return this.isAdmin(role) || Boolean(entry.deviceId && this.canReadDevice(role, entry.deviceId));
  }

  canControl(role, deviceId, capability) {
    if (this.isAdmin(role)) return true;
    // 访客不继承成员权限。独立的限时开关授权由 GuestPasses 在控制入口校验。
    if (role !== 'member') return false;
    const device = this.registry.devices.get(deviceId);
    if (!device) return false;
    const acl = this.ensureDevice(device);
    if (!acl.visibleToMembers) return false;
    const descriptor = device.capabilities.find((c) => c.kind === capability);
    if (!descriptor || !descriptor.writable) return false;
    if (descriptor.role === 'setting') return false;
    return acl.memberControls.includes(capability);
  }

  /** 普通用户能读取的能力：设备可见、能力存在、且不是管理员专属设置。 */
  canReadCapability(role, deviceId, capability) {
    if (this.isAdmin(role)) return true;
    if (!this.canReadDevice(role, deviceId)) return false;
    const device = this.registry.devices.get(deviceId);
    const descriptor = device?.capabilities.find((c) => c.kind === capability);
    if (!descriptor) return false;
    return descriptor.role !== 'setting';
  }

  assertCanRead(role, deviceId) {
    if (!this.canReadDevice(role, deviceId)) {
      throw new AppError('权限不足：管理员未开放该设备', { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }
  }

  assertCanControl(role, deviceId, capability) {
    if (!this.canControl(role, deviceId, capability)) {
      throw new AppError('权限不足：管理员未授予该控制项', { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }
  }

  /* ------------------------------ 视图过滤 ------------------------------ */

  /** 按角色返回设备视图；普通用户隐藏被 ACL 禁止的设备和设置项。 */
  deviceView(device, role) {
    const acl = this.ensureDevice(device);
    if (!this.isAdmin(role) && !acl.visibleToMembers) return null;

    if (this.isAdmin(role)) {
      return {
        ...device,
        acl: { ...acl },
        permissions: { canControlAll: true },
      };
    }

    const isMember = role === 'member';
    const controls = new Set(isMember ? acl.memberControls : []);
    const capabilities = device.capabilities
      .filter((cap) => cap.role !== 'setting')
      .map((cap) => ({
        ...cap,
        allowed: cap.writable ? controls.has(cap.kind) : true,
      }));

    return {
      ...device,
      capabilities,
      acl: undefined,
      permissions: {
        canControlAll: false,
        canControl: [...controls],
      },
    };
  }

  snapshotForRole(snapshot, role) {
    const devices = [];
    const states = {};
    for (const device of snapshot.devices ?? []) {
      const view = this.deviceView(device, role);
      if (!view) continue;
      devices.push(view);
      const raw = snapshot.states?.[device.id] ?? this.registry.getState(device.id);
      if (this.isAdmin(role)) {
        states[device.id] = raw;
      } else {
        const visible = new Set(view.capabilities.map((c) => c.kind));
        states[device.id] = Object.fromEntries(
          Object.entries(raw ?? {}).filter(([kind]) => visible.has(kind)),
        );
      }
    }
    return { ...snapshot, devices, states };
  }

  /* ------------------------------ 自动化/场景 ACL ------------------------------ */

  ensureAutomation(automation) {
    if (!automation?.id) return null;
    if (!this.automationAcl.has(automation.id)) {
      this.automationAcl.set(automation.id, {
        automationId: automation.id,
        visibleToMembers: true,
        runnableByMembers: false,
        updatedAt: Date.now(),
      });
    }
    return this.automationAcl.get(automation.id);
  }

  setAutomationAcl(automationId, { visibleToMembers, runnableByMembers } = {}) {
    const current = this.automationAcl.get(automationId) ?? {
      automationId,
      visibleToMembers: true,
      runnableByMembers: false,
      updatedAt: Date.now(),
    };
    const next = {
      ...current,
      visibleToMembers: visibleToMembers === undefined ? current.visibleToMembers : Boolean(visibleToMembers),
      runnableByMembers: runnableByMembers === undefined ? current.runnableByMembers : Boolean(runnableByMembers),
      updatedAt: Date.now(),
    };
    this.automationAcl.set(automationId, next);
    return next;
  }

  automationView(automation, role) {
    const acl = this.ensureAutomation(automation);
    if (!this.isAdmin(role)) {
      if (!acl.visibleToMembers) return null;
      const inputs = (automation.conditions ?? []).map(c => c.entity);
      if (automation.trigger?.kind === 'state') inputs.push(automation.trigger.entity);
      if (inputs.some(id => {
        const i = typeof id === 'string' ? id.lastIndexOf('#') : -1;
        return i < 1 || !this.canReadCapability(role, id.slice(0, i), id.slice(i + 1));
      })) return null;
    }
    return this.isAdmin(role)
      ? { ...automation, acl: { ...acl } }
      : { ...automation, acl: undefined, allowedToRun: this.canRunAutomation(role, automation.id) };
  }

  ensureScene(scene) {
    if (!scene?.id) return null;
    if (!this.sceneAcl.has(scene.id)) {
      this.sceneAcl.set(scene.id, {
        sceneId: scene.id,
        visibleToMembers: true,
        runnableByMembers: true,
        updatedAt: Date.now(),
      });
    }
    return this.sceneAcl.get(scene.id);
  }

  sceneView(scene, role) {
    const acl = this.ensureScene(scene);
    if (!this.isAdmin(role) && (!acl.visibleToMembers || (scene.actions ?? []).some(
      action => !this.canReadCapability(role, action.deviceId, action.capability)))) return null;
    return this.isAdmin(role)
      ? { ...scene, acl: { ...acl } }
      : { ...scene, acl: undefined, allowedToRun: this.canRunScene(role, scene.id) };
  }

  canRunScene(role, sceneId) {
    if (this.isAdmin(role)) return true;
    if (role !== 'member') return false;
    const acl = this.sceneAcl.get(sceneId);
    return Boolean(acl?.visibleToMembers && acl?.runnableByMembers);
  }

  canRunAutomation(role, automationId) {
    if (this.isAdmin(role)) return true;
    if (role !== 'member') return false;
    const acl = this.automationAcl.get(automationId);
    return Boolean(acl?.visibleToMembers && acl?.runnableByMembers);
  }

  /* ------------------------------ 持久化 ------------------------------ */

  toJSON() {
    return {
      devices: [...this.deviceAcl.values()].map((a) => ({ ...a })),
      automations: [...this.automationAcl.values()].map((a) => ({ ...a })),
      scenes: [...this.sceneAcl.values()].map((a) => ({ ...a })),
    };
  }

  load(data) {
    if (!data) return;
    this.deviceAcl.clear();
    this.automationAcl.clear();
    this.sceneAcl.clear();
    for (const acl of data.devices ?? []) {
      if (acl?.deviceId) this.deviceAcl.set(acl.deviceId, { ...acl });
    }
    for (const acl of data.automations ?? []) {
      if (acl?.automationId) this.automationAcl.set(acl.automationId, { ...acl });
    }
    for (const acl of data.scenes ?? []) {
      if (acl?.sceneId) this.sceneAcl.set(acl.sceneId, { ...acl });
    }
  }
}

function defaultMemberControls(device) {
  return (device.capabilities ?? [])
    .filter((c) => c.writable && c.role !== 'setting')
    .map((c) => c.kind);
}

function sanitizeControls(device, list) {
  if (!Array.isArray(list)) return [];
  const allowed = new Set(
    (device.capabilities ?? [])
      .filter((c) => c.writable && c.role !== 'setting')
      .map((c) => c.kind),
  );
  return [...new Set(list.filter((kind) => allowed.has(kind)))];
}

export { DEFAULT_ROLE };
