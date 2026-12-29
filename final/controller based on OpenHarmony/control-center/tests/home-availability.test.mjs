import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';

const lamp = 'sim-light-living';
const ac = 'ac-gree-living';
const summary = (app, role = 'admin') => app.monitor.view({ role });
const status = (app, id = lamp) => summary(app).availability.find(a => a.id === id);

async function setup(t) {
  const dir = await mkdtemp(join(tmpdir(), 'availability-'));
  const config = { logLevel: 'silent', persistenceFile: join(dir, 'state.json'),
    keystore: { file: join(dir, 'keys.json'), passphrase: 'availability-test' } };
  let now = new Date(2026, 4, 1, 23, 59, 0).getTime();
  const advance = seconds => { now += seconds * 1000; };
  let app;
  async function start() {
    app = new GatewayApp({ now: () => now, config });
    await app.start({ withMqtt: false });
    return app;
  }
  t.after(async () => {
    await app.stop();
    await rm(dir, { recursive: true, force: true });
  });
  return { app: await start(), advance, async restart(seconds) {
    await app.stop();
    advance(seconds);
    return start();
  } };
}

test('今日在线统计按状态变化累加，重复心跳不增加离线次数，权限与用时同步', async t => {
  const { app, advance } = await setup(t);
  app.registry.setState(lamp, { switch: true });
  app.registry.setState(ac, { switch: true });
  advance(8);
  app.sim.setAvailability(lamp, false);
  advance(1);
  app.registry.markOnline(lamp, false);
  advance(3);
  app.sim.setAvailability(lamp, true);
  advance(2);
  const name = app.registry.getDevice(lamp).name;
  assert.deepEqual(status(app), { id: lamp, name, online: true, onlineSeconds: 10, observedSeconds: 14, outages: 1 });
  const view = summary(app);
  // The simulator reports its actual switch (off) on reconnect, despite the registry-only change above.
  assert.deepEqual(view.usage.find(u => u.id === lamp), { id: lamp, name, category: 'light', seconds: 8 });
  assert.equal(view.usage.find(u => u.id === ac).category, 'ac');
  app.permissions.setDeviceAcl(lamp, { visibleToMembers: false });
  for (const role of ['member', 'guest']) {
    const limited = summary(app, role);
    assert.ok(!limited.availability.some(a => a.id === lamp));
    assert.ok(!limited.usage.some(u => u.id === lamp));
    assert.equal(limited.availability.length, limited.count);
  }
});

test('设备从登记起算，跨午夜只累计当天区间，删除再登记从零开始', async t => {
  const { app, advance } = await setup(t);
  const id = 'late-light';
  const device = { id, name: '灯', category: 'light', online: true, capabilities: [{ kind: 'switch' }] };
  advance(40);
  app.registry.addDevice(device);
  advance(10);
  app.registry.markOnline(id, false);
  assert.equal(status(app, id).onlineSeconds, 10);
  advance(15);
  assert.deepEqual(status(app, id), { id, name: '灯', online: false, onlineSeconds: 0, observedSeconds: 5, outages: 0 });
  assert.equal(status(app).onlineSeconds, 5);
  app.registry.markOnline(id, true);
  advance(2);
  app.registry.markOnline(id, false);
  assert.equal(status(app, id).onlineSeconds, 2);
  assert.equal(status(app, id).outages, 1);
  app.registry.removeDevice(id);
  assert.equal(status(app, id), undefined);
  app.registry.addDevice(device);
  assert.equal(status(app, id).observedSeconds, 0);
  assert.equal(status(app, id).outages, 0);
});

test('定期存储在线统计，不重复计入已保存时间，跨重启和次日不计网关停机', async t => {
  const { app, advance, restart } = await setup(t);
  advance(30);
  app.monitor.checkpoint();
  const saved = app.persistence.load().homeHistory.availability.find(([id]) => id === lamp)[1];
  assert.deepEqual(saved, { observedMs: 30000, onlineMs: 30000, outages: 0 });
  advance(1);
  app.sim.setAvailability(lamp, false);
  advance(3);
  const next = await restart(10);
  advance(4);
  assert.deepEqual(status(next), { id: lamp, name: next.registry.getDevice(lamp).name, online: true,
    onlineSeconds: 35, observedSeconds: 38, outages: 1 });
  const tomorrow = await restart(20);
  assert.equal(status(tomorrow).observedSeconds, 0);
  advance(6);
  assert.equal(status(tomorrow).onlineSeconds, 6);
  assert.equal(status(tomorrow).outages, 0);
});
