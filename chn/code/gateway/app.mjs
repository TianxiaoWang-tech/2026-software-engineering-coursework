/**
 * gateway/app.mjs
 * 组合根（composition root）：把内核、驱动、业务、安全、接口装配成一个网关实例。
 *
 * 这里不写业务逻辑，只做"谁依赖谁"的装配，便于单测替换任意一层。
 */

import { EventBus } from './core/bus.mjs';
import { Registry } from './core/registry.mjs';
import { createLogger } from './core/log.mjs';
import { ControlService } from './services/control.mjs';
import { DeviceService } from './services/devices.mjs';
import { GatewayService } from './services/gateways.mjs';
import { SimDriver } from './drivers/sim/driver.mjs';
import { MqttDriver } from './drivers/mqtt/driver.mjs';
import { createDefaultDriverCatalog } from './drivers/catalog.mjs';
import { GreeAdapter } from './adapters/ac-gree/adapter.mjs';
import { MideaAdapter } from './adapters/ac-midea/adapter.mjs';
import { HaierAdapter } from './adapters/ac-haier/adapter.mjs';
import { AcAdapterRegistry } from './adapters/registry.mjs';
import { GuestPasses, HomeMonitor } from './services/home.mjs';
import { SleepTimers } from './services/sleep-timers.mjs';
import { LightingService } from './domains/lighting/lighting.mjs';
import { ClimateService } from './domains/climate/climate.mjs';
import { AccessService } from './domains/access/access.mjs';
import { SceneService, AutomationEngine } from './domains/rules/rules.mjs';
import { UserStore } from './security/users.mjs';
import { SessionStore } from './security/session.mjs';
import { PermissionService } from './security/permissions.mjs';
import { MemberService } from './services/members.mjs';
import { PersistenceService } from './services/persistence.mjs';
import { AuditJournal } from './services/audit.mjs';
import { FileKeyStore } from './security/keystore.mjs';
import { verifyPassword } from './security/crypto.mjs';
import { randomId } from './security/crypto.mjs';

export const GATEWAY_VERSION = '1.0.0';

