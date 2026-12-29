import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';

const lamp = 'sim-light-living';
const sensor = 'sim-sensor-living';
const admin = { role: 'admin' };
const hour = 3_600_000;
const overview = app => app.monitor.view(admin);
const points = app => overview(app).sensors.find(s => s.id === sensor).points;
const usage = app => overview(app).usage.find(u => u.name === app.registry.getDevice(lamp).name).seconds;

async function household(t) {
  const dir = await mkdtemp(join(tmpdir(), 'home-history-'));
  const config = {
    logLevel: 'silent', persistenceFile: join(dir, 'state.json'),
    keystore: { file: join(dir, 'keys.json'), passphrase: 'home-history-tests' },
  };
  let clock = new Date(2026, 4, 10, 12, 0).getTime();
  let current;
  async function start() {
    current = new GatewayApp({ config, now: () => clock });
    await current.start({ withMqtt: false });
    return current;
  }
  t.after(async () => {
    await current?.stop();
    await rm(dir, { recursive: true, force: true });
  });
  return {
    app: await start(),
    elapse(ms) { clock += ms; },
    async restart(downMs) {
      await current.stop();
      clock += downMs;
      return start();
    },
  };
}

test('看板历史加密恢复，不继承临时权限、不重放场景、不计停机时长', async t => {
  const { app, elapse, restart } = await household(t);
  const guest = app.users.getByName('guest');
  app.passes.change({ userId: guest.id, deviceId: lamp, seconds: 3600 }, admin);
  await app.scenes.run('scene-home');
  elapse(5000);
  app.sim.setAvailability(lamp, false);
  elapse(1000);
  app.sim.setAvailability(lamp, true);
  elapse(3000);
  const previous = overview(app);
  assert.equal(previous.runs, 1);
  assert.equal(usage(app), 8);
  const next = await restart(5 * 60_000);
  const raw = await readFile(app.config.persistenceFile, 'utf8');
  assert.equal(JSON.parse(raw).format, 'a9-gateway-state-v1');
  assert.doesNotMatch(raw, /homeHistory|sim-light-living|回家/);
  assert.equal(overview(next).started, previous.started);
  assert.deepEqual(overview(next).events, previous.events);
  assert.deepEqual(overview(next).alerts, previous.alerts);
  assert.equal(overview(next).runs, 1);
  assert.equal(next.scenes.executions.length, 0);
  assert.equal(next.registry.getState(lamp).switch, false);
  assert.deepEqual(next.passes.list().passes, []);
  assert.equal(usage(next), 8);
  next.registry.setState(lamp, { switch: true });
  elapse(3000);
  next.persistNow();
  elapse(1000);
  assert.equal(usage(next), 12);
  assert.equal(usage(await restart(10000)), 12);
});

test('历史按样本数合并，重启时保留缺测，异常恢复不重复计数', async t => {
  const { app, elapse, restart } = await household(t);
  elapse(hour);
  app.sim.setClimate(sensor, { temperature: 20, humidity: 40 });
  app.sim.setClimate(sensor, { temperature: 24, humidity: 60 });
  const sameHour = await restart(2000);
  // The simulator reports a third sample of 26.5 °C, 45% on discovery.
  assert.equal(points(sameHour).at(-1).temp, 23.5);
  assert.equal(points(sameHour).at(-1).rh, 145 / 3);
  sameHour.sim.setAvailability(lamp, false);
  const before = overview(sameHour);
  assert.equal(before.todayAlerts, 1);
  const next = await restart(2 * hour);
  assert.equal(points(next).at(-3).temp, 23.5);
  assert.equal(points(next).at(-2).valid, false);
  assert.equal(overview(next).todayAlerts, 1);
  assert.equal(overview(next).alerts.length, 1);
  assert.equal(overview(next).alerts[0].at, before.alerts[0].at);
  assert.equal(overview(next).alerts[0].resolved, overview(next).at);
  next.permissions.setDeviceAcl(sensor, { visibleToMembers: false });
  next.permissions.setDeviceAcl(lamp, { visibleToMembers: false });
  const after = await restart(1000);
  const member = after.monitor.view({ role: 'member' });
  assert.equal(member.todayAlerts, 0);
  assert.equal(member.alerts.length, 0);
  assert.equal(member.sensors.some(s => s.id === sensor), false);
});

test('重启跨日时清零今日用时和次数，保留跨日记录，并淘汰过期趋势', async t => {
  const { app, restart, elapse } = await household(t);
  await app.scenes.run('scene-home');
  elapse(3000);
  app.sim.setAvailability(lamp, false);
  const next = await restart(13 * hour);
  const summary = overview(next);
  assert.equal(summary.todayAlerts, 0);
  assert.equal(summary.runs, 0);
  assert.equal(usage(next), 0);
  assert.equal(summary.events.length, 1);
  assert.equal(summary.alerts.length, 1);
  assert.equal(points(next).filter(b => b.valid).length, 2);
  const late = await restart(24 * hour);
  assert.equal(points(late).filter(b => b.valid).length, 1);
  assert.equal(late.monitor.history.get(sensor).length, 1);
});

test('高频采样合并保存，失败后下次重试，灯持续开启时定期保存用时', async t => {
  const { app, elapse } = await household(t);
  const save = app.persistence.save.bind(app.persistence);
  let calls = 0;
  app.persistence.save = data => ++calls > 1 && save(data);
  for (let i = 0; i < 80; i++) app.sim.setClimate(sensor, { temperature: 24, humidity: 60 });
  assert.equal(calls, 0);
  assert.equal(app.persistence.timer, null);
  app.monitor.checkpoint();
  app.monitor.checkpoint();
  app.monitor.checkpoint();
  assert.equal(calls, 2);
  assert.equal(app.persistence.load().homeHistory.history.find(([id]) => id === sensor)[1][0].n, 81);
  app.registry.setState(lamp, { switch: true });
  app.persistNow();
  elapse(30_000);
  app.monitor.checkpoint();
  assert.equal(app.persistence.load().homeHistory.usage.find(([id]) => id === lamp)[1], 30_000);
});

test('网关重启恢复自定义提醒，重置默认值后不会复活旧设置', async t => {
  const { app, restart } = await household(t);
  app.monitor.setLimits({ deviceId: sensor, heat: 30, wet: 65 });
  const next = await restart(1000);
  assert.deepEqual(next.monitor.thresholds(sensor), { heat: 30, wet: 65 });
  next.monitor.setLimits({ deviceId: sensor, heat: 35, wet: 70 });
  assert.deepEqual((await restart(1000)).monitor.thresholds(sensor), { heat: 35, wet: 70 });
});
