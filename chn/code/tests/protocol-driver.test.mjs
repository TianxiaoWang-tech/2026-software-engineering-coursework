/**
 * tests/protocol-driver.test.mjs
 * 协议库 Driver 链路：Node 中心网关 -> Python protocol-host（NDJSON RPC）
 * -> canonical DeviceDescriptor/State -> Registry/ACL/App API。
 *
 * 使用内置 mock 适配器，不依赖真实空调或额外 Python 包。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLogger } from '../gateway/core/log.mjs';
import { resolvePython } from '../gateway/drivers/protocol/driver.mjs';

const silent = createLogger({ level: 'silent' });
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));

function hasPython() {
  try {
    const probe = spawnSync(resolvePython(), ['-c', 'import sys; sys.exit(0)'], {
      stdio: 'ignore',
      timeout: 5000,
      windowsHide: true,
    });
    return probe.status === 0;
  } catch {
    return false;
  }
}

const PYTHON = hasPython();

function pythonHas(module) {
  if (!PYTHON) return false;
  try {
    const probe = spawnSync(resolvePython(), ['-c', `import ${module}`], {
      stdio: 'ignore',
      timeout: 5000,
      windowsHide: true,
    });
    return probe.status === 0;
  } catch {
    return false;
  }
}

const HAS_GREECLIMATE = pythonHas('greeclimate');

async function login(api, name, password) {
  const res = await api.call({ method: 'auth.login', params: { name, password } });
  return res.data.token;
}

test('protocol: 驱动目录、mock 协议设备控制、ACL、补偿读与移除', { skip: !PYTHON }, async () => {
  const app = new GatewayApp({ logger: silent, config: { simDriver: false } });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const admin = await login(api, 'admin', 'admin12345');

    const drivers = await api.call({ method: 'gateway.drivers', token: admin });
    const gree = drivers.data.drivers.find((d) => d.id === 'gree');
    assert.ok(gree, '应列出格力协议库驱动');
    assert.equal(gree.library, 'greeclimate==4.3.6');
    assert.equal(gree.source, 'python');
    assert.ok(drivers.data.drivers.some((d) => d.id === 'lan'));

    const member = await login(api, 'member', 'member12345');
    await assert.rejects(
      () => api.call({ method: 'gateway.drivers', token: member }),
      (e) => e.code === 'FORBIDDEN',
    );

    await assert.rejects(
      () => api.call({ method: 'gateway.add', token: admin, params: { type: 'no-such-driver' } }),
      (e) => e.code === 'BAD_PARAMS' && /未知驱动类型/.test(e.message),
    );
    assert.equal(app.gateways.gateways.size, 0);

    const added = await api.call({
      method: 'gateway.add',
      token: admin,
      params: {
        type: 'mock',
        name: '协议测试网关',
        config: { pollIntervalSec: 0.2 },
      },
    });
    const gatewayId = added.data.gateway.id;
    assert.equal(added.data.gateway.type, 'mock');
    assert.equal(added.data.gateway.protocol, 'lan');
    assert.equal(added.data.gateway.deviceCount, 1);
    assert.deepEqual(added.data.gateway.deviceIds, ['mock:ac-1']);

    const list = await api.call({ method: 'device.list', token: admin });
    const ac = list.data.devices.find((d) => d.id === 'mock:ac-1');
    assert.ok(ac);
    assert.equal(ac.category, 'ac');
    assert.equal(ac.brand, 'MockAir');
    assert.equal(ac.vendorRef.protocolDriver, 'mock');
    assert.equal(ac.capabilities.some((c) => c.kind === 'target_temp'), true);
    assert.equal(list.data.states['mock:ac-1'].target_temp, 25);
    assert.equal(list.data.states['mock:ac-1'].temperature, 26.5);

    const profile = await api.call({
      method: 'climate.profile',
      token: admin,
      params: { deviceId: 'mock:ac-1' },
    });
    assert.ok(profile.data.modes.includes('auto'));
    assert.ok(profile.data.fanSpeeds.includes('medium_high'));
    assert.equal(profile.data.minTemp, 16);
    assert.equal(profile.data.maxTemp, 30);
    assert.equal(profile.data.swing, true);

    await api.call({
      method: 'control.set',
      token: admin,
      params: { deviceId: 'mock:ac-1', capability: 'target_temp', value: 23 },
    });
    await api.call({
      method: 'control.set',
      token: admin,
      params: { deviceId: 'mock:ac-1', capability: 'hvac_mode', value: 'heat' },
    });
    await api.call({
      method: 'control.set',
      token: admin,
      params: { deviceId: 'mock:ac-1', capability: 'fan_speed', value: 'medium_high' },
    });
    await api.call({
      method: 'control.set',
      token: admin,
      params: { deviceId: 'mock:ac-1', capability: 'swing', value: true },
    });
    await api.call({
      method: 'control.set',
      token: admin,
      params: { deviceId: 'mock:ac-1', capability: 'eco_mode', value: true },
    });
    await delay(40);
    let state = app.registry.getState('mock:ac-1');
    assert.equal(state.target_temp, 23);
    assert.equal(state.hvac_mode, 'heat');
    assert.equal(state.fan_speed, 'medium_high');
    assert.equal(state.swing, true);
    assert.equal(state.eco_mode, true);

    // 普通用户默认可见；管理员仅开放 switch 后，其他控制必须在 API 层被拒。
    const acl = await api.call({
      method: 'device.acl.set',
      token: admin,
      params: { deviceId: 'mock:ac-1', visibleToMembers: true, memberControls: ['switch'] },
    });
    assert.deepEqual(acl.data.acl.memberControls, ['switch']);
    await assert.rejects(
      () => api.call({
        method: 'control.set',
        token: member,
        params: { deviceId: 'mock:ac-1', capability: 'target_temp', value: 22 },
      }),
      (e) => e.code === 'FORBIDDEN',
    );
    await api.call({
      method: 'control.set',
      token: member,
      params: { deviceId: 'mock:ac-1', capability: 'switch', value: true },
    });
    await delay(40);
    assert.equal(app.registry.getState('mock:ac-1').switch, true);

    // TTL 补偿读经过同一协议驱动，仍然只刷新指定设备状态。
    app.registry.staleMs = -1;
    const repairsBefore = app.metrics.readRepairs;
    app.readRepair();
    await delay(120);
    assert.ok(app.metrics.readRepairs > repairsBefore);
    assert.equal(app.registry.getState('mock:ac-1').target_temp, 23);

    const driverBeforeRemove = app.gateways.get(gatewayId).driver;
    await api.call({ method: 'gateway.remove', token: admin, params: { gatewayId } });
    await delay(80);
    assert.equal(app.registry.hasDevice('mock:ac-1'), false);
    assert.equal(app.gateways.gateways.size, 0);
    assert.equal(driverBeforeRemove.proc, null);
  } finally {
    await app.stop();
  }
});

test('protocol: 配置 protocolGateways 时启动自动接入协议网关', { skip: !PYTHON }, async () => {
  const app = new GatewayApp({
    logger: silent,
    config: {
      simDriver: false,
      protocolGateways: [
        { type: 'mock', name: '自动协议网关', config: { pollIntervalSec: 1 } },
      ],
    },
  });
  await app.start({ withMqtt: false });
  try {
    const gateways = app.gateways.list();
    assert.equal(gateways.length, 1);
    assert.equal(gateways[0].type, 'mock');
    assert.equal(gateways[0].name, '自动协议网关');
    assert.equal(gateways[0].deviceCount, 1);
    assert.ok(app.registry.hasDevice('mock:ac-1'));
  } finally {
    await app.stop();
  }
});

test('protocol: 缺少协议库时提示明确且不残留驱动', { skip: !PYTHON || HAS_GREECLIMATE }, async () => {
  const app = new GatewayApp({ logger: silent, config: { simDriver: false } });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const admin = await login(api, 'admin', 'admin12345');
    await assert.rejects(
      () => api.call({
        method: 'gateway.add',
        token: admin,
        params: { type: 'gree', name: '缺库测试', config: { host: '127.0.0.1' } },
      }),
      (e) => /greeclimate/.test(e.message),
    );
    assert.equal(app.gateways.gateways.size, 0);
    assert.equal(app.devices.drivers.size, 0);
    assert.equal(app.registry.listDevices().length, 0);
  } finally {
    await app.stop();
  }
});

test('protocol: mock 协议网关配置重启后自动恢复', { skip: !PYTHON }, async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'smarthome-protocol-state-'));
  const stateFile = path.join(dir, 'state.json');
  const keysFile = path.join(dir, 'keys.json');
  let app1 = null;
  let app2 = null;
  try {
    const makeApp = async () => {
      const app = new GatewayApp({
        logger: silent,
        config: {
          simDriver: false,
          keystore: { file: keysFile, passphrase: 'test-pass' },
          persistenceFile: stateFile,
        },
      });
      await app.start({ withMqtt: false });
      return app;
    };

    app1 = await makeApp();
    const api1 = new ApiService({ app: app1 });
    const admin1 = await login(api1, 'admin', 'admin12345');
    const added = await api1.call({
      method: 'gateway.add',
      token: admin1,
      params: { type: 'mock', name: '重启协议网关', config: { pollIntervalSec: 0.2 } },
    });
    const gatewayId = added.data.gateway.id;
    await app1.stop();
    app1 = null;

    app2 = await makeApp();
    const api2 = new ApiService({ app: app2 });
    const admin2 = await login(api2, 'admin', 'admin12345');
    const gateways = await api2.call({ method: 'gateway.list', token: admin2 });
    assert.equal(gateways.data.gateways.length, 1);
    assert.equal(gateways.data.gateways[0].id, gatewayId);
    assert.equal(gateways.data.gateways[0].type, 'mock');
    assert.equal(gateways.data.gateways[0].config.pollIntervalSec, 0.2);
    assert.ok(app2.registry.hasDevice('mock:ac-1'));

    await api2.call({
      method: 'control.set',
      token: admin2,
      params: { deviceId: 'mock:ac-1', capability: 'target_temp', value: 22 },
    });
    await delay(40);
    assert.equal(app2.registry.getState('mock:ac-1').target_temp, 22);
  } finally {
    if (app1) await app1.stop();
    if (app2) await app2.stop();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
