/**
 * gateway/services/gateways.mjs
 * 管理员网关管理：按驱动类型添加、刷新、选择设备、删除。
 *
 * 一个 GatewayRecord 对应一个南向驱动实例（LAN 驱动、协议库驱动等）。
 * 网关下的设备统一进入 Registry，控制/自动化/ACL 不需要知道品牌或协议。
 */

import { AppError, ErrorCode } from '../core/errors.mjs';
import { randomId } from '../security/crypto.mjs';

export class GatewayService {
  constructor({
    registry,
    devices,
    bus,
    driverCatalog,
    logger = null,
    now = () => Date.now(),
    isRemoved = null,
    clearRemoved = null,
  }) {
    this.registry = registry;
    this.devices = devices;
    this.bus = bus;
    this.driverCatalog = driverCatalog;
    this.logger = logger;
    this.now = now;
    this.isRemoved = isRemoved ?? (() => false);
    this.clearRemoved = clearRemoved ?? (() => {});
    /** @type {Map<string, any>} */
    this.gateways = new Map();
    /** area name -> area id */
    this.areaByName = new Map();
    this.areaSort = 100;
  }

  list() {
    return [...this.gateways.values()].map((g) => this.toPublic(g));
  }

  get(gatewayId) {
    const g = this.gateways.get(gatewayId);
    if (!g) throw new AppError(`网关不存在: ${gatewayId}`, { code: ErrorCode.NOT_FOUND });
    return g;
  }