export class GatewayApp {
  constructor({ config = {}, logger = null, now = () => Date.now(), persistence = null } = {}) {
    this.config = {
      logLevel: 'info',
      mqtt: { enabled: false, host: '127.0.0.1', port: 1883 },
      keystore: { file: null, passphrase: 'home-control-dev' },
      readRepairMs: 30_000,
      ...config,
    };
    this.now = now;
    this.logger = logger ?? createLogger({ level: this.config.logLevel });
    /** 推送可靠性指标，由 WS 服务更新，ops.selfCheck 读取。 */
    this.metrics = {
      clients: 0,
      eventsSent: 0,
      acksReceived: 0,
      retries: 0,
      queueDrops: 0,
      resyncs: 0,
      readRepairs: 0,
      staleDevices: 0,
    };
    this.repairing = new Set();
    this.readRepairTimer = null;
    this.persistence = persistence ?? (this.config.persistenceFile
      ? new PersistenceService({ file: this.config.persistenceFile, logger: this.logger })
      : null);
    this.removedDevices = new Set();

    this.bus = new EventBus({ logger: this.logger });
    this.registry = new Registry({ bus: this.bus, logger: this.logger, now });
    this.control = new ControlService({ registry: this.registry, bus: this.bus, logger: this.logger, now });

    this.devices = new DeviceService({
      registry: this.registry,
      control: this.control,
      bus: this.bus,
      logger: this.logger,
    });
    this.driverCatalog = createDefaultDriverCatalog({
      logger: this.logger,
      now,
      config: this.config,
    });
    this.gateways = new GatewayService({
      registry: this.registry,
      devices: this.devices,
      bus: this.bus,
      driverCatalog: this.driverCatalog,
      logger: this.logger,
      now,
      isRemoved: (deviceId) => this.removedDevices.has(deviceId),
      clearRemoved: (deviceIds) => this.clearDeviceRemoved(deviceIds),
    });

    this.adapters = new AcAdapterRegistry({ logger: this.logger });
    this.lighting = new LightingService({
      registry: this.registry,
      bus: this.bus,
      control: this.control,
      logger: this.logger,
      now,
    });
    this.climate = new ClimateService({
      registry: this.registry,
      bus: this.bus,
      control: this.control,
      adapters: this.adapters,
      logger: this.logger,
      now,
    });
    this.access = new AccessService({
      registry: this.registry,
      bus: this.bus,
      control: this.control,
      logger: this.logger,
      now,
      config: this.config.access ?? {},
    });
    this.scenes = new SceneService({ bus: this.bus, control: this.control, logger: this.logger, now });
    this.automations = new AutomationEngine({
      registry: this.registry,
      bus: this.bus,
      control: this.control,
      logger: this.logger,
      now,
      persist: () => this.persistNow(),
    });

    this.users = new UserStore({ now, logger: this.logger });
    this.sessions = new SessionStore({ now });
    this.permissions = new PermissionService({ registry: this.registry, bus: this.bus, logger: this.logger });
    this.members = new MemberService({
      users: this.users,
      sessions: this.sessions,
      audit: (entry) => this.recordAudit(entry),
      logger: this.logger,
      onChange: () => this.schedulePersist(),
    });
    /** 审计日志（FR-7.6）：只追加，普通成员不可删除 */
    this.audit = [];
    this.auditJournal = null;
    this.auditStorageError = false;
    this.keystore = null;
    this.started = false;
    this.shuttingDown = false;

    // 这些事件都会改变需要落盘的状态；合并写入，避免频繁 IO。
    this.passes = new GuestPasses(this);
    this.sleepTimers = new SleepTimers(this);
    this.monitor = new HomeMonitor(this);
    this.bus.on('acl_changed', () => this.schedulePersist());
    this.bus.on('device_updated', () => this.schedulePersist());
    this.bus.on('device_removed', () => this.schedulePersist());
    this.bus.on('gateway_added', () => this.schedulePersist());
    this.bus.on('gateway_removed', () => this.schedulePersist());
    this.bus.on('gateway_updated', () => this.schedulePersist());
    this.bus.on('access_logged', ({ data }) => this.appendAudit('access', data));
    for (const kind of ['on', 'off']) this.bus.on('lighting_auto_' + kind, ({ data }) => {
      for (const target of data.lights) this.recordAudit({
        userId: 'motion', action: 'motion.' + kind, target, value: kind === 'on',
      });
    });
    this.bus.on('automation_fired', ({ data }) => {
      if (data.reason === '立即执行') return;
      this.recordAudit({ userId: 'automation:' + data.automationId, target: data.automationId,
        action: 'automation.fired', result: data.ok ? 'success' : 'failure' });
    });
    this.bus.on('offline_automation_result', ({ data }) => this.recordAudit({
      userId: `automation:${data.automationId}`,
      action: 'automation.retry',
      target: `${data.action.deviceId}.${data.action.capability}`,
      result: data.result.ok ? 'success' : 'failure',
    }));
  }

  /** 密钥层初始化（HUKS 的参考实现） */
  initSecurity({ file, passphrase } = {}) {
    const file0 = file ?? this.config.keystore.file;
    if (!file0) {
      // 未指定文件时使用内存密钥库（测试/演示）
      this.keystore = new FileKeyStore({
        file: `${process.cwd()}/.runtime/keys.json`,
        passphrase: passphrase ?? this.config.keystore.passphrase,
        logger: this.logger,
      }).init();
    } else {
      this.keystore = new FileKeyStore({ file: file0, passphrase: passphrase ?? this.config.keystore.passphrase, logger: this.logger }).init();
    }
    return this.keystore;
  }

  /** 初始账户：首次启动创建管理员（FR-7.1） */
  initAccounts({ adminName = 'admin', adminPassword = 'admin12345', demoAccounts = true } = {}) {
    if (this.users.list().length === 0) {
      this.users.create({ name: adminName, password: adminPassword, role: 'admin' });
      if (demoAccounts) {
        this.users.create({ name: 'member', password: 'member12345', role: 'member' });
        this.users.create({ name: 'guest', password: 'guest12345', role: 'guest' });
      }
    }
    return this.users.list();
  }

  /** 注册三个品牌适配器：上层只传统一能力，映射由适配器完成 */
  initAdapters() {
    const send = async (deviceId, capability, value) => this.control.control({ deviceId, capability, value, actor: 'adapter' });
    this.adapters.register(new GreeAdapter({ logger: this.logger.child('gree'), send }));
    this.adapters.register(new MideaAdapter({ logger: this.logger.child('midea'), send }));
    this.adapters.register(new HaierAdapter({ logger: this.logger.child('haier'), send }));
    return this.adapters;
  }

