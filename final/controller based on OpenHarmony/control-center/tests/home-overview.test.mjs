import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm, rmdir } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';

const lamp = 'sim-light-living';
const ac = 'ac-gree-living';
const lock = 'sim-lock-front';
const sensor = 'sim-sensor-living';
const hour = 3_600_000;
const forbidden = { code: 'FORBIDDEN' };
const invalid = { code: 'BAD_PARAMS' };

async function household(t, start = new Date(2026, 9, 8, 13, 0, 0)) {
  let time = start.getTime();
  const dir = await mkdtemp(join(tmpdir(), 'home-overview-'));
  const file = join(dir, 'keys.json');
  const app = new GatewayApp({
    now: () => time,
    config: { logLevel: 'silent', keystore: { file, passphrase: 'home-test-only' } },
  });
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
  const admin = await login('admin');
  const guest = await login('guest');
  const member = await login('member');
  const userId = (await guest('auth.me')).user.id;
  const pass = (seconds, deviceId = lamp) => admin('guest.change', { userId, deviceId, seconds });
  const summary = () => admin('home.summary');
  return { app, admin, guest, member, pass, login, userId, summary, elapse: ms => { time += ms; } };
}

const power = (call, deviceId = lamp, value = true) => call('control.set', { deviceId, capability: 'switch', value });
const view = async (call, id) => (await call('device.list')).devices.find(d => d.id === id);

test('访客授权仅影响指定账号和设备的开关，到期瞬间禁止再控制', async t => {
  const { app, admin, member, guest, login, userId, pass, elapse } = await household(t);
  await admin('member.create', { name: 'other', password: 'other12345', role: 'guest' });
  const other = await login('other');
  await assert.rejects(guest('guest.list'), forbidden);
  await assert.rejects(member('guest.change', { userId, deviceId: lamp, seconds: 30 }), forbidden);
  await assert.rejects(power(guest), forbidden);
  const { passes, now } = await pass(30);
  assert.deepEqual(passes, [{ userId, deviceId: lamp, until: now + 30_000 }]);
  const current = await view(guest, lamp);
  assert.equal(current.guestSeconds, 30);
  assert.deepEqual(current.capabilities.filter(c => c.writable && c.allowed).map(c => c.kind), ['switch']);
  assert.equal((await view(other, lamp)).guestSeconds, undefined);
  await assert.rejects(power(other), forbidden);
  await assert.rejects(power(guest, ac), forbidden);
  await assert.rejects(guest('control.set', { deviceId: lamp, capability: 'brightness', value: 60 }), forbidden);
  await assert.rejects(guest('scene.run', { sceneId: 'scene-home' }), forbidden);
  await assert.rejects(guest('automation.run', { automationId: 'auto-night-off' }), forbidden);
  await assert.rejects(guest('access.lock', { deviceId: lock }), forbidden);
  elapse(29_999);
  assert.equal((await view(guest, lamp)).guestSeconds, 1);
  await power(guest);
  assert.equal(app.registry.getState(lamp).switch, true);
  elapse(1);
  assert.deepEqual((await admin('guest.list')).passes, []);
  assert.equal((await view(guest, lamp)).capabilities.find(c => c.kind === 'switch').allowed, false);
  await assert.rejects(power(guest, lamp, false), forbidden);
  assert.equal(app.registry.getState(lamp).switch, true);
});

test('访客授权校验角色、期限和设备，续期、撤销及收紧成员权限立即生效', async t => {
  const { admin, guest, pass, member, userId, elapse } = await household(t);
  for (const id of [lock, sensor, 'unknown']) await assert.rejects(pass(30, id), invalid);
  for (const seconds of [-1, 31, '30']) await assert.rejects(pass(seconds), invalid);
  await assert.rejects(admin('guest.change', {
    userId: (await member('auth.me')).user.id, deviceId: lamp, seconds: 30,
  }), invalid);
  await pass(30, ac);
  await pass(1800, ac);
  elapse(30_000);
  await power(guest, ac);
  assert.equal((await admin('guest.list')).passes.length, 1);
  await pass(0, ac);
  await assert.rejects(power(guest, ac, false), forbidden);
  await pass(3600);
  await admin('device.acl.set', { deviceId: lamp, memberControls: ['brightness'] });
  await assert.rejects(pass(30), invalid);
  await admin('device.acl.reset', { deviceId: lamp });
  await assert.rejects(power(guest), forbidden);
  await pass(30);
  await admin('member.update', { userId, enabled: false });
  assert.deepEqual((await admin('guest.list')).passes, []);
  await assert.rejects(pass(30), invalid);
});

