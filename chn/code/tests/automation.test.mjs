/**
 * tests/automation.test.mjs
 * 自动化：定时/立即执行两种触发方式，以及手动运行。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const silent = createLogger({ level: 'silent' });
const delay = (ms) => new Promise((r) => setTimeout(r, ms));

test('automation: 自动化开门会写入开锁记录', async () => {
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    await api.call({
      method: 'automation.save',
      token,
      params: {
        automation: {
          id: 'auto-lock-log-test',
          name: '自动迎宾',
          trigger: { kind: 'manual' },
          conditions: [],
          actions: [{ deviceId: 'sim-lock-front', capability: 'lock', value: true }],
          enabled: true,
        },
      },
    });
    const pushed = [];
    app.bus.on('access_logged', (event) => pushed.push(event.data));

    const run = await api.call({ method: 'automation.run', token, params: { automationId: 'auto-lock-log-test' } });
    assert.equal(run.ok, true);

    const log = app.access.listLogs().find((item) => item.method === 'automation');
    assert.ok(log);
    assert.match(log.note, /自动迎宾/);
    assert.ok(pushed.some((item) => item.method === 'automation' && item.deviceId === 'sim-lock-front'));
  } finally {
    await app.stop();
  }
});

test('automation: 可按 id 修改已有自动化', async () => {
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    const base = {
      id: 'auto-edit-test',
      name: '编辑前',
      trigger: { kind: 'time', at: '21:00' },
      conditions: [],
      actions: [{ deviceId: 'sim-light-living', capability: 'switch', value: true }],
      enabled: true,
    };
    await api.call({ method: 'automation.save', token, params: { automation: base } });

    await api.call({
      method: 'automation.save',
      token,
      params: {
        automation: {
          ...base,
          name: '编辑后',
          trigger: { kind: 'manual' },
          actions: [
            { deviceId: 'sim-light-living', capability: 'switch', value: false },
            { deviceId: 'sim-light-bedroom', capability: 'brightness', value: 42 },
          ],
          enabled: false,
        },
      },
    });

    const list = await api.call({ method: 'automation.list', token });
    const records = list.data.automations.filter((a) => a.id === 'auto-edit-test');
    assert.equal(records.length, 1);
    assert.equal(records[0].name, '编辑后');
    assert.equal(records[0].trigger.kind, 'manual');
    assert.equal(records[0].enabled, false);
    assert.equal(records[0].actions.length, 2);
  } finally {
    await app.stop();
  }
});

test('automation: 立即执行会按顺序执行动作', async () => {
  const app = new GatewayApp({ logger: silent });
  await app.start({ withMqtt: false });
  const api = new ApiService({ app });
  try {
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;
    const saved = await api.call({
      method: 'automation.save',
      token,
      params: {
        automation: {
          id: 'auto-immediate-test',
          name: '立即执行测试',
          trigger: { kind: 'manual' },
          conditions: [],
          actions: [
            { deviceId: 'sim-light-living', capability: 'switch', value: true },
            { deviceId: 'sim-light-bedroom', capability: 'brightness', value: 35 },
          ],
          enabled: true,
        },
      },
    });
    assert.equal(saved.ok, true);

    const run = await api.call({ method: 'automation.run', token, params: { automationId: 'auto-immediate-test' } });
    assert.equal(run.ok, true);
    assert.equal(run.data.results.length, 2);
    await delay(60);
    assert.equal(app.registry.getState('sim-light-living').switch, true);
    assert.equal(app.registry.getState('sim-light-bedroom').brightness, 35);
  } finally {
    await app.stop();
  }
});
