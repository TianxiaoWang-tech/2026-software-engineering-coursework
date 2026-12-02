/**
 * tests/permissions.test.mjs
 * 管理员 / 普通用户 ACL、成员管理、会话吊销。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const silent = createLogger({ level: 'silent' });

async function makeStack() {
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  return { app, api };
}

async function login(api, name, password) {
  const res = await api.call({ method: 'auth.login', params: { name, password } });
  return res.data.token;
}

test('acl: 管理员可隐藏设备、限制普通用户控制能力', async () => {
  const { app, api } = await makeStack();
  try {
    const admin = await login(api, 'admin', 'admin12345');
    const before = await api.call({ method: 'device.list', token: admin });
    assert.ok(before.data.devices.some((d) => d.id === 'sim-light-living'));

    await api.call({
      method: 'device.acl.set',
      token: admin,
      params: { deviceId: 'sim-light-living', visibleToMembers: false },
    });
    await api.call({
      method: 'device.acl.set',
      token: admin,
      params: { deviceId: 'sim-light-bedroom', visibleToMembers: true, memberControls: ['switch'] },
    });

    const member = await login(api, 'member', 'member12345');
    const list = await api.call({ method: 'device.list', token: member });
    assert.equal(list.data.devices.some((d) => d.id === 'sim-light-living'), false);
    assert.equal(list.data.states['sim-light-living'], undefined);

    const bedroom = list.data.devices.find((d) => d.id === 'sim-light-bedroom');
    assert.ok(bedroom);
    assert.equal(bedroom.capabilities.find((c) => c.kind === 'switch').allowed, true);
    assert.equal(bedroom.capabilities.find((c) => c.kind === 'brightness').allowed, false);

    await assert.rejects(
      () => api.call({
        method: 'control.set',
        token: member,
        params: { deviceId: 'sim-light-bedroom', capability: 'brightness', value: 20 },
      }),
      (e) => e.code === 'FORBIDDEN',
    );

    const ok = await api.call({
      method: 'control.set',
      token: member,
      params: { deviceId: 'sim-light-bedroom', capability: 'switch', value: true },
    });
    assert.equal(ok.ok, true);
  } finally {
    await app.stop();
  }
});

test('acl: 自动化默认对普通用户可见但不可运行，管理员可逐条开放', async () => {
  const { app, api } = await makeStack();
  try {
    const admin = await login(api, 'admin', 'admin12345');
    await api.call({
      method: 'automation.save',
      token: admin,
      params: {
        automation: {
          id: 'auto-acl-test',
          name: 'ACL 测试自动化',
          trigger: { kind: 'manual' },
          conditions: [],
          actions: [{ deviceId: 'sim-light-living', capability: 'switch', value: true }],
          enabled: true,
        },
      },
    });

    const member = await login(api, 'member', 'member12345');
    const memberList = await api.call({ method: 'automation.list', token: member });
    const visible = memberList.data.automations.find((a) => a.id === 'auto-acl-test');
    assert.ok(visible);
    assert.equal(visible.allowedToRun, false);

    await assert.rejects(
      () => api.call({ method: 'automation.run', token: member, params: { automationId: 'auto-acl-test' } }),
      (e) => e.code === 'FORBIDDEN' && e.message.startsWith('权限不足'),
    );

    await assert.rejects(
      () => api.call({
        method: 'automation.acl.set',
        token: member,
        params: { automationId: 'auto-acl-test', visibleToMembers: true, runnableByMembers: true },
      }),
      (e) => e.code === 'FORBIDDEN',
    );

    const acl = await api.call({
      method: 'automation.acl.set',
      token: admin,
      params: { automationId: 'auto-acl-test', visibleToMembers: true, runnableByMembers: true },
    });
    assert.equal(acl.data.acl.runnableByMembers, true);

    const run = await api.call({ method: 'automation.run', token: member, params: { automationId: 'auto-acl-test' } });
    assert.equal(run.ok, true);

    await api.call({
      method: 'automation.acl.set',
      token: admin,
      params: { automationId: 'auto-acl-test', visibleToMembers: false },
    });
    const hiddenList = await api.call({ method: 'automation.list', token: member });
    assert.equal(hiddenList.data.automations.some((a) => a.id === 'auto-acl-test'), false);

    const adminList = await api.call({ method: 'automation.list', token: admin });
    const adminView = adminList.data.automations.find((a) => a.id === 'auto-acl-test');
    assert.equal(adminView.acl.visibleToMembers, false);
  } finally {
    await app.stop();
  }
});

test('acl: 访客始终只读，不能借用普通用户的设备/场景/自动化权限', async () => {
  const { app, api } = await makeStack();
  try {
    const guest = await login(api, 'guest', 'guest12345');
    const list = await api.call({ method: 'device.list', token: guest });
    const light = list.data.devices.find((d) => d.id === 'sim-light-living');
    assert.ok(light);
    for (const cap of light.capabilities.filter((c) => c.writable)) {
      assert.equal(cap.allowed, false);
    }

    await assert.rejects(
      () => api.call({
        method: 'control.set',
        token: guest,
        params: { deviceId: 'sim-light-living', capability: 'switch', value: true },
      }),
      (e) => e.code === 'FORBIDDEN' && e.message.includes('访客'),
    );

    const automations = await api.call({ method: 'automation.list', token: guest });
    for (const automation of automations.data.automations) {
      assert.equal(automation.allowedToRun, false);
    }
    const scenes = await api.call({ method: 'scene.list', token: guest });
    for (const scene of scenes.data.scenes) {
      assert.equal(scene.allowedToRun, false);
    }
  } finally {
    await app.stop();
  }
});

test('acl: 管理员可一键恢复设备默认权限', async () => {
  const { app, api } = await makeStack();
  try {
    const admin = await login(api, 'admin', 'admin12345');
    await api.call({
      method: 'device.acl.set',
      token: admin,
      params: { deviceId: 'sim-light-bedroom', visibleToMembers: true, memberControls: ['switch'] },
    });

    const member = await login(api, 'member', 'member12345');
    await assert.rejects(
      () => api.call({
        method: 'control.set',
        token: member,
        params: { deviceId: 'sim-light-bedroom', capability: 'brightness', value: 20 },
      }),
      (e) => e.code === 'FORBIDDEN',
    );

    await assert.rejects(
      () => api.call({ method: 'device.acl.reset', token: member, params: { deviceId: 'sim-light-bedroom' } }),
      (e) => e.code === 'FORBIDDEN',
    );

    const reset = await api.call({ method: 'device.acl.reset', token: admin, params: { deviceId: 'sim-light-bedroom' } });
    assert.equal(reset.data.acl.visibleToMembers, true);
    assert.ok(reset.data.acl.memberControls.includes('brightness'));
    assert.ok(reset.data.acl.memberControls.includes('switch'));

    const list = await api.call({ method: 'device.list', token: member });
    const bedroom = list.data.devices.find((d) => d.id === 'sim-light-bedroom');
    assert.equal(bedroom.capabilities.find((c) => c.kind === 'brightness').allowed, true);

    const ok = await api.call({
      method: 'control.set',
      token: member,
      params: { deviceId: 'sim-light-bedroom', capability: 'brightness', value: 20 },
    });
    assert.equal(ok.ok, true);
  } finally {
    await app.stop();
  }
});

test('acl: 普通用户不能修改 ACL，也不能看到被隐藏的设置项', async () => {
  const { app, api } = await makeStack();
  try {
    const member = await login(api, 'member', 'member12345');
    await assert.rejects(
      () => api.call({ method: 'device.acl.set', token: member, params: { deviceId: 'sim-light-living', visibleToMembers: false } }),
      (e) => e.code === 'FORBIDDEN',
    );

    // 现有仿真灯没有 setting 能力；用 LanDriver 的模拟灯验证设置项过滤。
    const { createSimulatorServer } = await import('../simulator/server.mjs');
    const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'device', deviceType: 'light' });
    const info = await sim.listen();
    try {
      const admin = await login(api, 'admin', 'admin12345');
      await api.call({ method: 'gateway.add', token: admin, params: { endpoint: `http://127.0.0.1:${info.port}` } });
      const list = await api.call({ method: 'device.list', token: member });
      const light = list.data.devices.find((d) => d.name === '客厅智能灯');
      assert.ok(light);
      assert.equal(light.capabilities.some((c) => c.kind === 'power_on_state'), false);
      assert.equal(list.data.states[light.id].power_on_state, undefined);

      await assert.rejects(
        () => api.call({
          method: 'control.set',
          token: member,
          params: { deviceId: light.id, capability: 'power_on_state', value: 'off' },
        }),
        (e) => e.code === 'FORBIDDEN',
      );
    } finally {
      await sim.close();
    }
  } finally {
    await app.stop();
  }
});

test('members: 创建、改角色、重置密码与会话吊销', async () => {
  const { app, api } = await makeStack();
  try {
    const admin = await login(api, 'admin', 'admin12345');
    const created = await api.call({
      method: 'member.create',
      token: admin,
      params: { name: 'alice', password: 'alice12345', role: 'member', displayName: 'Alice' },
    });
    assert.equal(created.data.member.role, 'member');
    assert.equal(created.data.member.passwordHash, undefined);

    const aliceToken = await login(api, 'alice', 'alice12345');
    await assert.rejects(
      () => api.call({ method: 'member.list', token: aliceToken }),
      (e) => e.code === 'FORBIDDEN',
    );

    await api.call({
      method: 'member.update',
      token: admin,
      params: { userId: created.data.member.id, role: 'admin' },
    });
    // 角色变更会吊销旧会话，必须重新登录
    await assert.rejects(
      () => api.call({ method: 'auth.me', token: aliceToken }),
      (e) => e.code === 'UNAUTHORIZED',
    );
    const aliceAdminToken = await login(api, 'alice', 'alice12345');
    const members = await api.call({ method: 'member.list', token: aliceAdminToken });
    assert.ok(members.data.members.some((m) => m.name === 'alice'));

    await api.call({
      method: 'member.resetPassword',
      token: admin,
      params: { userId: created.data.member.id, password: 'alice99999' },
    });
    await assert.rejects(
      () => api.call({ method: 'auth.me', token: aliceAdminToken }),
      (e) => e.code === 'UNAUTHORIZED',
    );
    const newToken = await login(api, 'alice', 'alice99999');
    const me = await api.call({ method: 'auth.me', token: newToken });
    assert.equal(me.data.user.name, 'alice');
    assert.equal(me.data.user.role, 'admin');
  } finally {
    await app.stop();
  }
});

test('members: 新建成员可选择访客角色', async () => {
  const { app, api } = await makeStack();
  try {
    const admin = await login(api, 'admin', 'admin12345');
    const created = await api.call({
      method: 'member.create',
      token: admin,
      params: { name: 'carol', password: 'carol12345', role: 'guest', displayName: 'Carol' },
    });
    assert.equal(created.data.member.role, 'guest');

    const carol = await login(api, 'carol', 'carol12345');
    const me = await api.call({ method: 'auth.me', token: carol });
    assert.equal(me.data.user.role, 'guest');

    const list = await api.call({ method: 'device.list', token: carol });
    const light = list.data.devices.find((d) => d.id === 'sim-light-living');
    assert.ok(light);
    assert.equal(light.capabilities.find((c) => c.kind === 'switch').allowed, false);

    await assert.rejects(
      () => api.call({
        method: 'control.set',
        token: carol,
        params: { deviceId: 'sim-light-living', capability: 'switch', value: true },
      }),
      (e) => e.code === 'FORBIDDEN' && e.message.includes('访客'),
    );
  } finally {
    await app.stop();
  }
});

test('members: 不能删除自己，也不能删除最后一个管理员', async () => {
  const { app, api } = await makeStack();
  try {
    const admin = await login(api, 'admin', 'admin12345');
    const me = await api.call({ method: 'auth.me', token: admin });
    await assert.rejects(
      () => api.call({ method: 'member.delete', token: admin, params: { userId: me.data.user.id } }),
      (e) => e.code === 'FORBIDDEN',
    );

    // 把唯一另一个管理员降级后，admin 仍是最后一个管理员，不能降级。
    const member = app.users.getByName('member');
    await api.call({ method: 'member.update', token: admin, params: { userId: member.id, role: 'admin' } });
    await api.call({ method: 'member.delete', token: admin, params: { userId: member.id } });
    await assert.rejects(
      () => api.call({ method: 'member.update', token: admin, params: { userId: me.data.user.id, role: 'member' } }),
      (e) => e.code === 'FORBIDDEN',
    );
  } finally {
    await app.stop();
  }
});
