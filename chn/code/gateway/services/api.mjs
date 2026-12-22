/**
 * gateway/services/api.mjs
 * 业务 API 分发层（契约见 contracts/gateway-api.d.ts）。
 *
 * 职责：
 *   - 方法路由与权限判定（FR-7.2 / FR-4.5）
 *   - 把业务异常翻译成对外错误码
 *   - 写审计日志（FR-7.6）
 *
 * 这一层与传输无关：WebSocket、HTTP、单元测试都复用同一套分发。
 */

import { AppError, ErrorCode } from '../core/errors.mjs';
import { auditRange, exportLogs, pageLogs } from './audit.mjs';
import { ReleaseService } from './upgrade.mjs';

/** 只读方法：任何已登录角色可用 */
const READ_ONLY = new Set([
  'system.hello',
  'auth.me',
  'area.list',
  'device.list',
  'state.get',
  'scene.list',
  'automation.list',
  'access.logs',
  'climate.profile',
  'ops.selfCheck',
  'lighting.motion.get',
]);

/** 管理方法：仅 admin */
const ADMIN_ONLY = new Set([
  'device.add',
  'device.remove',
  'device.rename',
  'device.acl.get',
  'device.acl.set',
  'device.acl.reset',
  'gateway.drivers',
  'gateway.list',
  'gateway.add',
  'gateway.remove',
  'gateway.refresh',
  'gateway.devices',
  'gateway.selectDevices',
  'automation.save',
  'automation.remove',
  'automation.toggle',
  'automation.acl.set',
  'member.list',
  'member.create',
  'member.update',
  'member.delete',
  'member.resetPassword',
  'audit.list',
  'audit.export',
  'lighting.motion.set',
  'ops.upgrade.status',
  'ops.upgrade.stage',
  'ops.upgrade.apply',
]);

const AUDIT_FAILURE = new Set([
  ...ADMIN_ONLY, 'auth.login', 'auth.logout', 'auth.changePassword', 'access.open', 'access.lock',
  'control.set', 'scene.run', 'automation.run',
]);
const auditTarget = params => {
  const target = params?.deviceId ?? params?.automationId ?? params?.sceneId ?? params?.gatewayId ?? params?.userId;
  return typeof target === 'string' ? target.slice(0, 256) : null;
};

export class ApiService {
  constructor({ app, logger = null, upgrades = new ReleaseService() }) {
    this.app = app;
    this.logger = logger ?? app.logger;
    this.upgrades = upgrades;
    this.handlers = {
      'auth.login': this.login,
      'auth.logout': this.logout,
      'auth.me': this.me,
      'auth.changePassword': this.changePassword,
      'system.hello': this.hello,
      'area.list': this.areaList,
      'device.list': this.deviceList,
      'device.add': this.deviceAdd,
      'device.remove': this.deviceRemove,
      'device.rename': this.deviceRename,
      'device.acl.get': this.deviceAclGet,
      'device.acl.set': this.deviceAclSet,
      'device.acl.reset': this.deviceAclReset,
      'gateway.drivers': this.gatewayDrivers,
      'gateway.list': this.gatewayList,
      'gateway.add': this.gatewayAdd,
      'gateway.remove': this.gatewayRemove,
      'gateway.refresh': this.gatewayRefresh,
      'gateway.devices': this.gatewayDevices,
      'gateway.selectDevices': this.gatewaySelectDevices,
      'state.get': this.stateGet,
      'climate.profile': this.climateProfile,
      'lighting.motion.get': this.lightingMotionGet,
      'lighting.motion.set': this.lightingMotionSet,
      'control.set': this.controlSet,
      'scene.list': this.sceneList,
      'scene.run': this.sceneRun,
      'automation.list': this.automationList,
      'automation.save': this.automationSave,
      'automation.remove': this.automationRemove,
      'automation.toggle': this.automationToggle,
      'automation.acl.set': this.automationAclSet,
      'automation.run': this.automationRun,
      'member.list': this.memberList,
      'member.create': this.memberCreate,
      'member.update': this.memberUpdate,
      'member.delete': this.memberDelete,
      'member.resetPassword': this.memberResetPassword,
      'access.open': this.accessOpen,
      'access.lock': this.accessLock,
      'access.logs': this.accessLogs,
      'audit.list': this.auditList,
      'audit.export': this.auditExport,
      'ops.selfCheck': this.selfCheck,
      'ops.upgrade.status': this.upgradeStatus,
      'ops.upgrade.stage': this.upgradeStage,
      'ops.upgrade.apply': this.upgradeApply,
    };
  }