test('看板按小时聚合成对温湿度样本，不填充空白，24 小时后淘汰旧值', async t => {
  const { app, elapse, summary, login } = await household(t);
  elapse(hour);
  app.sim.setClimate(sensor, { temperature: 20, humidity: 40 });
  app.sim.setClimate(sensor, { temperature: 24, humidity: 60 });
  app.sim.setClimate(sensor, { temperature: 29 });
  const sample = (await summary()).sensors.find(s => s.id === sensor);
  assert.equal(sample.temperature, 24);
  assert.equal(sample.points.length, 24);
  assert.equal(sample.points.at(-1).temp, 22);
  assert.equal(sample.points.at(-1).rh, 50);
  elapse(2 * hour);
  const later = (await summary()).sensors.find(s => s.id === sensor);
  assert.equal(later.points.at(-3).valid, true);
  assert.equal(later.points.at(-2).valid, false);
  assert.equal(later.current, false);
  elapse(22 * hour);
  const fresh = await login('admin');
  const old = (await fresh('home.summary')).sensors.find(s => s.id === sensor);
  assert.equal(old.points.some(p => p.valid), false);
});

test('告警中心合并持续异常，恢复后保留记录，隐藏设备不进入成员及访客看板', async t => {
  const { app, admin, member, guest, summary, elapse } = await household(t);
  const initial = await summary();
  app.sim.setClimate(sensor, { temperature: 35, humidity: 70 });
  app.sim.setClimate(sensor, { temperature: 36, humidity: 71 });
  app.sim.setClimate(sensor, { temperature: 39, humidity: 73 });
  app.sim.setAvailability(sensor, false);
  const current = await summary();
  assert.equal(current.online, initial.online - 1);
  assert.equal(current.todayAlerts, initial.todayAlerts + 3);
  assert.deepEqual(current.alerts.filter(a => a.deviceId === sensor && !a.resolved).map(a => a.type).sort(),
    ['heat', 'offline', 'wet']);
  elapse(3000);
  app.sim.setClimate(sensor, { temperature: 24, humidity: 52 });
  app.sim.setAvailability(sensor, true);
  const recovered = await summary();
  assert.equal(recovered.online, initial.online);
  assert.equal(recovered.alerts.filter(a => a.deviceId === sensor && a.resolved === recovered.at).length, 3);
  app.sim.setAvailability(sensor, false);
  await admin('device.acl.set', { deviceId: sensor, visibleToMembers: false });
  for (const call of [member, guest]) {
    const visible = await call('home.summary');
    assert.equal(visible.count, initial.count - 1);
    assert.equal(visible.sensors.some(s => s.id === sensor), false);
    assert.equal(visible.alerts.some(a => a.deviceId === sensor), false);
    assert.equal(visible.todayAlerts, initial.todayAlerts);
  }
});

test('门未关告警在关门后解除，场景与自动化记录限管理员可见', async t => {
  const { app, admin, member, guest, summary, elapse } = await household(t);
  app.registry.setState(lock, { door_state: 'open' });
  app.bus.emit('alarm', { deviceId: lock, type: 'door_ajar', message: '门未关闭超过 60 秒' });
  assert.ok((await summary()).alerts.some(a => a.type === 'door' && !a.resolved));
  elapse(1000);
  app.registry.setState(lock, { door_state: 'closed' });
  assert.ok((await summary()).alerts.some(a => a.type === 'door' && a.resolved));
  await admin('automation.run', { automationId: 'auto-night-off' });
  app.sim.setAvailability(lamp, false);
  await admin('scene.run', { sceneId: 'scene-sleep' });
  const report = await summary();
  assert.equal(report.runs, 2);
  assert.equal(report.events[0].ok, false);
  assert.equal(report.events[0].failed, 1);
  assert.equal(report.events[0].count, 3);
  assert.equal(report.events[1].ok, true);
  for (const call of [member, guest]) {
    const filtered = await call('home.summary');
    assert.deepEqual(filtered.events, []);
    assert.equal(filtered.runs, -1);
  }
});

