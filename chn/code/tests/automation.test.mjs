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