  /** 演示场景与自动化（答辩时一键展示联动能力） */
  seedScenes() {
    this.scenes.save({
      id: 'scene-home',
      name: '回家',
      actions: [
        { deviceId: 'sim-light-living', capability: 'switch', value: true },
        { deviceId: 'sim-light-living', capability: 'brightness', value: 80 },
        { deviceId: 'ac-gree-living', capability: 'switch', value: true },
        { deviceId: 'ac-gree-living', capability: 'target_temp', value: 24 },
      ],
    });
    this.scenes.save({
      id: 'scene-away',
      name: '离家',
      actions: [
        { deviceId: 'sim-light-living', capability: 'switch', value: false },
        { deviceId: 'sim-light-bedroom', capability: 'switch', value: false },
        { deviceId: 'ac-gree-living', capability: 'switch', value: false },
        { deviceId: 'ac-midea-bedroom', capability: 'switch', value: false },
      ],
    });
    this.scenes.save({
      id: 'scene-sleep',
      name: '睡眠',
      actions: [
        { deviceId: 'sim-light-living', capability: 'switch', value: false },
        { deviceId: 'sim-light-bedroom', capability: 'switch', value: true },
        { deviceId: 'sim-light-bedroom', capability: 'brightness', value: 10 },
      ],
    });

    this.automations.save({
      id: 'auto-humidity',
      name: '湿度过高开除湿',
      trigger: { kind: 'state', entity: 'sim-sensor-living#humidity', on: 'above', value: 70 },
      conditions: [],
      actions: [{ deviceId: 'ac-gree-living', capability: 'hvac_mode', value: 'dry' }],
      cooldownMs: 60_000,
    });
    this.automations.save({
      id: 'auto-night-off',
      name: '23:00 关客厅主灯',
      trigger: { kind: 'time', at: '23:00' },
      conditions: [],
      actions: [{ deviceId: 'sim-light-living', capability: 'switch', value: false }],
    });
    return { scenes: this.scenes.list(), automations: this.automations.list() };
  }