test('灯光使用时长排除离线时段，跨本地午夜重置当天计数', async t => {
  const { app, admin, member, summary, elapse } = await household(t, new Date(2026, 9, 8, 23, 59, 50));
  const name = app.registry.getDevice(lamp).name;
  const seconds = async () => (await summary()).usage.find(u => u.name === name).seconds;
  await power(admin);
  elapse(2000);
  app.sim.setAvailability(lamp, false);
  elapse(3000);
  assert.equal(await seconds(), 2);
  app.sim.setAvailability(lamp, true);
  elapse(3000);
  assert.equal(await seconds(), 5);
  elapse(5000);
  assert.equal(await seconds(), 3);
  assert.equal((await summary()).todayAlerts, 0);
  await admin('device.acl.set', { deviceId: lamp, visibleToMembers: false });
  assert.ok(!(await member('home.summary')).usage.some(u => u.name === name));
});

test('看板截断历史列表时，今日计数仍覆盖全部可见告警和执行记录', async t => {
  const { app, admin, member, summary, elapse } = await household(t);
  const initial = await summary();
  for (let i = 0; i < 105; i++) {
    app.sim.setAvailability(lamp, false);
    app.sim.setAvailability(lamp, true);
    elapse(1000);
  }
  for (let i = 0; i < 52; i++) {
    app.bus.emit('scene_executed', { at: app.now(), sceneName: '场景' + i, ok: true, results: [{ ok: true }] });
    elapse(1000);
  }
  const report = await summary();
  assert.equal(report.alerts.filter(a => a.resolved).length, 100);
  assert.equal(report.todayAlerts, initial.todayAlerts + 105);
  assert.equal(report.events.length, 50);
  assert.equal(report.events[0].name, '场景51');
  assert.equal(report.runs, initial.runs + 52);
  assert.equal((await member('home.summary')).todayAlerts, report.todayAlerts);
  await admin('device.acl.set', { deviceId: lamp, visibleToMembers: false });
  assert.equal((await member('home.summary')).todayAlerts, initial.todayAlerts);
});

test('按传感器设置提醒，当前采样即时判定，连续超限不重复计数', async t => {
  const { admin, member, guest, app, summary } = await household(t);
  const params = { deviceId: sensor, heat: 26, wet: 61 };
  const change = patch => admin('home.limits', { ...params, ...patch });
  for (const call of [member, guest]) await assert.rejects(call('home.limits', params), forbidden);
  for (const patch of [{ deviceId: lamp }, { heat: 14 }, { wet: 96 }, { wet: 42.2 }, { heat: '35' }])
    await assert.rejects(change(patch), invalid);
  app.sim.setClimate(sensor, { temperature: 26, humidity: 61 });
  const initial = (await summary()).todayAlerts;
  assert.deepEqual(await change(), params);
  assert.equal((await summary()).todayAlerts, initial + 1);
  await change({ heat: 25, wet: 60 });
  const active = await member('home.summary');
  assert.equal(active.todayAlerts, initial + 2);
  assert.equal(active.alerts.find(a => a.type === 'heat').message, '温度达到 25 ℃');
  assert.equal(active.sensors.find(s => s.id === sensor).wet, 60);
  await change({ heat: 35, wet: 70 });
  assert.equal((await summary()).alerts.filter(a => !a.resolved && a.deviceId === sensor).length, 0);
});

test('离线时修改提醒不拿历史数据触发告警，重新采样生效', async t => {
  const { app, admin, summary } = await household(t);
  app.sim.setClimate(sensor, { temperature: 26, humidity: 50 });
  app.sim.setAvailability(sensor, false);
  await admin('home.limits', { deviceId: sensor, heat: 25, wet: 70 });
  const hot = async () => (await summary()).alerts.some(a => a.type === 'heat' && !a.resolved);
  assert.equal(await hot(), false);
  app.sim.setAvailability(sensor, true);
  app.sim.setClimate(sensor, { temperature: 26, humidity: 50 });
  assert.equal(await hot(), true);
});

