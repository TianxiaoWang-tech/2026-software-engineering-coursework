/**
 * tests/lan-gateway.test.mjs
 * 中心网关通过 LanDriver 接入模拟器，并完成设备控制/移除。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createSimulatorServer } from '../simulator/server.mjs';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { LanDriver } from '../gateway/drivers/lan/driver.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const silent = createLogger({ level: 'silent' });
const delay = (ms) => new Promise((r) => setTimeout(r, ms));

test('lan: 添加模拟网关、导入设备、控制与移除', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });

  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;

    const added = await api.call({
      method: 'gateway.add',
      token,
      params: { endpoint: `http://127.0.0.1:${info.port}`, name: '测试模拟网关' },
    });
    assert.equal(added.ok, true);
    assert.equal(added.data.gateway.deviceCount, 4);
    assert.ok(added.data.gateway.deviceIds.includes('sim-light-1'));

    const list = await api.call({ method: 'device.list', token });
    const light = list.data.devices.find((d) => d.id === 'sim-light-1');
    assert.ok(light);
    assert.equal(list.data.states['sim-light-1'].brightness, 80);

    const profile = await api.call({ method: 'climate.profile', token, params: { deviceId: 'sim-ac-1' } });
    assert.ok(profile.data.modes.includes('cool'));
    assert.equal(profile.data.minTemp, 16);
    assert.equal(profile.data.maxTemp, 30);

    const ctrl = await api.call({
      method: 'control.set',
      token,
      params: { deviceId: 'sim-light-1', capability: 'brightness', value: 33 },
    });
    assert.equal(ctrl.ok, true);
    await delay(80);
    assert.equal(app.registry.getState('sim-light-1').brightness, 33);

    const gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 1);

    const options = await api.call({
      method: 'gateway.devices',
      token,
      params: { gatewayId: added.data.gateway.id },
    });
    assert.equal(options.data.devices.length, 4);
    assert.equal(options.data.devices.every((d) => d.selected), true);

    const selected = await api.call({
      method: 'gateway.selectDevices',
      token,
      params: { gatewayId: added.data.gateway.id, deviceIds: ['sim-light-1'] },
    });
    assert.equal(selected.data.gateway.deviceCount, 1);
    assert.deepEqual(selected.data.gateway.selectedDeviceIds, ['sim-light-1']);
    assert.equal(app.registry.hasDevice('sim-ac-1'), false);
    assert.equal(app.registry.hasDevice('sim-light-1'), true);

    app.registry.staleMs = -1;
    const repairsBefore = app.metrics.readRepairs;
    app.readRepair();
    await delay(120);
    assert.ok(app.metrics.readRepairs > repairsBefore);

    const removed = await api.call({ method: 'gateway.remove', token, params: { gatewayId: added.data.gateway.id } });
    assert.equal(removed.ok, true);
    assert.equal(app.registry.hasDevice('sim-light-1'), false);
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 删除最后一台设备会自动移除网关，重新添加可恢复', async () => {
  const sim = createSimulatorServer({
    host: '127.0.0.1',
    port: 0,
    mode: 'device',
    deviceType: 'light',
    deviceId: 'sim-standalone-light-1',
    name: '独立书房灯',
  });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent, config: { simDriver: false } });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    const endpoint = `http://127.0.0.1:${info.port}`;
    await api.call({ method: 'gateway.add', token, params: { endpoint, expectedKind: 'device', name: '独立书房灯' } });
    assert.equal(app.registry.listDevices().length, 1);

    await api.call({ method: 'device.remove', token, params: { deviceId: 'sim-standalone-light-1' } });
    assert.equal(app.registry.listDevices().length, 0);
    let gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 0);

    await api.call({ method: 'gateway.add', token, params: { endpoint, expectedKind: 'device', name: '独立书房灯' } });
    gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 1);
    assert.equal(app.registry.listDevices().length, 1);
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 删除网关会删除其全部设备', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent, config: { simDriver: false } });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    const added = await api.call({ method: 'gateway.add', token, params: { endpoint: `http://127.0.0.1:${info.port}` } });
    assert.equal(app.registry.listDevices().length, 4);
    await api.call({ method: 'gateway.remove', token, params: { gatewayId: added.data.gateway.id } });
    assert.equal(app.registry.listDevices().length, 0);
    assert.equal((await api.call({ method: 'gateway.list', token })).data.gateways.length, 0);
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 多设备网关只有在最后一台设备删除后才自动移除', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent, config: { simDriver: false } });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    await api.call({ method: 'gateway.add', token, params: { endpoint: `http://127.0.0.1:${info.port}` } });
    await api.call({ method: 'device.remove', token, params: { deviceId: 'sim-light-1' } });
    let gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 1);
    assert.equal(gateways.data.gateways[0].deviceCount, 3);

    for (const id of ['sim-ac-1', 'sim-sensor-1', 'sim-lock-1']) {
      await api.call({ method: 'device.remove', token, params: { deviceId: id } });
    }
    gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 0);
    assert.equal(app.registry.listDevices().length, 0);
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 设备模式只导入单设备，网关/设备类型会校验', async () => {
  const sim = createSimulatorServer({
    host: '127.0.0.1',
    port: 0,
    mode: 'device',
    deviceType: 'light',
    deviceId: 'sim-standalone-light-1',
    name: '独立书房灯',
  });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent, config: { simDriver: false } });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    const endpoint = `http://127.0.0.1:${info.port}`;
    await assert.rejects(
      () => api.call({ method: 'gateway.add', token, params: { endpoint, expectedKind: 'gateway' } }),
      (e) => e.code === 'BAD_PARAMS' && /类型不匹配/.test(e.message),
    );
    await api.call({ method: 'gateway.add', token, params: { endpoint, expectedKind: 'device', name: '独立书房灯' } });
    const list = await api.call({ method: 'device.list', token });
    assert.equal(list.data.devices.length, 1);
    assert.equal(list.data.devices[0].id, 'sim-standalone-light-1');
    assert.equal(list.data.devices[0].name, '独立书房灯');
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 删除设备后重新添加同一网关可恢复全部设备', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    const endpoint = `http://127.0.0.1:${info.port}`;
    await api.call({ method: 'gateway.add', token, params: { endpoint } });
    assert.equal(app.registry.listDevices().filter((d) => d.driver.startsWith('lan:')).length, 4);

    await api.call({ method: 'device.remove', token, params: { deviceId: 'sim-lock-1' } });
    assert.equal(app.registry.listDevices().filter((d) => d.driver.startsWith('lan:')).length, 3);

    // 重新添加同一网关 = 刷新并恢复已删除设备
    await api.call({ method: 'gateway.add', token, params: { endpoint } });
    assert.equal(app.registry.listDevices().filter((d) => d.driver.startsWith('lan:')).length, 4);
    assert.ok(app.registry.hasDevice('sim-lock-1'));
    const gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 1);
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 重复添加同一套设备会合并到已有网关，不产生第二个网关', async () => {
  const sim1 = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info1 = await sim1.listen();
  const sim2 = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info2 = await sim2.listen();
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    await api.call({ method: 'gateway.add', token, params: { endpoint: `http://127.0.0.1:${info1.port}` } });
    const second = await api.call({ method: 'gateway.add', token, params: { endpoint: `http://127.0.0.1:${info2.port}` } });
    assert.equal(second.ok, true);
    const gateways = await api.call({ method: 'gateway.list', token });
    assert.equal(gateways.data.gateways.length, 1);
    assert.equal(app.registry.listDevices().filter((d) => d.driver.startsWith('lan:')).length, 4);
  } finally {
    await app.stop();
    await sim1.close();
    await sim2.close();
  }
});

test('lan: 心跳不会把已上报离线的设备重新拉回在线', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const driver = new LanDriver({
    endpoint: `http://127.0.0.1:${info.port}`,
    logger: silent,
    heartbeatMs: 40,
  });
  const online = [];
  const ctx = {
    emitState: () => {},
    emitAvailability: (deviceId, isOnline) => online.push({ deviceId, isOnline }),
  };
  try {
    await driver.start(ctx);
    const descriptors = await driver.discover();
    const light = descriptors.find((d) => d.category === 'light');
    await driver.attach({ id: light.id });
    await fetch(`http://127.0.0.1:${info.port}/api/availability`, {
      method: 'POST',
      headers: { 'content-type': 'application/json' },
      body: JSON.stringify({ deviceId: light.id, online: false }),
    });
    await delay(100);
    online.length = 0;
    await delay(120);
    assert.equal(online.some((e) => e.deviceId === light.id && e.isOnline === true), false);
  } finally {
    await driver.stop();
    await sim.close();
  }
});

test('lan: SSE 心跳保持无状态变化设备在线', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const driver = new LanDriver({
    endpoint: `http://127.0.0.1:${info.port}`,
    logger: silent,
    heartbeatMs: 40,
  });
  const online = [];
  const ctx = {
    emitState: () => {},
    emitAvailability: (deviceId, isOnline) => online.push({ deviceId, isOnline }),
  };
  try {
    await driver.start(ctx);
    const descriptors = await driver.discover();
    const light = descriptors.find((d) => d.category === 'light');
    await driver.attach({ id: light.id });
    online.length = 0;
    await delay(120);
    assert.ok(online.some((e) => e.deviceId === light.id && e.isOnline === true));
  } finally {
    await driver.stop();
    await sim.close();
  }
});

test('lan: --no-sim 模式只保留局域网模拟器设备', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const app = new GatewayApp({
    logger: silent,
    config: { simDriver: false, lanGateways: [`http://127.0.0.1:${info.port}`] },
  });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const list = await api.call({ method: 'device.list', token: login.data.token });
    assert.equal(list.data.devices.length, 4);
    assert.ok(list.data.devices.every((d) => d.id.startsWith('sim-') && d.id.endsWith('-1')));
    assert.equal(list.data.gateways.length, 1);
  } finally {
    await app.stop();
    await sim.close();
  }
});

test('lan: 普通成员不能添加网关', async () => {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'member', password: 'member12345' } });
    await assert.rejects(
      () => api.call({ method: 'gateway.add', token: login.data.token, params: { endpoint: `http://127.0.0.1:${info.port}` } }),
      (e) => e.code === 'FORBIDDEN',
    );
  } finally {
    await app.stop();
    await sim.close();
  }
});
