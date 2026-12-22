import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLogger } from '../gateway/core/log.mjs';

async function start(config = {}) {
  const app = new GatewayApp({ config, logger: createLogger({ level: 'silent' }) });
  await app.start();
  const api = new ApiService({ app });
  const login = async (name) => (await api.call({
    method: 'auth.login', params: { name, password: name + '12345' },
  })).data.token;
  const call = async (method, params, token) => (await api.call({ method, params, token })).data;
  return { app, login, call };
}

const lock = 'sim-lock-front';
const lamp = 'sim-light-corridor';
const sensor = 'sim-motion-corridor';

test('V1.4 UC-001/002/005: 失败登录受限，局部离线可查，同次采样可区分历史', async (t) => {
  const { app, login, call } = await start();
  t.after(() => app.stop());
  await assert.rejects(call('auth.login', { name: 'member', password: 'incorrect' }), { code: 'UNAUTHORIZED' });
  await assert.rejects(call('device.list', {}), { code: 'UNAUTHORIZED' });
  const token = await login('member');
  const id = 'sim-sensor-living';
  for (const [temperature, humidity] of [[22, 48], [27, 56]]) {
    app.sim.setClimate(id, { temperature, humidity });
    const snapshot = await call('device.list', {}, token);
    assert.deepEqual(snapshot.environment[id], { temperature, humidity, at: snapshot.environment[id].at, current: true });
  }
  app.sim.setClimate(id, { temperature: 29 });
  assert.equal((await call('device.list', {}, token)).environment[id].temperature, 27);
  app.sim.setAvailability(id, false);
  const offline = await call('device.list', {}, token);
  assert.equal(offline.environment[id].current, false);
  assert.equal(offline.environment[id].humidity, 56);
  assert.equal(offline.devices.find(device => device.id === id).online, false);
  assert.equal(offline.devices.find(device => device.id === lamp).online, true);
  assert.equal(offline.devices.find(device => device.id === lock).online, true);
  assert.equal(offline.devices.find(device => device.category === 'ac').online, true);
});

test('V1.4 UC-005: 仿真传感器保持离线，重新上线后发布新采样', async (t) => {
  const { app, login, call } = await start();
  t.after(() => app.stop());
  const token = await login('member');
  const id = 'sim-sensor-living';
  const read = async () => {
    const snapshot = await call('device.list', {}, token);
    return { online: snapshot.devices.find(device => device.id === id).online, sample: snapshot.environment[id] };
  };

  app.sim.setClimate(id, { temperature: 22, humidity: 48 });
  app.sim.setAvailability(id, false);
  app.sim.setClimate(id, { temperature: 28, humidity: 59 });
  await delay(5100); // 覆盖一次正常的 5 秒传感器上报。
  const offline = await read();
  assert.equal(offline.online, false);
  assert.equal(offline.sample.current, false);
  assert.equal(offline.sample.temperature, 22);
  assert.equal(offline.sample.humidity, 48);

  app.sim.setAvailability(id, true);
  const recovered = await read();
  assert.equal(recovered.online, true);
  assert.equal(recovered.sample.current, true);
  assert.equal(recovered.sample.temperature, 28);
  assert.equal(recovered.sample.humidity, 59);
});

test('V1.4 UC-003: 主动上锁，设备拒绝、无权限和离线不改变锁态', async (t) => {
  const { app, login, call } = await start();
  t.after(() => app.stop());
  const admin = await login('admin');
  const member = await login('member');
  const guest = await login('guest');
  const lockState = () => app.registry.getState(lock).lock_state;
  await call('access.open', { deviceId: lock, confirm: '2468' }, member);
  assert.equal(lockState(), 'unlocked');
  await assert.rejects(call('access.lock', { deviceId: lock }, guest), { code: 'FORBIDDEN' });
  app.registry.markOnline(lock, false);
  await assert.rejects(call('access.lock', { deviceId: lock }, admin), { code: 'OFFLINE' });
  assert.equal(lockState(), 'unlocked');
  app.registry.markOnline(lock, true);
  const set = app.sim.set.bind(app.sim);
  app.sim.set = async () => { throw new Error('模拟门锁拒绝'); };
  await assert.rejects(call('access.lock', { deviceId: lock }, admin));
  assert.equal(lockState(), 'unlocked');
  app.sim.set = set;
  await call('access.lock', { deviceId: lock }, member);
  assert.equal(lockState(), 'locked');
  assert.equal(app.access.lockTimers.has(lock), false);
});

