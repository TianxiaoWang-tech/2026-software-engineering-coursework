/**
 * tests/persistence.test.mjs
 * 网关侧持久化：成员、ACL、设备覆盖、自动化在重启后保留。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLogger } from '../gateway/core/log.mjs';
import { createSimulatorServer } from '../simulator/server.mjs';

const silent = createLogger({ level: 'silent' });

async function makeApp(stateFile, keysFile) {
  const app = new GatewayApp({
    logger: silent,
    config: {
      keystore: { file: keysFile, passphrase: 'test-pass' },
      persistenceFile: stateFile,
    },
  });
  await app.start({ withMqtt: false });
  return { app, api: new ApiService({ app }) };
}

async function login(api, name, password) {
  const res = await api.call({ method: 'auth.login', params: { name, password } });
  return res.data.token;
}

test('persistence: 成员/ACL/改名/自动化重启后保留', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'smarthome-state-'));
  const stateFile = path.join(dir, 'state.json');
  const keysFile = path.join(dir, 'keys.json');
  let app1;
  let app2;
  try {
    const first = await makeApp(stateFile, keysFile);
    app1 = first.app;
    const admin = await login(first.api, 'admin', 'admin12345');
    await first.api.call({
      method: 'member.create',
      token: admin,
      params: { name: 'bob', password: 'bob12345', role: 'member', displayName: 'Bob' },
    });
    await first.api.call({
      method: 'device.acl.set',
      token: admin,
      params: { deviceId: 'sim-light-living', visibleToMembers: false },
    });
    await first.api.call({
      method: 'device.rename',
      token: admin,
      params: { deviceId: 'sim-light-bedroom', name: '主卧阅读灯' },
    });
    await first.api.call({
      method: 'automation.save',
      token: admin,
      params: {
        automation: {
          id: 'auto-persist',
          name: '持久化测试',
          trigger: { kind: 'time', at: '21:00' },
          conditions: [],
          actions: [{ deviceId: 'sim-light-bedroom', capability: 'switch', value: false }],
          enabled: true,
        },
      },
    });
    await app1.stop();
    app1 = null;

    const second = await makeApp(stateFile, keysFile);
    app2 = second.app;
    const admin2 = await login(second.api, 'admin', 'admin12345');
    const members = await second.api.call({ method: 'member.list', token: admin2 });
    assert.ok(members.data.members.some((m) => m.name === 'bob'));

    const member = await login(second.api, 'bob', 'bob12345');
    const list = await second.api.call({ method: 'device.list', token: member });
    assert.equal(list.data.devices.some((d) => d.id === 'sim-light-living'), false);
    const bedroom = list.data.devices.find((d) => d.id === 'sim-light-bedroom');
    assert.equal(bedroom.name, '主卧阅读灯');

    const automations = await second.api.call({ method: 'automation.list', token: admin2 });
    assert.ok(automations.data.automations.some((a) => a.id === 'auto-persist'));
  } finally {
    if (app1) await app1.stop();
    if (app2) await app2.stop();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});

test('persistence: 局域网网关配置重启后自动重连', async () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'smarthome-gw-state-'));
  const stateFile = path.join(dir, 'state.json');
  const keysFile = path.join(dir, 'keys.json');
  const sim = createSimulatorServer({ host: '127.0.0.1', port: 0, mode: 'gateway' });
  const info = await sim.listen();
  let app1;
  let app2;
  try {
    const first = await makeApp(stateFile, keysFile);
    app1 = first.app;
    const admin = await login(first.api, 'admin', 'admin12345');
    const added = await first.api.call({
      method: 'gateway.add',
      token: admin,
      params: { endpoint: `http://127.0.0.1:${info.port}`, name: '重启测试网关' },
    });
    await first.api.call({
      method: 'gateway.selectDevices',
      token: admin,
      params: { gatewayId: added.data.gateway.id, deviceIds: ['sim-light-1'] },
    });
    await app1.stop();
    app1 = null;

    const second = await makeApp(stateFile, keysFile);
    app2 = second.app;
    const admin2 = await login(second.api, 'admin', 'admin12345');
    const gateways = await second.api.call({ method: 'gateway.list', token: admin2 });
    assert.equal(gateways.data.gateways.length, 1);
    assert.equal(gateways.data.gateways[0].name, '重启测试网关');
    assert.deepEqual(gateways.data.gateways[0].selectedDeviceIds, ['sim-light-1']);
    const list = await second.api.call({ method: 'device.list', token: admin2 });
    assert.ok(list.data.devices.some((d) => d.id === 'sim-light-1'));
    assert.equal(list.data.devices.some((d) => d.id === 'sim-ac-1'), false);
  } finally {
    if (app1) await app1.stop();
    if (app2) await app2.stop();
    await sim.close();
    fs.rmSync(dir, { recursive: true, force: true });
  }
});
