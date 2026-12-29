import { test } from 'node:test';
import assert from 'node:assert/strict';
import { SimulatorEngine } from '../simulator/engine.mjs';
import { createDevice } from '../simulator/catalog.mjs';
import { LanDriver } from '../gateway/drivers/lan/driver.mjs';

const sensor = 'sim-sensor-1';
const ac = 'sim-ac-1';

function setup(t, devices) {
  let now = 0;
  const engine = new SimulatorEngine({ devices, now: () => now, random: () => 0.9 });
  engine.stop(); // 仅用可控时钟推进
  t.after(() => engine.stop());
  const states = [];
  engine.on('state', event => states.push(event));
  const tick = () => { now += 5000; engine.tick(); };
  return { engine, tick, states };
}

test('LAN 采样：读数未变时也按各传感器周期上报，小幅漂移可累积', t => {
  const second = createDevice('sensor');
  second.id = 'slow';
  second.initial.report_interval = 10;
  const { engine, tick, states } = setup(t, [createDevice('sensor'), second, createDevice('ac')]);
  tick();
  assert.deepEqual(states.map(s => s.deviceId), [sensor]);
  assert.equal(states[0].state.temperature, 25.6);
  assert.equal(states[0].state.humidity, 52);
  tick();
  assert.equal(states.filter(s => s.deviceId === 'slow').length, 1);
  assert.equal(engine.getDevice(sensor).state.temperature, 25.7);
  assert.equal(engine.getDevice(sensor).state.humidity, 53);
  assert.equal(engine.getDevice(ac).state.current_temp, 25.7);
});

test('LAN 采样：离线设备不报告、不接受控制，重新上线时同步当前环境', t => {
  const { engine, tick, states } = setup(t);
  engine.setOnline(sensor, false);
  assert.throws(() => engine.set(sensor, 'temp_offset', 1), /离线/);
  tick();
  tick();
  assert.equal(states.some(s => s.deviceId === sensor), false);
  engine.setOnline(sensor, true);
  assert.equal(states.at(-1).deviceId, sensor);
  assert.equal(states.at(-1).state.temperature, 25.7);
  engine.setOnline(ac, false);
  states.length = 0;
  tick();
  tick();
  assert.equal(states.some(s => s.deviceId === ac), false);
});

test('LAN 驱动：接入、补偿读和 SSE 均跳过离线快照缓存，并发读取共用一次请求', async t => {
  const { engine } = setup(t);
  engine.setOnline(sensor, false);
  engine.setOnline(ac, false);
  const driver = new LanDriver({ endpoint: 'http://127.0.0.1' });
  const output = [];
  let reads = 0;
  driver.ctx = {
    emitState: (id, state) => output.push([id, state]),
    emitAvailability: (id, online) => { if (online) output.push([id, true]); },
  };
  driver.requestJson = async () => { reads++; return engine.snapshot(); };
  const emit = (type, data) => driver.handleSseBlock(`event: ${type}\ndata: ${JSON.stringify(data)}`);
  await driver.attach({ id: sensor });
  await driver.attach({ id: ac });
  reads = 0;
  await Promise.all([driver.refreshState(sensor), driver.refreshState(ac)]);
  assert.equal(reads, 1);
  emit('snapshot', engine.snapshot());
  emit('state', { deviceId: sensor, state: { temperature: 32 } });
  assert.deepEqual(output, []);
  emit('availability', { deviceId: sensor, online: true });
  emit('state', { deviceId: sensor, state: { temperature: 24 } });
  assert.deepEqual(output.find(([, data]) => data.temperature), [sensor, { temperature: 24 }]);
});

test('LAN 补偿读：旧的 HTTP 在线快照不能覆盖后到的 SSE 离线事件', async t => {
  const { engine } = setup(t);
  const driver = new LanDriver({ endpoint: 'http://127.0.0.1' });
  const output = [];
  driver.ctx = {
    emitState: () => output.push('state'),
    emitAvailability: (_, online) => output.push(online),
  };
  driver.requestJson = async () => engine.snapshot();
  await driver.attach({ id: sensor });
  output.length = 0;
  const pending = driver.refreshState(sensor);
  driver.handleSseBlock(`event: availability\ndata: ${JSON.stringify({ deviceId: sensor, online: false })}`);
  await pending;
  assert.deepEqual(output, [false]);
  assert.equal(driver.offlineDevices.has(sensor), true);
});
