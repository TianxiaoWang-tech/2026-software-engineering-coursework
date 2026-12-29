/**
 * tests/simulator.test.mjs
 * 局域网模拟器：manifest、状态、控制、设备模式。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { createSimulatorServer } from '../simulator/server.mjs';
import { SimulatorEngine } from '../simulator/engine.mjs';

async function withServer(opts, fn) {
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, ...opts });
  const info = await sim.listen();
  const base = `http://127.0.0.1:${info.port}`;
  try {
    await fn({ sim, base, info });
  } finally {
    await sim.close();
  }
}

async function getJson(url) {
  const res = await fetch(url);
  assert.equal(res.ok, true, `${url} -> ${res.status}`);
  return res.json();
}

async function postJson(url, body) {
  const res = await fetch(url, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(body),
  });
  return { status: res.status, body: await res.json() };
}

test('simulator: 网关模式 manifest 包含四类设备与动态能力', async () => {
  await withServer({ mode: 'gateway' }, async ({ base }) => {
    const manifest = await getJson(`${base}/api/manifest`);
    assert.equal(manifest.kind, 'gateway');
    assert.equal(manifest.devices.length, 4);
    const categories = manifest.devices.map((d) => d.category).sort();
    assert.deepEqual(categories, ['ac', 'light', 'lock', 'sensor']);

    const light = manifest.devices.find((d) => d.category === 'light');
    assert.ok(light.capabilities.some((c) => c.kind === 'brightness' && c.role === 'control'));
    assert.ok(light.capabilities.some((c) => c.kind === 'power_on_state' && c.role === 'setting'));

    const sensor = manifest.devices.find((d) => d.category === 'sensor');
    assert.ok(sensor.capabilities.some((c) => c.kind === 'temperature' && c.role === 'info'));
  });
});

test('simulator: 控制灯亮度并回传派生状态', async () => {
  await withServer({ mode: 'gateway' }, async ({ base }) => {
    const result = await postJson(`${base}/api/control`, {
      deviceId: 'sim-light-1',
      capability: 'brightness',
      value: 42,
    });
    assert.equal(result.status, 200);
    assert.equal(result.body.ok, true);
    assert.equal(result.body.value, 42);
    assert.equal(result.body.state.brightness, 42);
    assert.equal(result.body.state.switch, true);

    const device = await getJson(`${base}/api/devices/sim-light-1`);
    assert.equal(device.state.brightness, 42);
    assert.equal(device.state.switch, true);
  });
});

test('simulator: 设置项与范围校验', async () => {
  await withServer({ mode: 'gateway' }, async ({ base }) => {
    const setting = await postJson(`${base}/api/control`, {
      deviceId: 'sim-sensor-1',
      capability: 'report_interval',
      value: 30,
    });
    assert.equal(setting.status, 200);
    assert.equal(setting.body.state.report_interval, 30);

    const bad = await postJson(`${base}/api/control`, {
      deviceId: 'sim-light-1',
      capability: 'brightness',
      value: 999,
    });
    assert.equal(bad.status, 400);
    assert.match(bad.body.error, /不能大于 100/);

    const readonly = await postJson(`${base}/api/control`, {
      deviceId: 'sim-sensor-1',
      capability: 'temperature',
      value: 30,
    });
    assert.equal(readonly.status, 400);
    assert.match(readonly.body.error, /只读/);
  });
});

test('simulator: 空调 current_temp 与温湿度传感器共享同一房间环境', () => {
  let now = 1000;
  const engine = new SimulatorEngine({ gateway: true, now: () => now });
  try {
    engine.set('sim-ac-1', 'switch', true);
    engine.set('sim-ac-1', 'target_temp', 30);
    now += 6000;
    engine.tick();
    const ac = engine.getDevice('sim-ac-1');
    const sensor = engine.getDevice('sim-sensor-1');
    assert.equal(ac.state.current_temp, sensor.state.temperature);
  } finally {
    engine.stop();
  }
});

test('simulator: 单设备模式 manifest 只有一台设备', async () => {
  await withServer({ mode: 'device', deviceType: 'ac' }, async ({ base }) => {
    const manifest = await getJson(`${base}/api/manifest`);
    assert.equal(manifest.kind, 'device');
    assert.equal(manifest.devices.length, 1);
    assert.equal(manifest.devices[0].category, 'ac');
    assert.equal(manifest.devices[0].id, 'sim-ac-1');
  });
});