  /** 启动：仿真驱动 + 可选 MQTT 驱动 + 业务引擎 */
  async start({ withMqtt = null } = {}) {
    if (this.started) return this;
    this.shuttingDown = false;

    this.initSecurity();
    const saved = this.persistence?.load(this.keystore) ?? null;
    // Restore aggregates before driver discovery delivers the first live samples.
    this.monitor.restore(saved?.homeHistory);
    if (typeof saved?.lightingMotionEnabled === 'boolean') {
      this.lighting.config.motionEnabled = saved.lightingMotionEnabled;
    }
    if (saved) {
      this.removedDevices = new Set(saved.removedDevices ?? []);
    }

    this.registry.addArea({ id: 'living', name: '客厅', sort: 1 });
    this.registry.addArea({ id: 'bedroom', name: '主卧', sort: 2 });
    this.registry.addArea({ id: 'study', name: '书房', sort: 3 });
    this.registry.addArea({ id: 'corridor', name: '走廊', sort: 4 });
    this.registry.addArea({ id: 'entrance', name: '玄关', sort: 5 });

    if (this.persistence?.file) {
      this.auditJournal = new AuditJournal({
        directory: `${this.persistence.file}.audit`, keystore: this.keystore, now: this.now,
      });
      for (const { kind, entry } of this.auditJournal.load()) {
        (kind === 'audit' ? this.audit : this.access.logs).push(entry);
      }
    }
    if (saved?.users?.length) {
      this.users.load(saved.users);
    } else {
      this.initAccounts(this.config.accounts ?? {});
    }
    if (saved?.acl) this.permissions.load(saved.acl);
    this.initAdapters();
    await this.adapters.initAll();

    // 一键演示默认只接局域网模拟器；测试/纯端内演示可开启 simDriver。
    const simEnabled = this.config.simDriver !== false;
    if (simEnabled) {
      const sim = new SimDriver({ logger: this.logger.child('sim') });
      this.devices.registerDriver(sim);
      this.sim = sim;
    }

    const useMqtt = withMqtt ?? this.config.mqtt.enabled;
    if (useMqtt) {
      const mqtt = new MqttDriver({
        ...this.config.mqtt,
        logger: this.logger.child('mqtt'),
      });
      this.devices.registerDriver(mqtt);
      this.mqtt = mqtt;
    }

    await this.devices.startAll();

    // 已保存的网关优先重连；配置里的 lanGateways 作为“演示必需设备”补齐。
    const savedGateways = Array.isArray(saved?.gateways) ? saved.gateways : null;
    if (savedGateways) {
      for (const g of savedGateways) {
        try {
          const type = g.type || g.driver || 'lan';
          const restored = await this.gateways.add({
            type,
            endpoint: g.endpoint,
            name: g.name,
            config: g.config ?? {},
          });
          if (Array.isArray(g.selectedDeviceIds)) {
            const selection = await this.gateways.selectDevices(restored.id, g.selectedDeviceIds);
            for (const deviceId of selection.removedDeviceIds) this.permissions.forgetDevice(deviceId);
          }
        } catch (err) {
          this.logger.warn(`restore gateway failed ${g.type ?? 'lan'} ${g.endpoint}: ${err.message}`);
        }
      }
    }
    const knownEndpoints = new Set(
      [...this.gateways.gateways.values()].map((g) => g.endpoint.replace(/\/$/, '')),
    );
    for (const endpoint of this.config.lanGateways ?? []) {
      const normalized = endpoint.replace(/\/$/, '');
      if (knownEndpoints.has(normalized)) continue;
      try {
        await this.gateways.add({ endpoint });
        knownEndpoints.add(normalized);
      } catch (err) {
        this.logger.warn(`auto add LAN gateway failed ${endpoint}: ${err.message}`);
      }
    }

    // 配置里的协议库网关（例如 --gree 127.0.0.1）作为演示设备自动补齐；
    // 已在持久化状态中恢复的同类型/同地址网关不会重复添加。
    for (const spec of Array.isArray(this.config.protocolGateways) ? this.config.protocolGateways : []) {
      const type = spec?.type ?? spec?.driver;
      if (!type) continue;
      const config = { ...(spec.config ?? {}) };
      const host = config.host ? String(config.host).toLowerCase() : '';
      const already = [...this.gateways.gateways.values()].some((g) => {
        if (g.type !== type) return false;
        if (host && String(g.config?.host ?? '').toLowerCase() === host) return true;
        if (spec.endpoint && g.endpoint === spec.endpoint) return true;
        return false;
      });
      if (already) continue;
      try {
        await this.gateways.add({
          type,
          config,
          name: spec.name,
          expectedKind: spec.expectedKind ?? null,
        });
      } catch (err) {
        this.logger.warn(`auto add protocol gateway failed ${type}: ${err.message}`);
      }
    }

    // 恢复管理员改过的设备名称/区域（设备本身由驱动重新发现）。
    if (Array.isArray(saved?.deviceOverrides)) {
      for (const item of saved.deviceOverrides) {
        if (!item?.id || !this.registry.hasDevice(item.id)) continue;
        try {
          this.registry.updateDevice(item.id, { name: item.name, areaId: item.areaId });
        } catch (err) {
          this.logger.warn(`restore device override failed ${item.id}: ${err.message}`);
        }
      }
    }

    // 设备由驱动重新发现后，补齐 ACL 条目并落盘，避免“列表可见但控制无权限”。
    this.permissions.ensureAllDevices(this.registry.listDevices());

    if (Array.isArray(saved?.scenes)) {
      this.scenes.load(saved.scenes);
    } else if (simEnabled) {
      this.seedScenes();
    }
    if (Array.isArray(saved?.automations)) {
      this.automations.load(saved.automations);
    }
    for (const item of Array.isArray(saved?.automationMinutes) ? saved.automationMinutes : []) {
      if (Array.isArray(item) && this.automations.get(item[0]) && typeof item[1] === 'string') {
        this.automations.firedMinute.set(item[0], item[1]);
      }
    }
    this.automations.offlineQueue.load(saved?.offlineAutomationActions);
    this.automations.start();

    // 周期性扫描离线设备（FR-1.7）
    this.sweepTimer = setInterval(() => this.registry.sweep(), 15_000);
    if (typeof this.sweepTimer.unref === 'function') this.sweepTimer.unref();

    this.readRepairTimer = setInterval(() => this.readRepair(), this.config.readRepairMs);
    if (typeof this.readRepairTimer.unref === 'function') this.readRepairTimer.unref();

    this.started = true;
    if (!this.persistNow()) {
      await this.stop();
      throw new Error('网关状态写入失败');
    }
    this.monitor.startCheckpoints();
    this.logger.info(`gateway started: ${this.registry.listDevices().length} devices`);
    return this;
  }