  /**
   * 统一入口。
   * @param {{method: string, params?: object, token?: string}} req
   * @returns {Promise<{ok: true, data: any}>}
   */
  async call({ method, params = {}, token }, { source = 'app' } = {}) {
    const handler = Object.hasOwn(this.handlers, method) ? this.handlers[method] : null;
    if (!handler) {
      throw new AppError(`未知方法 ${method}`, { code: ErrorCode.BAD_PARAMS });
    }

    let session = null;
    try {
      if (method !== 'auth.login' && method !== 'system.hello') session = this.sessionFor(token);
      if (ADMIN_ONLY.has(method)) {
        this.app.sessions.requireRole(session, 'admin');
      } else if (!READ_ONLY.has(method) && method !== 'auth.login' && method !== 'auth.logout') {
        this.app.sessions.requireRole(session, 'member');
      }
      if (!params || typeof params !== 'object' || Array.isArray(params)) {
        throw new AppError('操作参数必须是对象', { code: ErrorCode.BAD_PARAMS });
      }
      const data = await handler.call(this, params, session, source);
      return { ok: true, data };
    } catch (err) {
      if (AUDIT_FAILURE.has(method) || err?.code === ErrorCode.FORBIDDEN) {
        const identity = method === 'auth.login' ? this.app.users.getByName(params?.name)?.id : session?.userId;
        this.app.recordAudit({
          userId: identity ?? null, action: method === 'auth.login' ? 'login' : method,
          target: method === 'auth.login' ? null : auditTarget(params), result: 'failure',
          code: err instanceof AppError ? err.code : ErrorCode.INTERNAL,
        });
      }
      throw err;
    }
  }

  sessionFor(token) {
    const session = this.app.sessions.verify(token);
    const user = this.app.users.getById(session.userId);
    if (!user || user.enabled === false) {
      this.app.sessions.revoke(token);
      throw new AppError('账户不存在或已禁用', { code: ErrorCode.UNAUTHORIZED });
    }
    session.role = user.role;
    session.name = user.name;
    return session;
  }

  /* ------------------------------ 认证 ------------------------------ */

  async login({ name, password }) {
    const user = this.app.users.authenticate(name, password);
    const session = this.app.sessions.issue(user);
    this.app.recordAudit({ userId: user.id, action: 'login', result: 'success' });
    return {
      token: session.token,
      role: session.role,
      expiresAt: session.expiresAt,
      user: safeUser(user),
    };
  }

  async logout(_params, session) {
    this.app.sessions.revoke(session.token);
    this.app.recordAudit({ userId: session.userId, action: 'logout', result: 'success' });
    return {};
  }

  async me(_params, session) {
    const user = this.app.users.getById(session.userId);
    if (!user) throw new AppError('成员不存在', { code: ErrorCode.NOT_FOUND });
    return { user: safeUser(user) };
  }

  async changePassword({ oldPassword, newPassword }, session) {
    const result = this.app.members.changePassword({ userId: session.userId, oldPassword, newPassword });
    this.app.recordAudit({ userId: session.userId, action: 'auth.changePassword', result: 'success' });
    return result;
  }

  async hello() {
    return {
      gatewayId: this.app.config.gatewayId ?? 'gateway-001',
      version: this.app.constructor.VERSION ?? '1.0.0',
      protocolVersion: 1,
      keyFingerprint: this.app.keystore?.fingerprint ?? 'unavailable',
    };
  }

  /* ------------------------------ 读取 ------------------------------ */

  async areaList() {
    return { areas: this.app.registry.listAreas() };
  }

  async deviceList(_params, session) {
    const snapshot = this.app.permissions.snapshotForRole(this.app.registry.snapshot(), session.role);
    const environment = {};
    for (const device of snapshot.devices) {
      const state = snapshot.states[device.id];
      if (!Object.hasOwn(state, 'temperature') || !Object.hasOwn(state, 'humidity')) continue;
      const sample = this.app.registry.environmentSample(device.id);
      if (sample) environment[device.id] = sample;
    }
    return {
      ...snapshot,
      environment,
      pending: session.role === 'admin' ? this.app.devices.listPending() : [],
      gateways: session.role === 'admin' ? this.app.gateways.list() : [],
    };
  }