  /**
   * 添加一个南向网关/协议接入实例。
   * 兼容旧调用：{ endpoint } 默认走 lan 驱动；
   * 新调用：{ type: 'gree', config: { host: '...' }, name: '...' }。
   * @param {{ endpoint?: string, name?: string, type?: string, driver?: string,
   *           config?: object, restoreRemoved?: boolean, expectedKind?: string | null,
   *           selectedDeviceIds?: string[] | null }} input
   */
  async add({
    endpoint,
    name,
    type = null,
    driver: driverAlias = null,
    config = null,
    restoreRemoved = false,
    expectedKind = null,
    selectedDeviceIds = null,
  } = {}) {
    if (!this.driverCatalog) {
      throw new AppError('驱动目录未初始化', { code: ErrorCode.INTERNAL });
    }
    const driverType = type || driverAlias || 'lan';
    const inputConfig = { ...(config && typeof config === 'object' ? config : {}) };
    if (endpoint !== undefined && endpoint !== null && endpoint !== '') inputConfig.endpoint = endpoint;
    if (driverType === 'lan' && inputConfig.endpoint === undefined) {
      throw new AppError('endpoint is required', { code: ErrorCode.BAD_PARAMS });
    }

    const driver = this.driverCatalog.create({
      type: driverType,
      config: inputConfig,
      name,
      logger: this.logger,
      now: this.now,
    });

    // 管理员重新添加同一个网关：按“刷新”处理，并允许恢复之前删除的设备。
    const existing = [...this.gateways.values()].find((g) => g.driver.id === driver.id);
    if (existing) {
      if (!restoreRemoved) {
        throw new AppError(`该地址已接入: ${driver.endpoint}`, { code: ErrorCode.BAD_PARAMS });
      }
      if (name) existing.name = name;
      await this.refresh(existing.id, { restoreRemoved: true });
      if (Array.isArray(selectedDeviceIds)) {
        const result = await this.selectDevices(existing.id, selectedDeviceIds);
        return result.gateway;
      }
      return this.toPublic(existing);
    }

    if (this.devices.drivers.has(driver.id)) {
      throw new AppError(`该地址已接入: ${driver.endpoint}`, { code: ErrorCode.BAD_PARAMS });
    }

    this.devices.registerDriver(driver);
    const ctx = this.devices.contextFor(driver.id);
    try {
      await driver.start(ctx);
    } catch (err) {
      await driver.stop?.().catch?.(() => {});
      this.devices.unregisterDriver(driver.id);
      throw err;
    }

    let descriptors;
    try {
      descriptors = await driver.discover();
    } catch (err) {
      await driver.stop?.().catch?.(() => {});
      this.devices.unregisterDriver(driver.id);
      if (err instanceof AppError) {
        throw new AppError(`连接网关失败: ${err.message}`, { code: err.code, reason: err.reason });
      }
      throw new AppError(`连接网关失败: ${err.message}`, { code: ErrorCode.OFFLINE, reason: 'offline' });
    }

    if (expectedKind && driver.manifest?.kind && driver.manifest.kind !== expectedKind) {
      await driver.stop();
      this.devices.unregisterDriver(driver.id);
      throw new AppError(
        `类型不匹配：当前地址是 ${driver.manifest.kind} 模式，请切换添加方式`,
        { code: ErrorCode.BAD_PARAMS },
      );
    }

    const descriptorIds = new Set(descriptors.map((d) => d.id));
    const duplicate = [...this.gateways.values()].find((g) =>
      (driver.manifest?.id && g.manifestId === driver.manifest.id) ||
      g.deviceIds.some((id) => descriptorIds.has(id)),
    );
    if (duplicate) {
      await driver.stop();
      this.devices.unregisterDriver(driver.id);
      if (restoreRemoved) {
        if (name) duplicate.name = name;
        return this.refresh(duplicate.id, { restoreRemoved: true });
      }
      throw new AppError('该网关/设备已由其他网关接入，请刷新或移除旧网关', { code: ErrorCode.BAD_PARAMS });
    }
    if (descriptors.some((d) => this.registry.hasDevice(d.id) && this.registry.getDevice(d.id).driver !== driver.id)) {
      await driver.stop();
      this.devices.unregisterDriver(driver.id);
      throw new AppError('设备已被其他网关占用，不能重复接入', { code: ErrorCode.BAD_PARAMS });
    }

    const allIds = descriptors.map((d) => d.id);
    const selected = Array.isArray(selectedDeviceIds)
      ? [...new Set(selectedDeviceIds.filter((id) => allIds.includes(id)))]
      : allIds;
    if (selected.length === 0) {
      await driver.stop();
      this.devices.unregisterDriver(driver.id);
      throw new AppError('至少选择一台设备', { code: ErrorCode.BAD_PARAMS });
    }
    const selectedSet = new Set(selected);

    // 管理员主动添加网关时，允许恢复之前删除的设备。
    if (restoreRemoved) this.clearRemoved(selected);

    const gateway = {
      id: driver.id,
      manifestId: driver.manifest?.id ?? null,
      name: name || driver.manifest?.name || driver.name || driverType,
      endpoint: driver.endpoint ?? inputConfig.endpoint ?? `${driverType}://default`,
      type: driverType,
      protocol: driver.manifest?.protocol ?? driver.protocols?.[0] ?? driverType,
      kind: driver.manifest?.kind ?? null,
      config: driver.config ?? inputConfig,
      online: true,
      deviceIds: [],
      selectedDeviceIds: selected.slice(),
      createdAt: this.now(),
      driver,
    };

    for (const descriptor of descriptors) {
      if (!selectedSet.has(descriptor.id)) continue;
      try {
        const record = await this.addDescriptor(descriptor);
        if (record && !gateway.deviceIds.includes(record.id)) gateway.deviceIds.push(record.id);
      } catch (err) {
        this.logger?.warn(`gateway ${gateway.id} import device failed ${descriptor.id}: ${err.message}`);
      }
    }

    if (gateway.deviceIds.length === 0) {
      await driver.stop();
      this.devices.unregisterDriver(driver.id);
      throw new AppError('该网关的设备已全部接入，无需重复添加', { code: ErrorCode.BAD_PARAMS });
    }

    this.gateways.set(gateway.id, gateway);
    this.bus.emit('gateway_added', { gatewayId: gateway.id, endpoint: gateway.endpoint, type: gateway.type });
    this.logger?.info(`gateway added: ${gateway.id} (${gateway.deviceIds.length} devices)`);
    return this.toPublic(gateway);
  }

