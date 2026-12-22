/**
 * tests/e2e-mqtt.test.mjs
 * 全链路测试：内置 Broker + 设备仿真器 + 网关（MQTT 驱动）。
 * 验证 FR-1.1（发现）/ FR-1.7（离线）/ FR-3.4（回执）在真实 TCP 上成立。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, rmdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

import { MqttBroker } from '../gateway/drivers/mqtt/broker.mjs';
import { GatewayApp } from '../gateway/app.mjs';
import { DeviceSimulator, demoDevices } from '../simulators/devices.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const silent = createLogger({ level: 'silent' });
const delay = (ms) => new Promise((r) => setTimeout(r, ms));

async function waitFor(fn, { timeoutMs = 3000, stepMs = 50 } = {}) {
  const start = Date.now();
  for (;;) {
    if (await fn()) return true;
    if (Date.now() - start > timeoutMs) return false;
    await delay(stepMs);
  }
}

test('e2e: 设备经 MQTT 自动发现并被网关接管（FR-1.1）', async () => {
  const broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const sim = new DeviceSimulator({ port, devices: demoDevices() });
  let app = null;
  try {
    await sim.start();

    app = new GatewayApp({
      logger: silent,
      config: { mqtt: { enabled: true, host: '127.0.0.1', port } },
    });
    await app.start({ withMqtt: true });

    const discovered = await waitFor(() => app.registry.hasDevice('mqtt-light-1') && app.registry.hasDevice('mqtt-ac-1'));
    assert.equal(discovered, true, 'MQTT 设备应被自动发现并接入');

    const device = app.registry.getDevice('mqtt-light-1');
    assert.equal(device.name, '书房台灯');
    assert.equal(device.protocol, 'mqtt');
    assert.ok(device.capabilities.some((c) => c.kind === 'brightness'));
  } finally {
    await app?.stop();
    await sim.stop();
    await broker.close();
  }
});

test('e2e: 通过 MQTT 控制设备并收到回执（FR-3.4）', async () => {
  const broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const sim = new DeviceSimulator({ port, devices: demoDevices() });
  let app = null;
  try {
    await sim.start();
    app = new GatewayApp({ logger: silent, config: { mqtt: { enabled: true, host: '127.0.0.1', port } } });
    await app.start({ withMqtt: true });
    await waitFor(() => app.registry.hasDevice('mqtt-light-1'));

    const result = await app.control.control({ deviceId: 'mqtt-light-1', capability: 'switch', value: true });
    assert.equal(result.ok, true);

    const reflected = await waitFor(() => app.registry.getState('mqtt-light-1').switch === true);
    assert.equal(reflected, true, '设备状态应回流到注册表');
    assert.equal(sim.stateOf('mqtt-light-1').switch, true, '仿真设备应真的收到指令');
  } finally {
    await app?.stop();
    await sim.stop();
    await broker.close();
  }
});

test('e2e: 网关重启后从 Broker 读回仍在线的灯态', async () => {
  const broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const sim = new DeviceSimulator({ port, devices: demoDevices() });
  const config = { mqtt: { enabled: true, host: '127.0.0.1', port }, simDriver: false };
  let app = new GatewayApp({ logger: silent, config });
  try {
    await sim.start();
    await app.start();
    const deviceId = 'mqtt-light-1';
    assert.ok(await waitFor(() => app.registry.hasDevice(deviceId)));
    assert.equal((await app.control.control({ deviceId, capability: 'switch', value: true })).ok, true);
    assert.ok(await waitFor(() => app.registry.getState(deviceId).switch === true));
    await app.stop();

    app = new GatewayApp({ logger: silent, config });
    await app.start();
    assert.ok(await waitFor(() => app.registry.hasDevice(deviceId) && app.registry.getState(deviceId).switch === true));
  } finally {
    await app.stop();
    await sim.stop();
    await broker.close();
  }
});

test('e2e: 设备掉线后网关在超时内标记离线（FR-1.7）', async () => {
  const broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const sim = new DeviceSimulator({ port, devices: demoDevices() });
  let app = null;
  try {
    await sim.start();
    app = new GatewayApp({ logger: silent, config: { mqtt: { enabled: true, host: '127.0.0.1', port } } });
    await app.start({ withMqtt: true });
    await waitFor(() => app.registry.hasDevice('mqtt-light-1'));
    assert.equal(app.registry.getDevice('mqtt-light-1').online, true);

    sim.dropDevice('mqtt-light-1');
    const offline = await waitFor(() => app.registry.getDevice('mqtt-light-1').online === false, { timeoutMs: 2000 });
    assert.equal(offline, true, 'LWT 应使设备在 90s 内变离线（此处立即）');
  } finally {
    await app?.stop();
    await sim.stop();
    await broker.close();
  }
});

test('e2e: Broker 重启后网关和模拟器重连并恢复灯态，忽略保留的旧指令', async () => {
  let broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const deviceId = 'mqtt-light-1';
  const sim = new DeviceSimulator({ port, devices: demoDevices().filter((device) => device.id === deviceId) });
  const config = { mqtt: { enabled: true, host: '127.0.0.1', port }, simDriver: false };
  const app = new GatewayApp({ logger: silent, config });
  const setSwitch = (value) => app.control.control({ deviceId, capability: 'switch', value });
  try {
    await sim.start();
    await app.start();
    assert.equal((await setSwitch(true)).ok, true);
    assert.ok(await waitFor(() => app.registry.getState(deviceId).switch === true));
    await broker.close();
    assert.ok(await waitFor(() => app.registry.getDevice(deviceId).online === false));
    assert.equal((await setSwitch(false)).reason, 'offline');
    broker = new MqttBroker({ port });
    broker.retained.set(`home/${deviceId}/set`, {
      qos: 1,
      payload: Buffer.from(JSON.stringify({ msg_id: 'old-command', capability: 'switch', value: false })),
    });
    await broker.listen();
    assert.ok(await waitFor(() => app.registry.getDevice(deviceId).online));
    assert.equal(app.registry.getState(deviceId).switch, true);
    assert.equal(sim.stateOf(deviceId).switch, true);
    assert.equal((await setSwitch(false)).ok, true);
    assert.ok(await waitFor(() => app.registry.getState(deviceId).switch === false));
  } finally {
    await app.stop();
    await sim.stop();
    await broker.close();
  }
});

test('e2e: Broker 停机期间的定时亮灯在恢复后自动补发', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'a9-mqtt-recovery-'));
  let broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const deviceId = 'mqtt-light-1';
  const sim = new DeviceSimulator({ port, devices: demoDevices().filter(device => device.id === deviceId) });
  let at = new Date(2026, 11, 2, 18, 59).getTime();
  const config = {
    mqtt: { enabled: true, host: '127.0.0.1', port },
    persistenceFile: join(dir, 'state.json'),
    keystore: { file: join(dir, 'keys.json'), passphrase: 'test-passphrase' },
  };
  let app = new GatewayApp({ logger: silent, config, now: () => at });
  try {
    await sim.start();
    await app.start();
    app.automations.save({
      id: 'broker-recovery-light',
      name: '测试定时亮灯',
      trigger: { kind: 'time', at: '19:00' },
      actions: [{ deviceId, capability: 'switch', value: true }],
    });
    await broker.close();
    assert.ok(await waitFor(() => app.registry.getDevice(deviceId).online === false));
    at += 60_000;
    await app.automations.tick();
    assert.equal(sim.stateOf(deviceId).switch, false);
    assert.equal(app.automations.offlineQueue.toJSON().length, 1);
    await app.stop();
    app = new GatewayApp({ logger: silent, config, now: () => at });
    await app.start();
    assert.equal((await app.control.control({ deviceId: 'sim-light-living', capability: 'switch', value: true })).ok, true);
    assert.equal(app.automations.offlineQueue.toJSON().length, 1);
    at += 60_000;
    broker = new MqttBroker({ port });
    await broker.listen();
    assert.ok(await waitFor(() => app.registry.getState(deviceId).switch === true, { timeoutMs: 5000 }));
    assert.equal(sim.stateOf(deviceId).switch, true);
    assert.equal(app.audit.filter(item => item.action === 'automation.retry' && item.result === 'success').length, 1);
  } finally {
    await app.stop();
    await sim.stop();
    await broker.close();
    await Promise.all([config.keystore.file, config.persistenceFile].map(file => rm(file, { force: true })));
    await rm(config.persistenceFile + '.audit', { recursive: true, force: true });
    await rmdir(dir);
  }
});

test('e2e: 指令下发到不支持的设备能力被拒绝', async () => {
  const broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const sim = new DeviceSimulator({ port, devices: demoDevices() });
  let app = null;
  try {
    await sim.start();
    app = new GatewayApp({ logger: silent, config: { mqtt: { enabled: true, host: '127.0.0.1', port } } });
    await app.start({ withMqtt: true });
    await waitFor(() => app.registry.hasDevice('mqtt-sensor-1'));

    const r = await app.control.control({ deviceId: 'mqtt-sensor-1', capability: 'switch', value: true });
    assert.equal(r.ok, false);
    assert.equal(r.reason, 'unsupported');
  } finally {
    await app?.stop();
    await sim.stop();
    await broker.close();
  }
});