  async stateGet({ entityIds, deviceId }, session) {
    const states = {};
    let entities;
    if (entityIds?.length) {
      entities = entityIds
        .map((id) => this.app.registry.entities.get(id))
        .filter((e) => e && this.app.permissions.canReadCapability(session.role, e.deviceId, e.capability));
    } else {
      entities = this.app.registry.listDevices()
        .filter((d) => (!deviceId || d.id === deviceId) && this.app.permissions.canReadDevice(session.role, d.id))
        .flatMap((d) => this.app.registry.entitiesOf(d.id))
        .filter((e) => this.app.permissions.canReadCapability(session.role, e.deviceId, e.capability));
    }

    for (const e of entities) {
      states[e.id] = { value: e.value, updatedAt: e.updatedAt, stale: this.app.registry.isStale(e) };
    }
    return { states };
  }

  async gatewayDrivers() {
    return { drivers: this.app.driverCatalog?.list?.() ?? [] };
  }

  async gatewayList() {
    return { gateways: this.app.gateways.list() };
  }

  async gatewayAdd({ endpoint, name, expectedKind, type, driver, config }, session) {
    const gateway = await this.app.gateways.add({
      type: type ?? driver ?? 'lan',
      endpoint,
      name,
      config,
      restoreRemoved: true,
      expectedKind: expectedKind || null,
    });
    this.app.recordAudit({
      userId: session.userId,
      action: 'gateway.add',
      target: gateway.id,
      result: 'success',
    });
    return { gateway };
  }

  async gatewayRemove({ gatewayId }, session) {
    const gateway = this.app.gateways.get(gatewayId);
    const deviceIds = [...(gateway?.deviceIds ?? [])];
    const result = await this.app.gateways.remove(gatewayId);
    for (const deviceId of deviceIds) this.app.permissions.forgetDevice(deviceId);
    this.app.clearDeviceRemoved(deviceIds);
    this.app.recordAudit({ userId: session.userId, action: 'gateway.remove', target: gatewayId, result: 'success' });
    return result;
  }

  async gatewayRefresh({ gatewayId }, session) {
    const gateway = await this.app.gateways.refresh(gatewayId, { restoreRemoved: true });
    this.app.recordAudit({ userId: session.userId, action: 'gateway.refresh', target: gatewayId, result: 'success' });
    return { gateway };
  }

  async gatewayDevices({ gatewayId }) {
    const gateway = this.app.gateways.get(gatewayId);
    const descriptors = await gateway.driver.refresh();
    const selected = new Set(gateway.selectedDeviceIds ?? gateway.deviceIds);
    return {
      selectedDeviceIds: [...selected],
      devices: descriptors.map((d) => ({
        id: d.id,
        name: d.name ?? d.id,
        category: d.category ?? 'sensor',
        selected: selected.has(d.id),
        imported: this.app.registry.hasDevice(d.id),
      })),
    };
  }

  async gatewaySelectDevices({ gatewayId, deviceIds }, session) {
    if (!Array.isArray(deviceIds)) {
      throw new AppError('deviceIds 必须是数组', { code: ErrorCode.BAD_PARAMS });
    }
    const result = await this.app.gateways.selectDevices(gatewayId, deviceIds);
    for (const deviceId of result.removedDeviceIds) this.app.permissions.forgetDevice(deviceId);
    this.app.recordAudit({
      userId: session.userId,
      action: 'gateway.selectDevices',
      target: gatewayId,
      result: 'success',
    });
    return { gateway: result.gateway, removedDeviceIds: result.removedDeviceIds };
  }

  async sceneList(_params, session) {
    return {
      scenes: this.app.scenes.list()
        .map((scene) => this.app.permissions.sceneView(scene, session.role))
        .filter(Boolean),
    };
  }

  /** 品牌能力子集：供界面置灰（FR-3.3） */
  async climateProfile({ deviceId }, session) {
    this.app.permissions.assertCanRead(session.role, deviceId);
    return this.app.climate.capabilitiesFor(deviceId);
  }

  async automationList(_params, session) {
    return {
      automations: this.app.automations.list()
        .map((automation) => this.app.permissions.automationView(automation, session.role))
        .filter(Boolean),
    };
  }

  async accessLogs(params, session) {
    const inRange = auditRange(params, this.app.now());
    return pageLogs(this.app.access.logs, params,
      entry => inRange(entry) && this.app.permissions.canReadAccessLog(session.role, entry));
  }

  async auditList(params) {
    return pageLogs(this.app.audit, params, auditRange(params, this.app.now()));
  }