test('成员场景不包含隐藏设备，停用或含门锁的场景不会先执行部分动作', async t => {
  const { app, admin, member, guest } = await household(t);
  const home = async call => (await call('scene.list')).scenes.find(s => s.id === 'scene-home');
  assert.ok(await home(member));
  await admin('device.acl.set', { deviceId: lamp, visibleToMembers: false });
  assert.ok(await home(admin));
  for (const call of [member, guest]) assert.equal(await home(call), undefined);
  const before = app.registry.getState(lamp).switch;
  const actions = [{ deviceId: lamp, capability: 'switch', value: !before }];
  app.scenes.save({ id: 'disabled', enabled: false, actions });
  app.scenes.save({ id: 'door', actions: [...actions, { deviceId: lock, capability: 'lock', value: true }] });
  for (const sceneId of ['disabled', 'door']) {
    await assert.rejects(admin('scene.run', { sceneId }), forbidden);
    assert.equal(app.registry.getState(lamp).switch, before);
  }
});

const homeId = 'scene-home';

async function partialHome(ctx) {
  ctx.app.sim.setAvailability(ac, false);
  const result = await ctx.admin('scene.run', { sceneId: homeId });
  assert.deepEqual(result.retryIndexes, [2, 3]);
  assert.ok(result.retryId);
  return { sceneId: homeId, executionId: result.retryId };
}

test('场景补做仅针对离线未发出的两项，保留用户后来修改的灯态，重复点击只执行一次', async t => {
  const ctx = await household(t);
  const params = await partialHome(ctx);
  const { admin, app, summary } = ctx;
  await assert.rejects(admin('scene.retry', params), { code: 'OFFLINE' });
  await power(admin, lamp, false);
  app.sim.setAvailability(ac, true);
  const [one, two] = await Promise.allSettled([admin('scene.retry', params), admin('scene.retry', params)]);
  assert.equal(one.status, 'fulfilled');
  assert.equal(two.status, 'rejected');
  assert.deepEqual(one.value.results.map(r => r.action), [ac + '.switch', ac + '.target_temp']);
  assert.equal(one.value.ok, true);
  assert.equal(app.registry.getState(lamp).switch, false);
  assert.equal(app.registry.getState(ac).switch, true);
  assert.equal((await summary()).events[0].name, '回家（补做）');
});

test('补做限原会话五分钟内使用，场景变更、权限撤销及新回执均阻止旧请求', async t => {
  const ctx = await household(t);
  const { admin, member, guest, app, login, elapse } = ctx;
  const params = await partialHome(ctx);
  app.sim.setAvailability(ac, true);
  await assert.rejects(guest('scene.retry', params), forbidden);
  await assert.rejects((await login('admin'))('scene.retry', params), invalid);
  await assert.rejects(admin('scene.retry', { ...params, sceneId: 'scene-away' }), invalid);
  elapse(300_000);
  await assert.rejects(admin('scene.retry', params), invalid);
  const stale = await partialHome(ctx);
  await admin('scene.run', { sceneId: 'scene-sleep' });
  await assert.rejects(admin('scene.retry', stale), invalid);
  await member('scene.list');
  const userRetry = await partialHome({ app, admin: member });
  const changed = await partialHome(ctx);
  app.sim.setAvailability(ac, true);
  await admin('device.acl.set', { deviceId: ac, visibleToMembers: false });
  await assert.rejects(member('scene.retry', userRetry), forbidden);
  app.scenes.get(homeId).actions[3].value = 27;
  await assert.rejects(admin('scene.retry', changed), invalid);
});

test('超时或有顺序依赖的场景不授予补做凭据', async t => {
  const { app, admin } = await household(t);
  app.sim.setAvailability(ac, false);
  const item = { deviceId: ac, capability: 'switch', value: true };
  for (const actions of [[item, { ...item, value: false }], [{ ...item, delayMs: 1 }]]) {
    app.scenes.save({ id: 'serial', actions });
    assert.equal((await admin('scene.run', { sceneId: 'serial' })).retryId, undefined);
  }
  app.control.controlMany = async () => [{ action: lamp + '.switch', ok: false, reason: 'timeout' }];
  assert.equal((await admin('scene.run', { sceneId: homeId })).retryId, undefined);
});

