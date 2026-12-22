/**
 * gateway/drivers/catalog.mjs
 * 南向驱动目录：管理员 App 按协议/品牌添加网关时，从这里读取驱动清单与配置项。
 *
 * 新增协议只需：
 *   1. 在 gateway/drivers/python/adapters/ 增加一个薄适配器；
 *   2. 在下面的 MANIFESTS 里注册配置 schema 与展示信息；
 *   3. 上层 Registry / ACL / 自动化 / App 页面无需改动。
 */

import { AppError, ErrorCode } from '../core/errors.mjs';
import { LanDriver } from './lan/driver.mjs';
import { ProtocolDriver } from './protocol/driver.mjs';

export const PROTOCOL_DRIVER_MANIFESTS = [
  {
    id: 'lan',
    label: '局域网网关 / 设备',
    description: '通过 HTTP manifest + SSE 接入局域网模拟器或自建设备网关',
    protocol: 'lan',
    kind: 'lan',
    source: 'node',
    library: null,
    configSchema: [
      {
        key: 'endpoint',
        label: '地址',
        type: 'string',
        required: true,
        default: 'http://127.0.0.1:9100',
        placeholder: 'http://127.0.0.1:9100',
      },
    ],
  },
  {
    id: 'gree',
    label: '格力空调（greeclimate）',
    description: '直接复用格力局域网协议库 greeclimate：UDP 发现/绑定、状态轮询与控制',
    protocol: 'lan',
    kind: 'protocol',
    source: 'python',
    library: 'greeclimate==4.3.6',
    configSchema: [
      {
        key: 'host',
        label: '设备 IP（可选）',
        type: 'string',
        required: false,
        default: '',
        placeholder: '留空则局域网广播发现；填写后单播扫描该 IP',
      },
      {
        key: 'pollIntervalSec',
        label: '状态轮询间隔（秒）',
        type: 'number',
        required: false,
        default: 30,
      },
      {
        key: 'discoveryTimeoutSec',
        label: '发现等待时间（秒）',
        type: 'number',
        required: false,
        default: 2,
      },
      {
        key: 'stateTimeoutSec',
        label: '状态响应超时（秒）',
        type: 'number',
        required: false,
        default: 3,
      },
      {
        key: 'bindTimeoutSec',
        label: '绑定超时（秒）',
        type: 'number',
        required: false,
        default: 10,
      },
    ],
  },
  {
    id: 'mock',
    label: '演示协议（无需硬件）',
    description: 'Python 协议进程内置虚拟空调，用于验证“协议库 Driver → 中心网关 → App”完整链路',
    protocol: 'lan',
    kind: 'protocol',
    source: 'python',
    library: null,
    configSchema: [
      {
        key: 'pollIntervalSec',
        label: '状态轮询间隔（秒）',
        type: 'number',
        required: false,
        default: 30,
      },
    ],
  },
];

export class DriverCatalog {
  constructor({
    logger = null,
    now = () => Date.now(),
    python = null,
    hostScript = null,
    manifests = PROTOCOL_DRIVER_MANIFESTS,
  } = {}) {
    this.logger = logger;
    this.now = now;
    this.python = python;
    this.hostScript = hostScript;
    /** @type {Map<string, any>} */
    this.entries = new Map();
    for (const manifest of manifests) this.register(manifest);
  }

  register(manifest) {
    if (!manifest?.id) throw new TypeError('driver manifest id is required');
    const entry = {
      kind: 'protocol',
      protocol: 'lan',
      source: 'python',
      library: null,
      configSchema: [],
      ...manifest,
    };
    this.entries.set(entry.id, entry);
    return entry;
  }

  get(id) {
    return id ? this.entries.get(id) : undefined;
  }

  list() {
    return [...this.entries.values()].map((entry) => ({
      id: entry.id,
      label: entry.label ?? entry.id,
      description: entry.description ?? '',
      protocol: entry.protocol,
      kind: entry.kind,
      source: entry.source,
      library: entry.library,
      configSchema: (entry.configSchema ?? []).map((field) => ({ ...field })),
    }));
  }

  normalizeConfig(entry, input = {}) {
    const source = input && typeof input === 'object' ? input : {};
    const out = {};
    for (const field of entry.configSchema ?? []) {
      let value = source[field.key];
      if (value === undefined || value === null || (typeof value === 'string' && value.trim() === '')) {
        value = field.default;
      }
      if (field.required && (value === undefined || value === null || value === '')) {
        throw new AppError(`缺少配置项: ${field.label ?? field.key}`, { code: ErrorCode.BAD_PARAMS });
      }
      if (value === undefined || value === null || value === '') {
        if (!field.required) out[field.key] = field.type === 'number' ? null : '';
        continue;
      }
      if (field.type === 'number') {
        const num = Number(value);
        if (!Number.isFinite(num)) {
          throw new AppError(`配置项 ${field.label ?? field.key} 必须是数字`, { code: ErrorCode.BAD_PARAMS });
        }
        out[field.key] = num;
      } else if (field.type === 'boolean') {
        out[field.key] = value === true || value === 'true' || value === 1;
      } else {
        out[field.key] = String(value).trim();
      }
    }
    return out;
  }

  create({ type, config = {}, name = null, logger = null, now = this.now } = {}) {
    const entry = this.get(type);
    if (!entry) {
      throw new AppError(`未知驱动类型: ${type}`, { code: ErrorCode.BAD_PARAMS });
    }
    const normalized = this.normalizeConfig(entry, config);
    const childLogger = logger?.child?.(entry.id) ?? logger ?? this.logger;

    if (entry.id === 'lan') {
      return new LanDriver({
        endpoint: normalized.endpoint,
        name: name || entry.label,
        logger: childLogger,
        now,
      });
    }

    const key = normalized.host || normalized.endpoint || 'default';
    const id = `${entry.id}:${String(key).toLowerCase()}`;
    const endpoint = entry.id === 'mock'
      ? 'mock://default'
      : (normalized.host ? `${entry.id}://${normalized.host}` : `${entry.id}://discover`);

    return new ProtocolDriver({
      driverId: entry.id,
      manifest: entry,
      config: normalized,
      name: name || entry.label,
      id,
      endpoint,
      logger: childLogger,
      now,
      python: this.python ?? undefined,
      hostScript: this.hostScript ?? undefined,
    });
  }
}

export function createDefaultDriverCatalog({ logger = null, now = () => Date.now(), config = {} } = {}) {
  const protocolConfig = config.protocolDrivers ?? {};
  return new DriverCatalog({
    logger,
    now,
    python: protocolConfig.python ?? config.python ?? null,
    hostScript: protocolConfig.hostScript ?? null,
  });
}