  async addDescriptor(descriptor) {
    if (this.isRemoved(descriptor.id)) return null;
    if (this.registry.hasDevice(descriptor.id)) {
      const existing = this.registry.getDevice(descriptor.id);
      // 同一网关刷新时复用现有设备；不同网关重复上报同一设备则跳过，
      // 避免两个网关共享 deviceId，删除其中一个时误删另一个的设备。
      return existing.driver === descriptor.driver ? existing : null;
    }
    const areaName = descriptor.vendorRef?.area ?? descriptor.area;
    const areaId = this.ensureArea(areaName);
    const withArea = areaId && !descriptor.areaId ? { ...descriptor, areaId } : descriptor;
    return this.devices.addDevice(withArea);
  }

  /**
   * 重新拉取 manifest/设备清单：新增设备接入，消失的设备移除。
   */
  async refresh(gatewayId, { restoreRemoved = false } = {}) {
    const gateway = this.get(gatewayId);
    const descriptors = await gateway.driver.refresh();
    const allIds = new Set(descriptors.map((d) => d.id));
    const selected = Array.isArray(gateway.selectedDeviceIds)
      ? gateway.selectedDeviceIds.filter((id) => allIds.has(id))
      : [...allIds];
    gateway.selectedDeviceIds = selected;
    if (restoreRemoved) this.clearRemoved(selected);
    const nextIds = new Set(selected);

    const removed = new Set();
    try {
      for (const deviceId of new Set(gateway.deviceIds)) {
        if (nextIds.has(deviceId)) continue;
        const device = this.registry.devices.get(deviceId);
        if (device && device.driver === gateway.driver.id) {
          await this.devices.removeDevice(deviceId);
        }
        removed.add(deviceId);
      }
    } finally {
      // 批量更新清单，移除中途失败时也保留已完成的进度。
      gateway.deviceIds = [...new Set(gateway.deviceIds)].filter((id) => !removed.has(id));
    }

    const attached = new Set(gateway.deviceIds);
    for (const descriptor of descriptors) {
      if (!nextIds.has(descriptor.id)) continue;
      if (this.registry.hasDevice(descriptor.id)) continue;
      try {
        const record = await this.addDescriptor(descriptor);
        if (record && !attached.has(record.id)) {
          attached.add(record.id);
          gateway.deviceIds.push(record.id);
        }
      } catch (err) {
        this.logger?.warn(`gateway ${gatewayId} refresh add failed ${descriptor.id}: ${err.message}`);
      }
    }

    // 清理重复/已不存在的 deviceId，保证网关记录只持有真实设备。
    gateway.deviceIds = [...new Set(gateway.deviceIds)]
      .filter((id) => this.registry.hasDevice(id));
    gateway.online = true;
    gateway.updatedAt = this.now();
    this.bus.emit('gateway_updated', { gatewayId });
    return this.toPublic(gateway);
  }

  /**
   * 管理员修改设备选择：选中则接入，取消则从中心网关移除。
   * 设备网关仍可能继续推送该设备，中心网关通过 selectedDeviceIds 过滤。
   */
  async selectDevices(gatewayId, deviceIds = []) {
    const gateway = this.get(gatewayId);
    const descriptors = await gateway.driver.refresh();
    const allIds = new Set(descriptors.map((d) => d.id));
    const selected = [...new Set(deviceIds.filter((id) => allIds.has(id)))];
    const selectedSet = new Set(selected);
    const removedDeviceIds = [];

    for (const deviceId of [...new Set(gateway.deviceIds)]) {
      if (selectedSet.has(deviceId)) continue;
      const device = this.registry.devices.get(deviceId);
      if (device && device.driver === gateway.driver.id) {
        await this.devices.removeDevice(deviceId);
        removedDeviceIds.push(deviceId);
      }
    }

    this.clearRemoved(selected);
    for (const descriptor of descriptors) {
      if (!selectedSet.has(descriptor.id)) continue;
      if (this.registry.hasDevice(descriptor.id)) continue;
      try {
        const record = await this.addDescriptor(descriptor);
        if (record && !gateway.deviceIds.includes(record.id)) gateway.deviceIds.push(record.id);
      } catch (err) {
        this.logger?.warn(`gateway ${gatewayId} select add failed ${descriptor.id}: ${err.message}`);
      }
    }

    gateway.selectedDeviceIds = selected;
    gateway.deviceIds = [...new Set(gateway.deviceIds)]
      .filter((id) => selectedSet.has(id) && this.registry.hasDevice(id));
    gateway.updatedAt = this.now();
    this.bus.emit('gateway_updated', { gatewayId });
    return { gateway: this.toPublic(gateway), removedDeviceIds };
  }