test('冲突预检只提示相同时间、重叠星期及不同目标值，不修改规则', async t => {
  const { app, admin, member, guest } = await household(t);
  const rule = { id: 'monday', name: '周一开灯', enabled: true, trigger: { kind: 'time', at: '12:00', weekdays: [1] },
    actions: [{ deviceId: lamp, capability: 'switch', value: true }] };
  await admin('automation.save', { automation: rule });
  const draft = { ...rule, id: 'other', actions: [{ ...rule.actions[0], value: false }] };
  for (const call of [member, guest]) await assert.rejects(call('automation.conflicts', { automation: draft }), forbidden);
  const check = async patch => (await admin('automation.conflicts', { automation: { ...draft, ...patch } })).conflicts;
  const size = app.automations.list().length;
  assert.equal((await check({}))[0].name, '周一开灯');
  assert.equal((await check({ trigger: { ...draft.trigger, weekdays: [] } })).length, 1);
  for (const patch of [{ id: rule.id }, { actions: rule.actions }, { trigger: { ...draft.trigger, at: '12:01' } },
    { trigger: { ...draft.trigger, weekdays: [6,7] } }, { conditions: [{ timeRange: '19:00-06:00' }] }]) {
    assert.deepEqual(await check(patch), []);
  }
  assert.equal(app.automations.list().length, size);
  await admin('automation.toggle', { automationId: rule.id, enabled: false });
  assert.deepEqual(await check({}), []);
});

test('相反联动仅在触发区间重合且附加条件可同时成立时提示', async t => {
  const { app, admin } = await household(t);
  const trigger = { kind: 'state', entity: sensor + '#temperature', on: 'above', value: 25 };
  const action = { deviceId: lamp, capability: 'switch', value: true };
  const when = { entity: sensor + '#humidity', op: 'gt', value: 60 };
  app.automations.save({ name: '温度高', trigger, conditions: [when], actions: [action] });
  const check = async (value, conditions = []) => (await admin('automation.conflicts', { automation: {
    trigger: { ...trigger, on: 'below', value }, conditions, actions: [{ ...action, value: false }] } })).conflicts;
  assert.deepEqual(await check(25), []);
  assert.equal((await check(28)).length, 1);
  assert.deepEqual(await check(28, [{ ...when, op: 'lt' }]), []);
});

test('多条件同时满足才执行，条件不满足、失联与冷却返回明确原因，审计可区分操作', async t => {
  const { app, admin, elapse } = await household(t);
  const rule = { id: 'pair', name: '双条件', enabled: true, cooldownMs: 5000, trigger: { kind: 'manual' },
    conditions: [{ entity: sensor + '#temperature', op: 'gt', value: 20 },
      { entity: sensor + '#humidity', op: 'lt', value: 60 }],
    actions: [{ deviceId: lamp, capability: 'switch', value: true }] };
  await admin('automation.save', { automation: rule });
  const run = () => admin('automation.run', { automationId: rule.id });
  app.sim.setClimate(sensor, { temperature: 24, humidity: 61 });
  assert.match((await run()).skipped, /第 2/);
  app.sim.setClimate(sensor, { temperature: 24, humidity: 50 });
  assert.equal((await run()).results[0].ok, true);
  assert.match((await run()).skipped, /冷却/);
  elapse(6000);
  app.sim.setAvailability(sensor, false);
  assert.match((await run()).skipped, /有效读数/);
  assert.equal((await admin('ops.selfCheck')).checks.find(c => c.name === '离线设备').ok, false);
  await power(admin, lamp, false);
  assert.equal(app.audit.at(-1).value, false);
  assert.ok(app.audit.some(e => e.action === 'automation.skipped'));
});

test('睡前规则只在入户门已关且已上锁时切换灯光，门锁离线时保留照明', async t => {
  const { app, admin } = await household(t);
  const bed = 'sim-light-bedroom';
  const rule = {
    id: 'bedtime-check', name: '睡前检查', trigger: { kind: 'manual' },
    conditions: [
      { entity: lock + '#door_state', op: 'eq', value: 'closed' },
      { entity: lock + '#lock_state', op: 'eq', value: 'locked' },
    ],
    actions: [
      { deviceId: lamp, capability: 'switch', value: false },
      { deviceId: bed, capability: 'switch', value: true },
      { deviceId: bed, capability: 'brightness', value: 10 },
    ],
  };
  await admin('automation.save', { automation: rule });
  await power(admin, lamp, true);
  await power(admin, bed, false);
  const lights = () => [app.sim.stateOf(lamp).switch, app.sim.stateOf(bed).switch, app.sim.stateOf(bed).brightness];
  const before = lights();
  for (const [door_state, lock_state, online, reason] of [
    ['open', 'unlocked', true, /第 1/],
    ['closed', 'unlocked', true, /第 2/],
    ['closed', 'locked', false, /有效读数/],
    ['closed', 'locked', true, null],
  ]) {
    // 分别模拟门磁和锁舌读数，覆盖关门但未上锁的情况。
    Object.assign(app.sim.stateOf(lock), { door_state, lock_state });
    app.sim.setAvailability(lock, online);
    if (online) app.sim.ctx.emitState(lock, { door_state, lock_state });
    const result = await admin('automation.run', { automationId: rule.id });
    if (reason) {
      assert.match(result.skipped, reason);
      assert.deepEqual(lights(), before);
    } else {
      assert.deepEqual(result.results.map(r => r.ok), [true, true, true]);
      assert.deepEqual(lights(), [false, true, 10]);
    }
    assert.equal(app.sim.stateOf(lock).lock_state, lock_state);
  }
});