  async auditExport(params, session) {
    const { kind = 'audit' } = params;
    if (kind !== 'audit' && kind !== 'access') throw new AppError('日志类型无效', { code: ErrorCode.BAD_PARAMS });
    const records = kind === 'audit' ? this.app.audit : this.app.access.logs;
    const result = exportLogs(records, auditRange(params, this.app.now()));
    this.app.recordAudit({ userId: session.userId, action: 'audit.export', target: kind });
    return result;
  }

  /* ------------------------------ 写操作 ------------------------------ */

  async deviceAdd({ descriptor }, session) {
    const record = await this.app.devices.addDevice(descriptor);
    this.app.clearDeviceRemoved([record.id]);
    this.app.permissions.ensureDevice(record);
    this.app.schedulePersist();
    this.app.recordAudit({ userId: session.userId, action: 'device.add', target: record.id, result: 'success' });
    return { id: record.id };
  }

  async deviceRemove({ deviceId }, session) {
    await this.app.devices.removeDevice(deviceId);
    this.app.permissions.forgetDevice(deviceId);
    const gatewayRemoved = await this.app.gateways.handleDeviceRemoved(deviceId);
    if (gatewayRemoved) {
      // 最后一台设备被删后网关也删除；下次重新添加网关时应恢复完整设备。
      this.app.clearDeviceRemoved([deviceId]);
    } else {
      this.app.markDeviceRemoved(deviceId);
    }
    this.app.recordAudit({ userId: session.userId, action: 'device.remove', target: deviceId, result: 'success' });
    return {};
  }

  async deviceAclGet({ deviceId }) {
    return { acl: this.app.permissions.getDeviceAcl(deviceId) };
  }

  async deviceAclSet({ deviceId, visibleToMembers, memberControls }, session) {
    const acl = this.app.permissions.setDeviceAcl(deviceId, { visibleToMembers, memberControls });
    this.app.recordAudit({ userId: session.userId, action: 'device.acl.set', target: deviceId, result: 'success' });
    return { acl };
  }

  async deviceAclReset({ deviceId }, session) {
    const acl = this.app.permissions.resetDeviceAcl(deviceId);
    this.app.schedulePersist();
    this.app.recordAudit({ userId: session.userId, action: 'device.acl.reset', target: deviceId, result: 'success' });
    return { acl };
  }

  async deviceRename({ deviceId, name, areaId }, session) {
    const patch = {};
    if (name !== undefined) patch.name = name;
    if (areaId !== undefined) patch.areaId = areaId;
    this.app.registry.updateDevice(deviceId, patch);
    this.app.recordAudit({ userId: session.userId, action: 'device.rename', target: deviceId, result: 'success' });
    return {};
  }