  /**
   * 删除网关时，必须删除它关联的所有设备。
   * 这是“网关 → 设备”的强生命周期；设备删除则走 handleDeviceRemoved 做反向同步。
   */
  async remove(gatewayId) {
    const gateway = this.get(gatewayId);
    for (const deviceId of [...new Set(gateway.deviceIds)]) {
      if (!this.registry.devices.has(deviceId)) continue;
      try {
        await this.devices.removeDevice(deviceId);
      } catch (err) {
        this.logger?.warn(`remove gateway ${gatewayId} device failed ${deviceId}: ${err.message}`);
      }
    }
    await gateway.driver.stop();
    this.devices.unregisterDriver(gateway.driver.id);
    this.gateways.delete(gatewayId);
    this.bus.emit('gateway_removed', { gatewayId });
    return { gatewayId, removed: true };
  }

  /**
   * 设备被删除后的反向同步：
   * - 从所属网关的 deviceIds 移除；
   * - 如果网关下已经没有设备，自动移除网关。
   * @returns {boolean} 是否因此移除了网关
   */
  async handleDeviceRemoved(deviceId) {
    const gateway = [...this.gateways.values()].find((g) => g.deviceIds.includes(deviceId));
    if (!gateway) return false;
    gateway.deviceIds = gateway.deviceIds.filter((id) => id !== deviceId);
    if (gateway.deviceIds.length > 0) {
      gateway.updatedAt = this.now();
      this.bus.emit('gateway_updated', { gatewayId: gateway.id, reason: 'device-removed' });
      return false;
    }
    await gateway.driver.stop();
    this.devices.unregisterDriver(gateway.driver.id);
    this.gateways.delete(gateway.id);
    this.bus.emit('gateway_removed', { gatewayId: gateway.id, reason: 'last-device-removed' });
    return true;
  }

  /** 给设备分配区域：按设备上报的 area 名称自动建区域，已存在则复用。 */
  ensureArea(name) {
    if (!name) return undefined;
    const existing = this.areaByName.get(name);
    if (existing) return existing;
    const base = `area-${name}`.replace(/\s+/g, '-');
    let id = base;
    let n = 1;
    while (this.registry.areas.has(id)) id = `${base}-${n++}`;
    this.registry.addArea({ id, name, sort: this.areaSort++ });
    this.areaByName.set(name, id);
    return id;
  }

  toPublic(gateway) {
    const devices = gateway.deviceIds
      .map((id) => this.registry.devices.get(id))
      .filter(Boolean);
    return {
      id: gateway.id,
      name: gateway.name,
      endpoint: gateway.endpoint,
      type: gateway.type,
      driver: gateway.type,
      protocol: gateway.protocol ?? gateway.type,
      kind: gateway.kind ?? null,
      config: this.publicConfig(gateway),
      online: devices.some((d) => d.online),
      deviceIds: [...gateway.deviceIds],
      selectedDeviceIds: [...(gateway.selectedDeviceIds ?? gateway.deviceIds)],
      deviceCount: devices.length,
      onlineCount: devices.filter((d) => d.online).length,
      createdAt: gateway.createdAt,
    };
  }

  publicConfig(gateway) {
    const entry = this.driverCatalog?.get?.(gateway.type);
    const config = { ...(gateway.config ?? {}) };
    for (const field of entry?.configSchema ?? []) {
      if (field.secret && config[field.key]) config[field.key] = '******';
    }
    return config;
  }

  toJSON() {
    return [...this.gateways.values()].map((g) => ({
      name: g.name,
      endpoint: g.endpoint,
      type: g.type,
      config: { ...(g.config ?? {}) },
      selectedDeviceIds: [...(g.selectedDeviceIds ?? [])],
    }));
  }

  newId(prefix = 'gw_') {
    return randomId(prefix);
  }
}