async function reversible({ admin }) {
  const result = await admin('scene.run', { sceneId: homeId });
  assert.ok(result.undoId);
  assert.equal(result.undoSeconds, 60);
  return { sceneId: homeId, executionId: result.undoId };
}

test('撤销回到场景前状态，只能用一次，同一账号其他会话和访客不可用', async t => {
  const ctx = await household(t);
  const { app, admin, login, guest } = ctx;
  const before = [lamp, ac].map(id => app.registry.getState(id));
  const params = await reversible(ctx);
  await assert.rejects((await login('admin'))('scene.undo', params), invalid);
  await assert.rejects(guest('scene.undo', params), forbidden);
  const [one, two] = await Promise.allSettled([admin('scene.undo', params), admin('scene.undo', params)]);
  assert.equal(one.value.ok, true);
  assert.equal(two.status, 'rejected');
  assert.deepEqual([lamp, ac].map(id => app.registry.getState(id)), before);
  assert.equal((await ctx.summary()).events[0].name, '回家（撤销）');
});

test('撤销跳过后续调整过的整台设备，改回原值也不会覆盖，其余设备照常恢复', async t => {
  const ctx = await household(t);
  const { app, admin } = ctx;
  const params = await reversible(ctx);
  for (const value of [42,80]) await admin('control.set', { deviceId: lamp, capability: 'brightness', value });
  const undo = await admin('scene.undo', params);
  assert.equal(undo.ok, false);
  assert.equal(undo.results.find(r => r.action === lamp + '.switch').reason, 'changed');
  assert.equal(app.registry.getState(lamp).switch, true);
  assert.equal(app.registry.getState(ac).switch, false);
});

test('撤销与场景补做互斥，过期不执行，仅恢复成功设备', async t => {
  const ctx = await household(t);
  const { app, admin, elapse } = ctx;
  const params = await partialHome(ctx);
  app.sim.setAvailability(ac, true);
  assert.equal((await admin('scene.undo', params)).ok, true);
  await assert.rejects(admin('scene.retry', params), invalid);
  const expired = await reversible(ctx);
  elapse(60_000);
  await assert.rejects(admin('scene.undo', expired), invalid);
  assert.equal(app.registry.getState(lamp).switch, true);
});

test('撤销跳过离线设备，亮度联动开灯时也恢复原开关', async t => {
  const ctx = await household(t);
  const { app, admin } = ctx;
  const params = await reversible(ctx);
  app.sim.setAvailability(ac, false);
  const undo = await admin('scene.undo', params);
  assert.ok(undo.results.some(r => r.reason === 'offline'));
  assert.equal(app.registry.getState(lamp).switch, false);
  // Model the LAN simulator, where changing brightness also powers on the lamp.
  const apply = app.sim.set.bind(app.sim);
  app.sim.set = async (id, key, value) => {
    await apply(id, key, value);
    if (id === lamp && key === 'brightness') await apply(id, 'switch', true);
  };
  app.scenes.save({ id: 'dim', name: '调光', actions: [{ deviceId: lamp, capability: 'brightness', value: 40 }] });
  const dim = await admin('scene.run', { sceneId: 'dim' });
  assert.equal(dim.undoCount, 2);
  assert.equal((await admin('scene.undo', { sceneId: 'dim', executionId: dim.undoId })).ok, true);
  assert.equal(app.registry.getState(lamp).switch, false);
});
