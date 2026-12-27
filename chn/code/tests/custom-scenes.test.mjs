import test from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';

const lamp = 'sim-light-living';
const ac = 'ac-gree-living';
const lightOn = { deviceId: lamp, capability: 'switch', value: true };
const scene = {
  name: '晚间阅读', enabled: true,
  actions: [
    lightOn, { deviceId: lamp, capability: 'brightness', value: 42 },
    { deviceId: ac, capability: 'hvac_mode', value: 'cool' },
  ],
};

async function household(t) {
  const dir = await mkdtemp(join(tmpdir(), 'home-scenes-'));
  const config = {
    logLevel: 'silent', persistenceFile: join(dir, 'state.json'),
    keystore: { file: join(dir, 'keys.json'), passphrase: 'scenes-test' },
  };
  let app;
  t.after(async () => {
    await app?.stop();
    await rm(dir, { recursive: true, force: true });
  });
  async function restart() {
    await app?.stop();
    app = new GatewayApp({ config });
    await app.start({ withMqtt: false });
    const api = new ApiService({ app });
    const login = async name => {
      const { data } = await api.call({ method: 'auth.login', params: { name, password: name + '12345' } });
      return async (method, params = {}) => (await api.call({ method, params, token: data.token })).data;
    };
    return { app, admin: await login('admin'), member: await login('member'), guest: await login('guest'), restart };
  }
  return restart();
}

const findScene = async (call, id) => (await call('scene.list')).scenes.find(s => s.id === id);
const denied = { code: 'FORBIDDEN' };

test('自定义场景默认仅管理员可见，分享后按场景和设备双重权限执行', async t => {
  const { admin, member, guest, app } = await household(t);
  const { id } = await admin('scene.save', { scene });
  const args = { sceneId: id };
  const saved = await findScene(admin, id);
  assert.equal(saved.custom, true);
  assert.equal(saved.acl.visibleToMembers, false);
  assert.equal(saved.acl.runnableByMembers, false);
  assert.equal(await findScene(member, id), undefined);
  for (const call of [member, guest]) {
    await assert.rejects(call('scene.save', { scene }), denied);
    await assert.rejects(call('scene.remove', args), denied);
    await assert.rejects(call('scene.run', args), denied);
  }
  const shared = { scene: { ...scene, id }, visibleToMembers: true };
  assert.equal((await admin('scene.save', shared)).id, id);
  assert.equal((await findScene(member, id)).allowedToRun, false);
  await assert.rejects(member('scene.run', args), denied);
  await admin('scene.save', { ...shared, runnableByMembers: true });
  assert.equal((await findScene(member, id)).allowedToRun, true);
  await assert.rejects(guest('scene.run', args), denied);
  assert.equal((await member('scene.run', args)).ok, true);
  assert.equal(app.registry.getState(lamp).brightness, 42);
  await admin('device.acl.set', { deviceId: lamp, memberControls: ['switch'] });
  await assert.rejects(member('scene.run', args), denied);
  await admin('device.acl.set', { deviceId: ac, visibleToMembers: false });
  assert.equal(await findScene(member, id), undefined);
  await admin('scene.save', { ...shared, scene: { ...shared.scene, enabled: false } });
  await assert.rejects(admin('scene.run', args), denied);
});

test('保存自定义场景时只接受受支持的动作，校验失败保留原记录和授权', async t => {
  const { admin, app } = await household(t);
  const { id } = await admin('scene.save', { scene });
  const before = await findScene(admin, id);
  const invalid = { code: 'BAD_PARAMS' };
  app.registry.getDevice(lamp).capabilities.push(
    { kind: 'min_brightness', valueType: 'number', writable: true, role: 'setting' },
    { kind: 'meter', valueType: 'number', writable: false },
  );
  const rejectEdit = patch => assert.rejects(admin('scene.save', { scene: { ...scene, id, ...patch },
    visibleToMembers: true, runnableByMembers: true }), invalid);
  for (const name of ['', '  ', 'A'.repeat(33), '名字\n换行', '回家', null]) await rejectEdit({ name });
  for (const actions of [[], null, [null], Array(13).fill(lightOn), [lightOn, { ...lightOn, value: false }]]) {
    await rejectEdit({ actions });
  }
  for (const [deviceId, capability, value] of [
    ['unknown', 'switch', true], ['sim-lock-front', 'lock', true], ['sim-sensor-living', 'humidity', 35],
    [lamp, 'min_brightness', 1], [lamp, 'meter', 50], [lamp, 'unknown', 1], [lamp, 'switch', 1],
    [lamp, 'brightness', '60'], [lamp, 'brightness', 101], [lamp, 'brightness', NaN],
    [lamp, 'color_temp', 2770], [ac, 'hvac_mode', 'unsupported'],
  ]) await rejectEdit({ actions: [{ deviceId, capability, value }] });
  await rejectEdit({ enabled: 1 });
  await assert.rejects(admin('scene.save', { scene: { ...scene, id }, visibleToMembers: 'yes' }), invalid);
  assert.deepEqual(await findScene(admin, id), before);
  await assert.rejects(admin('scene.save', { scene: { ...scene, id: 'scene-home' } }), denied);
  await assert.rejects(admin('scene.remove', { sceneId: 'scene-home' }), denied);
  await assert.rejects(admin('scene.save', { scene: { ...scene, id: 'new-id' } }), { code: 'NOT_FOUND' });
});

test('重启恢复自定义场景及授权，删除同步清理并写审计记录', async t => {
  const first = await household(t);
  const { id } = await first.admin('scene.save', { scene, visibleToMembers: true, runnableByMembers: true });
  assert.ok(first.app.audit.some(a => a.action === 'scene.save' && a.target === id && a.result === 'success'));
  const second = await first.restart();
  assert.equal((await findScene(second.admin, id)).custom, true);
  assert.equal((await findScene(second.member, id)).allowedToRun, true);
  assert.equal((await second.member('scene.run', { sceneId: id })).ok, true);
  assert.deepEqual(await second.admin('scene.remove', { sceneId: id }), { sceneId: id, removed: true });
  assert.equal(second.app.permissions.sceneAcl.has(id), false);
  assert.ok(second.app.audit.some(a => a.action === 'scene.remove' && a.target === id && a.result === 'success'));
  const third = await second.restart();
  assert.equal(await findScene(third.admin, id), undefined);
  assert.equal(third.app.permissions.sceneAcl.has(id), false);
  await assert.rejects(third.admin('scene.run', { sceneId: id }), { code: 'NOT_FOUND' });
});
