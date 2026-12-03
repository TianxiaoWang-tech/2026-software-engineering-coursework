import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm, rmdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';
import { lightCapabilities, lockCapabilities } from '../gateway/core/capabilities.mjs';
import { AppError, ErrorCode, FailReason } from '../gateway/core/errors.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const silent = createLogger({ level: 'silent' });
const first = new Date(2026, 11, 2, 19, 0).getTime();
const minute = 60_000;
const lamp = { deviceId: 'retry-light', capability: 'switch', value: true };
const scheduled = (id, at, actions = [lamp]) => ({ id, name: id, trigger: { kind: 'time', at }, actions });

async function stack(now, config = {}, write) {
  const app = new GatewayApp({ logger: silent, now, config });
  app.automations.config.tickMs = minute;
  await app.start();
  const applied = [];
  const driver = {
    id: 'test-mqtt',
    async attach() {},
    async detach() {},
    async stop() {},
    async set(deviceId, capability, value) {
      if (write) await write();
      applied.push({ deviceId, capability, value });
      app.registry.setState(deviceId, { [capability]: value });
    },
  };
  app.devices.registerDriver(driver);
  for (const [id, category, capabilities] of [
    [lamp.deviceId, 'light', lightCapabilities({ dimming: true })],
    ['retry-lock', 'lock', lockCapabilities()],
  ]) {
    await app.devices.addDevice({ id, name: id, driver: driver.id, category, protocol: 'mqtt', capabilities });
    app.registry.markOnline(id, false);
  }
  return { app, applied };
}

test('offline automation: 最近一次定时设值跨重启恢复，门禁与手动执行不会补发', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'a9-offline-'));
  const config = { keystore: { file: join(dir, 'keys.json'), passphrase: 'test-passphrase' }, persistenceFile: join(dir, 'state.json') };
  let at = first;
  let current;
  try {
    current = await stack(() => at, config);
    const { app } = current;
    app.automations.save(scheduled('old', '19:00', [lamp, { deviceId: 'retry-lock', capability: 'lock', value: true }]));
    app.automations.save(scheduled('latest', '19:01', [{ ...lamp, value: false }]));
    const manual = app.automations.save(scheduled('manual', '20:00', [{ ...lamp, capability: 'brightness', value: 50 }]));
    await app.automations.tick();
    await app.automations.fire(manual, { reason: '立即执行' });
    at += minute;
    await app.automations.tick();
    assert.deepEqual(current.applied, []);
    const saved = JSON.parse(await readFile(config.persistenceFile, 'utf8'));
    assert.deepEqual(saved.offlineAutomationActions.map(item => item.action), [{ ...lamp, value: false }]);
    await app.stop();
    current = null;

    current = await stack(() => at, config);
    await current.app.automations.tick();
    assert.equal(current.app.automations.executions.length, 0);
    at += minute;
    current.app.registry.markOnline(lamp.deviceId, true);
    current.app.registry.markOnline('retry-lock', true);
    await current.app.automations.tick();
    await current.app.automations.tick();
    assert.deepEqual(current.applied, [{ ...lamp, value: false }]);
  } finally {
    await current?.app.stop();
    await Promise.all([config.keystore.file, config.persistenceFile].map(file => rm(file, { force: true })));
    await rm(config.persistenceFile + '.audit', { recursive: true, force: true });
    await rmdir(dir);
  }
});

test('offline automation: 过期、改动和已成功下发的新操作使旧任务失效', async () => {
  let at = first;
  const { app, applied } = await stack(() => at);
  try {
    app.automations.save(scheduled('expired', '19:00', [lamp]));
    await app.automations.tick();
    at += (72 * 60 + 1) * minute;
    app.registry.markOnline(lamp.deviceId, true);
    await app.automations.tick();
    assert.deepEqual(applied, []);

    at += minute;
    app.registry.markOnline(lamp.deviceId, false);
    app.automations.save(scheduled('edited', '19:02', [lamp]));
    await app.automations.tick();
    app.automations.save(scheduled('edited', '20:00', [{ ...lamp, value: false }]));
    at += minute;
    app.registry.markOnline(lamp.deviceId, true);
    await app.automations.tick();
    assert.deepEqual(applied, []);

    at += 2 * minute;
    app.registry.markOnline(lamp.deviceId, false);
    app.automations.save(scheduled('overridden', '19:05', [lamp]));
    await app.automations.tick();
    app.registry.markOnline(lamp.deviceId, true);
    await app.control.control({ ...lamp, value: false, actor: 'admin' });
    at += minute;
    await app.automations.tick();
    assert.deepEqual(applied, [{ ...lamp, value: false }]);
  } finally {
    await app.stop();
  }
});

test('offline automation: 恢复前条件变化时不补发', async () => {
  let at = first;
  const { app, applied } = await stack(() => at);
  try {
    const entity = app.registry.findEntity(lamp.deviceId, 'switch');
    app.automations.save({
      ...scheduled('conditional', '19:00'),
      conditions: [{ entity: entity.id, op: 'eq', value: false }],
    });
    await app.automations.tick();
    app.registry.setState(lamp.deviceId, { switch: true });
    at += 1000;
    await app.automations.tick();
    assert.deepEqual(applied, []);
    assert.deepEqual(app.automations.offlineQueue.toJSON(), []);
  } finally {
    await app.stop();
  }
});

test('offline automation: 下发后回执结果不明时不重复发送', async () => {
  let at = first;
  let calls = 0;
  const { app } = await stack(() => at, {}, async () => {
    calls += 1;
    throw new AppError('Broker 中断，是否送达未知', { code: ErrorCode.OFFLINE, reason: FailReason.OFFLINE });
  });
  try {
    app.registry.markOnline(lamp.deviceId, true);
    app.automations.save(scheduled('uncertain', '19:00'));
    await app.automations.tick();
    at += minute;
    await app.automations.tick();
    assert.equal(calls, 1);
  } finally {
    await app.stop();
  }
});

test('offline automation: 无法持久化待发状态时延后补发', async () => {
  let at = first;
  const { app, applied } = await stack(() => at);
  try {
    app.automations.save(scheduled('storage-error', '19:00', [lamp]));
    await app.automations.tick();
    at += minute;
    app.registry.markOnline(lamp.deviceId, true);
    app.persistence = { flush: () => false };
    await app.automations.tick();
    assert.deepEqual(applied, []);
    assert.equal(app.automations.offlineQueue.toJSON().length, 1);
    app.persistence = null;
    await app.automations.tick();
    assert.deepEqual(applied, [lamp]);
  } finally {
    app.persistence = null;
    await app.stop();
  }
});

test('offline automation: 恢复与新定时重叠时只下发新动作', async () => {
  let at = first;
  const { app, applied } = await stack(() => at);
  try {
    app.automations.save(scheduled('first-minute', '19:00'));
    app.automations.save(scheduled('next-minute', '19:01', [{ ...lamp, value: false }]));
    await app.automations.tick();
    at += minute;
    app.registry.markOnline(lamp.deviceId, true);
    await app.automations.tick();
    assert.deepEqual(applied, [{ ...lamp, value: false }]);
  } finally {
    await app.stop();
  }
});