  /** 只对超过 TTL 的设备做补偿读，不做全量周期轮询。 */
  readRepair() {
    for (const gateway of this.gateways.gateways.values()) {
      if (!gateway.driver || typeof gateway.driver.refreshState !== 'function') continue;
      for (const deviceId of gateway.deviceIds ?? []) {
        if (!this.registry.hasDevice(deviceId)) continue;
        if (this.repairing.has(deviceId)) continue;
        if (!this.registry.isDeviceStale(deviceId)) continue;
        this.repairing.add(deviceId);
        this.metrics.readRepairs += 1;
        Promise.resolve(gateway.driver.refreshState(deviceId))
          .catch((err) => this.logger.warn(`state read repair failed ${deviceId}: ${err.message}`))
          .finally(() => this.repairing.delete(deviceId));
      }
    }
  }

  async stop() {
    this.sleepTimers.stop();
    this.passes.clear();
    this.started = false;
    this.monitor.stopCheckpoints();
    // 先落盘再断开网关，避免把“运行中的设备列表”写成空配置；
    // 关闭时删除网关产生的事件不应再覆盖最后一次落盘。
    this.persistNow();
    this.shuttingDown = true;
    clearInterval(this.sweepTimer);
    if (this.readRepairTimer) clearInterval(this.readRepairTimer);
    this.readRepairTimer = null;
    await this.automations.stop();
    this.persistNow();
    this.lighting.stop();
    this.climate.stop();
    this.access.stop();
    for (const gateway of [...this.gateways.gateways.values()]) {
      try {
        await this.gateways.remove(gateway.id);
      } catch (err) {
        this.logger.warn(`remove gateway ${gateway.id} failed: ${err.message}`);
      }
    }
    await this.devices.stopAll();
  }

  /** 供 API 使用的聚合快照 */
  snapshot() {
    return this.registry.snapshot();
  }

  /** 网关本地持久化数据（客户端不落盘业务数据）。 */
  persistData() {
    return {
      version: 1,
      savedAt: this.now(),
      homeHistory: this.monitor.toJSON(),
      users: this.users.toJSON(),
      acl: this.permissions.toJSON(),
      gateways: this.gateways.toJSON(),
      automations: this.automations.toJSON(),
      automationMinutes: [...this.automations.firedMinute],
      lightingMotionEnabled: this.lighting.config.motionEnabled,
      offlineAutomationActions: this.automations.offlineQueue.toJSON(),
      scenes: this.scenes.toJSON(),
      deviceOverrides: this.registry.listDevices().map((d) => ({
        id: d.id,
        name: d.name,
        areaId: d.areaId,
      })),
      removedDevices: [...this.removedDevices],
    };
  }

  schedulePersist() {
    if (this.shuttingDown) return;
    this.persistence?.schedule(() => this.persistData());
  }

  persistNow() {
    const saved = this.persistence?.flush(() => this.persistData()) ?? true;
    if (saved) this.monitor.dirty = false;
    return saved;
  }

  markDeviceRemoved(deviceId) {
    this.removedDevices.add(deviceId);
    this.schedulePersist();
  }

  clearDeviceRemoved(deviceIds) {
    for (const id of deviceIds ?? []) this.removedDevices.delete(id);
    this.schedulePersist();
  }

  /** 审计留痕（FR-7.6）：只追加 */
  recordAudit({ userId, action, target = null, result = 'success', code, value }) {
    const entry = { id: randomId('aud_'), userId, action, target, result, at: this.now() };
    if (code) entry.code = code;
    if (typeof value === 'boolean' || Number.isFinite(value) ||
        (typeof value === 'string' && value.length <= 40)) entry.value = value;
    this.audit.push(entry);
    this.appendAudit('audit', entry);
    this.bus.emit('audit', entry);
    return entry;
  }

  appendAudit(kind, entry) {
    if (this.auditStorageError) return;
    try {
      this.auditJournal?.append(kind, entry);
    } catch (err) {
      this.auditStorageError = true;
      this.logger.error(`audit storage unavailable: ${err.message}`);
    }
  }
}
