import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, rmdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';

const lamp = 'sim-light-living';
const ac = 'ac-gree-living';

async function setup(t) {
  const dir = await mkdtemp(join(tmpdir(), 'a9-sleep-'));
  const file = join(dir, 'keys.json');
  const app = new GatewayApp({ config: { logLevel: 'silent', keystore: { file, passphrase: 'timer-test' } } });
  t.after(async () => {
    await app.stop();
    await rm(file, { force: true });
    await rmdir(dir);
  });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  const login = async name => {
    const { data } = await api.call({ method: 'auth.login', params: { name, password: name + '12345' } });
    return async (method, params = {}) => (await api.call({ method, params, token: data.token })).data;
  };
  const member = await login('member');
  const toggle = (deviceId, value) => member('control.set', { deviceId, capability: 'switch', value });
  const schedule = (deviceId, seconds) => member('sleep.set', { deviceId, seconds });
  return { app, member, toggle, schedule, login };
}

test('倒计时只关闭所选灯或空调，替换后旧回调失效，离开页面不影响执行', async t => {
  const { app, member, toggle, schedule } = await setup(t);
  for (const id of [lamp, ac]) {
    await toggle(id, true);
    await schedule(id, 900);
    const first = app.sleepTimers.jobs.get(id);
    await schedule(id, 10);
    await app.sleepTimers.finish(first);
    assert.equal(app.registry.getState(id).switch, true);
    const d = (await member('device.list')).devices.find(d => d.id === id);
    assert.ok(d.sleepRemainingMs > 0 && d.sleepRemainingMs <= 10000);
  }
  await member('auth.logout');
  await app.sleepTimers.finish(app.sleepTimers.jobs.get(lamp));
  assert.equal(app.registry.getState(lamp).switch, false);
  assert.equal(app.registry.getState(ac).switch, true);
  await app.sleepTimers.finish(app.sleepTimers.jobs.get(ac));
  assert.equal(app.registry.getState(ac).switch, false);
});

test('取消、手动关灯、设备离线和撤销权限都会废止旧任务', async t => {
  const { app, toggle, schedule } = await setup(t);
  await toggle(lamp, true);
  for (const act of [
    () => schedule(lamp, 0),
    async () => { await toggle(lamp, false); await toggle(lamp, true); },
    () => { app.sim.setAvailability(lamp, false); app.sim.setAvailability(lamp, true); },
    () => app.permissions.setDeviceAcl(lamp, { memberControls: [] }),
  ]) {
    await schedule(lamp, 1800);
    const job = app.sleepTimers.jobs.get(lamp);
    await act();
    assert.equal(app.sleepTimers.jobs.size, 0);
    await app.sleepTimers.finish(job);
    assert.equal(app.registry.getState(lamp).switch, true);
  }
  await assert.rejects(schedule(lamp, 10), { code: 'FORBIDDEN' });
});

test('访客、门锁、关机设备、超出范围的时长均不可预约', async t => {
  const { app, login, toggle, schedule } = await setup(t);
  await assert.rejects(schedule('sim-lock-front', 10), { code: 'FORBIDDEN' });
  await assert.rejects(schedule(lamp, 10), { code: 'BAD_PARAMS' });
  await toggle(lamp, true);
  await assert.rejects(schedule(lamp, 3), { code: 'BAD_PARAMS' });
  const guest = await login('guest');
  const admin = await login('admin');
  const userId = (await guest('auth.me')).user.id;
  await admin('guest.change', { userId, deviceId: lamp, seconds: 30 });
  await assert.rejects(guest('sleep.set', { deviceId: lamp, seconds: 10 }), { code: 'FORBIDDEN' });
  assert.equal(app.sleepTimers.jobs.size, 0);
});

test('支持 1 到 180 整分钟及原有预设，错误输入不改变已设任务', async t => {
  const { app, toggle, schedule } = await setup(t);
  await toggle(lamp, true);
  for (const seconds of [10, 60, 420, 900, 1800, 3600, 10800]) {
    const response = await schedule(lamp, seconds);
    assert.equal(response.remainingMs, seconds * 1000);
    assert.equal(response.timerId, app.sleepTimers.jobs.get(lamp).id);
  }
  const last = app.sleepTimers.jobs.get(lamp);
  for (const seconds of [undefined, null, '60', -60, 59, 61, 90, 60.5, 10860, Infinity, NaN]) {
    await assert.rejects(schedule(lamp, seconds), { code: 'BAD_PARAMS' });
    assert.equal(app.sleepTimers.jobs.get(lamp), last);
  }
});

test('看板逐台取消，旧视图不能撤销已替换的同截止时间任务', async t => {
  const { app, member, login, toggle, schedule } = await setup(t);
  const admin = await login('admin');
  const guest = await login('guest');
  const timers = async call => (await call('device.list')).devices.filter(d => d.sleepTimerId);
  const cancel = (deviceId, expectedTimerId) => admin('sleep.set', { deviceId, seconds: 0, expectedTimerId });
  for (const id of [lamp, ac]) await toggle(id, true);
  const now = app.now();
  app.now = () => now;
  const original = await schedule(lamp, 420);
  const other = await schedule(ac, 60);
  const list = await timers(admin);
  assert.equal(list.length, 2);
  const before = list.find(d => d.id === lamp);
  assert.equal(before.sleepTimerId, original.timerId);
  assert.equal(before.sleepRemainingMs, 420000);
  assert.deepEqual(await timers(guest), []);
  const replacement = await schedule(lamp, 420);
  assert.notEqual(replacement.timerId, original.timerId);
  assert.equal(before.sleepDueAt, (await timers(member)).find(d => d.id === lamp).sleepDueAt);
  await assert.rejects(cancel(lamp, original.timerId), { code: 'BAD_PARAMS' });
  await assert.rejects(cancel(lamp, other.timerId), { code: 'BAD_PARAMS' });
  await assert.rejects(member('sleep.set', { deviceId: lamp, seconds: 900, expectedTimerId: original.timerId }),
    { code: 'BAD_PARAMS' });
  assert.equal(app.sleepTimers.jobs.get(lamp).id, replacement.timerId);
  await cancel(ac, other.timerId);
  assert.deepEqual((await timers(member)).map(d => d.id), [lamp]);
  assert.equal(app.registry.getState(ac).switch, true);
  await cancel(lamp, replacement.timerId);
  assert.deepEqual(await timers(admin), []);
  await assert.rejects(cancel(lamp, replacement.timerId), { code: 'BAD_PARAMS' });
});