  /** 控制入口：按设备类别路由到对应业务中心 */
  async controlSet({ deviceId, capability, value }, session) {
    const device = this.app.registry.getDevice(deviceId);
    this.app.permissions.assertCanControl(session.role, deviceId, capability);

    if (device.category === 'lock') {
      throw new AppError('请使用专用门禁接口，开锁需二次确认', { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }

    let result;
    if (device.category === 'light') {
      if (capability === 'switch') result = await this.app.lighting.setSwitch(deviceId, value, session.name);
      else if (capability === 'brightness') result = await this.app.lighting.setBrightness(deviceId, value, session.name);
      else if (capability === 'color_temp') result = await this.app.lighting.setColorTemp(deviceId, value, session.name);
      else result = await this.app.control.control({ deviceId, capability, value, actor: session.name });
    } else if (device.category === 'ac') {
      result = await this.app.climate.set(deviceId, capability, value, session.name);
    } else {
      result = await this.app.control.control({ deviceId, capability, value, actor: session.name });
    }

    if (!result.ok) {
      throw new AppError(result.message ?? '控制失败', { code: codeOfReason(result.reason), reason: result.reason });
    }
    this.app.recordAudit({ userId: session.userId, action: `control.${capability}`, target: deviceId });
    return result;
  }

  async sceneRun({ sceneId }, session) {
    if (!this.app.permissions.canRunScene(session.role, sceneId)) {
      throw new AppError('权限不足：管理员未开放该场景', { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }
    const scene = this.app.scenes.get(sceneId);
    if (!scene) throw new AppError('场景不存在', { code: ErrorCode.NOT_FOUND });
    if (session.role !== 'admin') {
      for (const action of scene.actions ?? []) {
        this.app.permissions.assertCanControl(session.role, action.deviceId, action.capability);
      }
    }
    const record = await this.app.scenes.run(sceneId, { actor: session.name });
    this.app.recordAudit({ userId: session.userId, action: 'scene.run', target: sceneId, result: record.ok ? 'success' : 'failure' });
    return { sceneId, ok: record.ok, results: record.results, elapsedMs: record.elapsedMs };
  }

  async automationSave({ automation }, session) {
    const saved = this.app.automations.save(automation);
    this.app.permissions.ensureAutomation(saved);
    this.app.schedulePersist();
    this.app.recordAudit({ userId: session.userId, action: 'automation.save', target: saved.id, result: 'success' });
    return { id: saved.id };
  }

  async automationRemove({ automationId }, session) {
    if (!this.app.automations.get(automationId)) {
      throw new AppError('自动化不存在', { code: ErrorCode.NOT_FOUND });
    }
    this.app.automations.remove(automationId);
    this.app.permissions.automationAcl.delete(automationId);
    this.app.schedulePersist();
    this.app.recordAudit({ userId: session.userId, action: 'automation.remove', target: automationId, result: 'success' });
    return { automationId, removed: true };
  }

  async automationToggle({ automationId, enabled }, session) {
    const automation = this.app.automations.get(automationId);
    if (!automation) throw new AppError('自动化不存在', { code: ErrorCode.NOT_FOUND });
    const active = this.app.automations.setEnabled(automationId, enabled);
    this.app.schedulePersist();
    this.app.recordAudit({ userId: session.userId, action: 'automation.toggle', target: automationId, result: 'success' });
    return { automationId, enabled: active };
  }

  async automationAclSet({ automationId, visibleToMembers, runnableByMembers }, session) {
    if (!this.app.automations.get(automationId)) {
      throw new AppError('自动化不存在', { code: ErrorCode.NOT_FOUND });
    }
    const acl = this.app.permissions.setAutomationAcl(automationId, { visibleToMembers, runnableByMembers });
    this.app.schedulePersist();
    this.app.recordAudit({ userId: session.userId, action: 'automation.acl.set', target: automationId, result: 'success' });
    return { acl };
  }

  async automationRun({ automationId }, session) {
    const automation = this.app.automations.get(automationId);
    if (!automation) throw new AppError('自动化不存在', { code: ErrorCode.NOT_FOUND });
    if (!this.app.permissions.canRunAutomation(session.role, automationId)) {
      throw new AppError('权限不足：管理员未开放该自动化', { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }
    if (session.role !== 'admin') {
      for (const action of automation.actions ?? []) {
        this.app.permissions.assertCanControl(session.role, action.deviceId, action.capability);
      }
    }
    const record = await this.app.automations.fire(automation, { reason: '立即执行' });
    this.app.recordAudit({
      userId: session.userId,
      action: 'automation.run',
      target: automationId,
      result: record?.ok === false ? 'failure' : 'success',
    });
    return { automationId, ok: record?.ok !== false, results: record?.results ?? [] };
  }

  async accessOpen({ deviceId, confirm }, session, source) {
    this.app.permissions.assertCanControl(session.role, deviceId, 'lock');
    const result = await this.app.access.open({
      deviceId,
      userId: session.userId,
      method: source,
      confirm,
      role: session.role,
    });
    if (!result.ok) {
      throw new AppError(result.message ?? '开锁失败', { code: codeOfReason(result.reason), reason: result.reason });
    }
    this.app.recordAudit({ userId: session.userId, action: 'access.open', target: deviceId });
    return result;
  }

  async accessLock({ deviceId }, session) {
    this.app.permissions.assertCanControl(session.role, deviceId, 'lock');
    const result = await this.app.access.lock({ deviceId, userId: session.userId });
    if (!result.ok) throw new AppError(result.message ?? '上锁失败', { code: codeOfReason(result.reason), reason: result.reason });
    this.app.recordAudit({ userId: session.userId, action: 'access.lock', target: deviceId });
    return result;
  }

  async lightingMotionGet() {
    return { enabled: this.app.lighting.config.motionEnabled };
  }

  async lightingMotionSet({ enabled }, session) {
    if (typeof enabled !== 'boolean') throw new AppError('联动状态必须为布尔值', { code: ErrorCode.BAD_PARAMS });
    const lighting = this.app.lighting;
    const previous = lighting.config.motionEnabled;
    lighting.config.motionEnabled = enabled;
    if (!this.app.persistNow()) {
      lighting.config.motionEnabled = previous;
      throw new AppError('联动配置写入失败', { code: ErrorCode.INTERNAL });
    }
    if (!enabled) lighting.resetMotionTracking();
    this.app.recordAudit({ userId: session.userId, action: 'lighting.motion.set' });
    return { enabled };
  }

  upgradeStatus() {
    return this.upgrades.getStatus();
  }

  upgradeStage(_params, session) {
    const status = this.upgrades.getStatus();
    if (!status.enabled || status.phase === 'restarting') return this.upgrades.stage();
    if (this.upgrades.downloading || status.phase === 'staged') return status;
    this.upgrades.stage().then(
      () => this.app.recordAudit({ userId: session.userId, action: 'ops.upgrade.stage' }),
      error => this.app.recordAudit({ userId: session.userId, action: 'ops.upgrade.stage', result: 'failure', code: error.code }),
    );
    return this.upgrades.getStatus();
  }

  upgradeApply(_params, session) {
    const status = this.upgrades.apply();
    this.app.recordAudit({ userId: session.userId, action: 'ops.upgrade.apply' });
    return status;
  }

  /* ------------------------------ 成员 ------------------------------ */

  async memberList() {
    return { members: this.app.members.list() };
  }

  async memberCreate({ name, password, role, displayName }, session) {
    const member = this.app.members.create({ name, password, role, displayName }, session);
    return { member };
  }

  async memberUpdate({ userId, role, displayName, enabled }, session) {
    const member = this.app.members.update({ userId, role, displayName, enabled }, session);
    return { member };
  }

  async memberDelete({ userId }, session) {
    return this.app.members.remove({ userId }, session);
  }

  async memberResetPassword({ userId, password }, session) {
    return this.app.members.resetPassword({ userId, password }, session);
  }

  /** 自检（FR-8.1） */
  async selfCheck() {
    const checks = [];
    const devices = this.app.registry.listDevices();
    checks.push({
      name: '设备总数',
      ok: devices.length > 0,
      detail: `${devices.length} 台，在线 ${devices.filter((d) => d.online).length} 台`,
      suggestion: devices.length === 0 ? '请检查驱动是否启动' : undefined,
    });
    checks.push({
      name: '驱动加载',
      ok: this.app.devices.drivers.size > 0,
      detail: [...this.app.devices.drivers.keys()].join(', '),
    });
    checks.push({
      name: '品牌适配器',
      ok: this.app.adapters.list().length >= 3,
      detail: this.app.adapters.list().map((a) => `${a.brand}(${a.transport})`).join(', '),
    });
    checks.push({
      name: '密钥库',
      ok: Boolean(this.app.keystore),
      detail: this.app.keystore ? `active v${this.app.keystore.activeVersion}, fp=${this.app.keystore.fingerprint}` : '未初始化',
      suggestion: this.app.keystore ? undefined : '调用 initSecurity()',
    });
    checks.push({
      name: '离线设备',
      ok: devices.every((d) => d.online || d.category === 'sensor'),
      detail: devices.filter((d) => !d.online).map((d) => d.name).join(', ') || '无',
    });
    checks.push({
      name: '定时灯光待补发',
      ok: true,
      detail: `${this.app.automations.offlineQueue.size} 条`,
    });
    checks.push({
      name: '审计日志',
      ok: !this.app.auditStorageError,
      detail: this.app.auditStorageError ? '落盘失败，当前仅保留内存记录'
        : this.app.auditJournal ? '加密落盘正常' : '仅当前进程内存',
    });

    this.app.metrics.staleDevices = devices.filter((d) =>
      d.online && this.app.registry.isDeviceStale(d.id)).length;
    return { at: this.app.now(), checks, metrics: { ...this.app.metrics } };
  }
}

function safeUser(user) {
  return {
    id: user.id,
    name: user.name,
    displayName: user.displayName,
    role: user.role,
    enabled: user.enabled !== false,
    createdAt: user.createdAt,
    updatedAt: user.updatedAt,
  };
}

function codeOfReason(reason) {
  switch (reason) {
    case 'offline':
      return ErrorCode.OFFLINE;
    case 'timeout':
      return ErrorCode.TIMEOUT;
    case 'unsupported':
      return ErrorCode.UNSUPPORTED;
    case 'forbidden':
      return ErrorCode.FORBIDDEN;
    default:
      return ErrorCode.INTERNAL;
  }
}
