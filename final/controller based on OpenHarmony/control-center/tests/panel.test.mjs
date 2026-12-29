import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setTimeout as delay } from 'node:timers/promises';
import { GatewayApp } from '../gateway/app.mjs';
import { createLogger } from '../gateway/core/log.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLocalPanel } from '../gateway/services/panel.mjs';

test('panel: 仅本机请求可登录并按角色和 PIN 操作设备', async () => {
  const app = new GatewayApp({ logger: createLogger({ level: 'silent' }) });
  const panel = createLocalPanel({ api: new ApiService({ app }), port: 0 });
  try {
    await app.start();
    const url = await panel.listen();
    assert.equal(new URL(url).hostname, '127.0.0.1');
    assert.match(await (await fetch(url)).text(), /本地控制面板/);
    const call = async (method, params = {}, token, origin = url) => {
      const response = await fetch(`${url}/api`, {
        method: 'POST',
        headers: { origin, 'content-type': 'application/json', ...(token ? { authorization: `Bearer ${token}` } : {}) },
        body: JSON.stringify({ method, params }),
      });
      return response.json();
    };

    assert.equal((await call('device.list', {}, undefined, 'http://example.invalid')).code, 'FORBIDDEN');
    assert.equal((await call('device.list')).code, 'UNAUTHORIZED');
    const guest = await call('auth.login', { name: 'guest', password: 'guest12345' });
    const light = { deviceId: 'sim-light-living', capability: 'switch', value: true };
    assert.equal((await call('control.set', light, guest.data.token)).code, 'FORBIDDEN');
    assert.equal((await call('auth.logout', {}, guest.data.token)).ok, true);
    assert.equal((await call('device.list', {}, guest.data.token)).code, 'UNAUTHORIZED');
    const admin = await call('auth.login', { name: 'admin', password: 'admin12345' });
    const token = admin.data.token;
    const scenes = await call('scene.list', {}, token);
    assert.ok(scenes.data.scenes.some((scene) => scene.id === 'scene-home'));
    const sceneRun = await call('scene.run', { sceneId: 'scene-home' }, token);
    assert.ok(sceneRun.data.results.length > 0 && sceneRun.data.results.every((result) => result.ok));
    assert.equal((await call('control.set', light, token)).ok, true);
    let observed = false;
    for (let attempt = 0; attempt < 40 && !observed; attempt += 1) {
      observed = (await call('device.list', {}, token)).data.states[light.deviceId].switch;
      if (!observed) await delay(25);
    }
    assert.equal(observed, true, '设备应在回执后上报实际状态');
    assert.equal((await call('access.open', { deviceId: 'sim-lock-front', confirm: '0000' }, token)).code, 'FORBIDDEN');
    assert.equal((await call('access.open', { deviceId: 'sim-lock-front', confirm: '2468' }, token)).ok, true);
    assert.equal((await call('auth.logout', {}, token)).ok, true);
    assert.equal((await call('device.list', {}, token)).code, 'UNAUTHORIZED');
  } finally {
    await panel.close();
    await app.stop();
  }
});