test('V1.4 UC-004: 停用联动不触发，重启保留设置，手动控制仍可用', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'a9-motion-'));
  const config = { persistenceFile: join(dir, 'state.json') };
  let stack;
  try {
    stack = await start(config);
    const admin = await stack.login('admin');
    const member = await stack.login('member');
    await assert.rejects(stack.call('lighting.motion.set', { enabled: false }, member), { code: 'FORBIDDEN' });
    await stack.call('lighting.motion.set', { enabled: false }, admin);
    stack.app.sim.triggerMotion(sensor, { lux: 20 });
    await delay(40);
    assert.equal(stack.app.registry.getState(lamp).switch, false);
    await stack.call('control.set', { deviceId: lamp, capability: 'switch', value: true }, admin);
    await delay(40);
    assert.equal(stack.app.registry.getState(lamp).switch, true);
    await stack.app.stop();
    stack = await start(config);
    const token = await stack.login('admin');
    assert.deepEqual(await stack.call('lighting.motion.get', {}, token), { enabled: false });
    await stack.call('lighting.motion.set', { enabled: true }, token);
    stack.app.sim.triggerMotion(sensor, { lux: 20 });
    await delay(40);
    assert.equal(stack.app.registry.getState(lamp).switch, true);
  } finally {
    await stack?.app.stop();
    await rm(dir, { recursive: true, force: true });
  }
});

test('V1.4 UC-006: 未适配品牌拒绝开机，保留原状态', async (t) => {
  const { app, login, call } = await start();
  t.after(() => app.stop());
  const token = await login('admin');
  const id = 'v14-unknown-ac';
  const ac = (await app.sim.discover()).find(item => item.category === 'ac');
  await call('device.add', { descriptor: { ...ac, id, brand: 'unadapted' } }, token);
  await assert.rejects(call('control.set', { deviceId: id, capability: 'switch', value: true }, token), { code: 'UNSUPPORTED' });
  assert.equal(app.registry.getState(id).switch, false);
});

test('V1.4 UC-007: 重新添加失败保留删除标记', async (t) => {
  const { app, login, call } = await start();
  t.after(() => app.stop());
  const token = await login('admin');
  const descriptor = (await app.sim.discover()).find(item => item.id === lamp);
  const member = await login('member');
  for (const [method, params] of [
    ['device.add', { descriptor: { ...descriptor, id: 'v14-denied-light' } }],
    ['device.rename', { deviceId: lamp, name: '未授权名称' }],
    ['device.remove', { deviceId: lamp }],
  ]) {
    await assert.rejects(call(method, params, member), { code: 'FORBIDDEN' });
  }
  assert.equal(app.registry.getDevice(lamp).name, descriptor.name);
  assert.equal(app.registry.hasDevice('v14-denied-light'), false);
  await call('device.remove', { deviceId: lamp }, token);
  await assert.rejects(call('device.add', { descriptor: { ...descriptor, driver: 'unavailable' } }, token));
  assert.equal(app.removedDevices.has(lamp), true);
  await call('device.add', { descriptor }, token);
  assert.equal(app.removedDevices.has(lamp), false);
  await call('device.rename', { deviceId: lamp, name: '验收灯' }, token);
  assert.equal(app.registry.getDevice(lamp).name, '验收灯');
});

test('V1.4 §3.3.2: 迁移旧状态、加密恢复和篡改拒绝', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'a9-state-v14-'));
  const file = join(dir, 'state.json');
  let stack;
  try {
    await writeFile(file, JSON.stringify({ version: 1, deviceOverrides: [{ id: lamp, name: '私有灯名' }] }));
    stack = await start({ persistenceFile: file });
    assert.equal(stack.app.registry.getDevice(lamp).name, '私有灯名');
    assert.doesNotMatch(await readFile(file, 'utf8'), /私有灯名|deviceOverrides/);
    await stack.app.stop();
    stack = await start({ persistenceFile: file });
    assert.equal(stack.app.registry.getDevice(lamp).name, '私有灯名');
    await stack.app.stop();
    stack = undefined;
    const frame = JSON.parse(await readFile(file, 'utf8'));
    frame.payload = (frame.payload[0] === 'A' ? 'B' : 'A') + frame.payload.slice(1);
    await writeFile(file, JSON.stringify(frame));
    await assert.rejects(start({ persistenceFile: file }), /状态文件/);
    assert.deepEqual(JSON.parse(await readFile(file, 'utf8')), frame);
  } finally {
    await stack?.app.stop();
    await rm(dir, { recursive: true, force: true });
  }
});
