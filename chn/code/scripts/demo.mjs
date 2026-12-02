/**
 * scripts/demo.mjs
 * 一键演示脚本：启动完整栈（Broker + 仿真设备 + 网关 + 加密 WS），
 * 按四大中心跑一遍真实链路，并打印每步耗时与结果。
 *
 * 用途：答辩演示、录屏脚本、回归冒烟测试。
 * 运行：node scripts/demo.mjs
 */

import path from 'node:path';
import os from 'node:os';
import assert from 'node:assert/strict';
import { mkdtemp, rm, rmdir } from 'node:fs/promises';
import { setTimeout as delay } from 'node:timers/promises';
import { MqttBroker } from '../gateway/drivers/mqtt/broker.mjs';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { GatewayWsServer } from '../gateway/services/ws.mjs';
import { GatewayClient } from '../gateway/services/ws-client.mjs';
import { DeviceSimulator, demoDevices } from '../simulators/devices.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const logger = createLogger({ level: 'warn' });
const line = (s = '') => console.log(s);
const step = (n, title) => line(`\n[${String(n).padStart(2, '0')}] ${title}`);
const ok = (msg) => line(`     ✔ ${msg}`);

async function readback(check) {
  for (let attempt = 0; attempt < 40; attempt += 1) {
    if (check()) return;
    await delay(25);
  }
  throw new Error('设备状态未在演示时限内确认');
}

async function request(client, method, params) {
  const result = await client.request(method, params);
  assert.equal(result.ok, true, result.message);
  assert.notEqual(result.data?.ok, false, result.data?.message);
  return result;
}

async function main(dataDir, cleanup) {
  const broker = new MqttBroker({ port: 0, logger });
  cleanup.push(() => broker.close());
  const { port: brokerPort } = await broker.listen();

  const sim = new DeviceSimulator({ port: brokerPort, devices: demoDevices(), logger });
  cleanup.push(() => sim.stop());
  await sim.start();

  const app = new GatewayApp({
    logger,
    config: {
      mqtt: { enabled: true, host: '127.0.0.1', port: brokerPort },
      // 演示用临时密钥库，避免与开发环境的密钥库口令冲突
      keystore: { file: path.join(dataDir, 'keys.json'), passphrase: 'demo-passphrase' },
    },
  });
  cleanup.push(() => app.stop());
  await app.start({ withMqtt: true });

  const api = new ApiService({ app });
  const ws = new GatewayWsServer({ api, app, logger, port: 0 });
  cleanup.push(() => ws.close());
  const { port: wsPort } = await ws.listen();

  line('═'.repeat(64));
  line(' 基于 OpenHarmony 的家居设备控制系统 · 端到端演示');
  line('═'.repeat(64));

  const client = new GatewayClient({ port: wsPort, logger });
  cleanup.push(() => client.close());
  await client.connect();

  step(1, '加密链路与密钥协商（ECDH + AES-256-GCM）');
  const hello = await request(client, 'system.hello');
  ok(`网关 ${hello.data.gatewayId} v${hello.data.version}`);
  ok(`密钥指纹 ${hello.data.keyFingerprint}`);
  ok('后续报文全部为密文信封（nonce + AEAD）');

  step(2, '登录与权限');
  const login = await client.login('admin', 'admin12345');
  assert.equal(login.data?.role, 'admin', login.message);
  ok(`登录成功，角色 ${login.data.role}`);
  const guest = new GatewayClient({ port: wsPort, logger });
  cleanup.push(() => guest.close());
  await guest.connect();
  const guestLogin = await guest.login('guest', 'guest12345');
  assert.equal(guestLogin.data?.role, 'guest', guestLogin.message);
  const denied = await guest.request('control.set', { deviceId: 'sim-light-living', capability: 'switch', value: true });
  assert.equal(denied.code, 'FORBIDDEN');
  ok(`访客越权被拒：${denied.code} ${denied.message}`);
  await request(guest, 'auth.logout');
  guest.close();

  step(3, '照明中心（远程 + 人体感应）');
  const list = await request(client, 'device.list');
  ok(`设备 ${list.data.devices.length} 台 / 区域 ${list.data.areas.length} 个`);
  await request(client, 'control.set', { deviceId: 'sim-light-living', capability: 'switch', value: true });
  await request(client, 'control.set', { deviceId: 'sim-light-living', capability: 'brightness', value: 40 });
  await readback(() => app.registry.getState('sim-light-living').switch === true
    && app.registry.getState('sim-light-living').brightness === 40);
  ok('客厅主灯 已开启，亮度 40%');

  app.lighting.config.nightRange = ['00:00', '23:59'];
  app.sim.triggerMotion('sim-motion-corridor', { lux: 20 });
  await readback(() => app.registry.getState('sim-light-corridor').switch === true);
  ok(`走廊人体感应 → 走廊灯自动点亮（亮度 ${app.registry.getState('sim-light-corridor').brightness}%，夜间模式）`);

  step(4, '温湿度控制中心（三品牌兼容）');
  const brands = [
    ['ac-gree-living', '格力', 'cool', 24],
    ['ac-midea-bedroom', '美的', 'heat', 22],
    ['ac-haier-study', '海尔', 'fan', 25],
  ];
  for (const [deviceId, label, mode, temp] of brands) {
    await request(client, 'control.set', { deviceId, capability: 'switch', value: true });
    await request(client, 'control.set', { deviceId, capability: 'hvac_mode', value: mode });
    await request(client, 'control.set', { deviceId, capability: 'target_temp', value: temp });
    const code = app.climate.lastVendorCode.get(`${deviceId}#hvac_mode`);
    assert.ok(code, `缺少 ${label} 空调品牌映射`);
    ok(`${label}：模式 ${mode} / ${temp}℃ → 品牌码值 ${code}`);
  }
  const haierDry = await client.request('control.set', { deviceId: 'ac-haier-study', capability: 'hvac_mode', value: 'dry' });
  assert.equal(haierDry.code, 'UNSUPPORTED');
  ok(`海尔不支持除湿，被拒：${haierDry.code} ${haierDry.message}`);

  step(5, '智能门禁（二次确认 + 留痕）');
  const wrong = await client.request('access.open', { deviceId: 'sim-lock-front', confirm: '0000' });
  assert.equal(wrong.code, 'FORBIDDEN');
  ok(`错误口令被拒：${wrong.code}`);
  const opened = await request(client, 'access.open', { deviceId: 'sim-lock-front', confirm: '2468' });
  ok(`远程开门成功，记录号 ${opened.data.logId}`);
  const logs = await request(client, 'access.logs', { limit: 3 });
  assert.equal(logs.data.logs[0]?.id, opened.data.logId);
  ok(`开锁记录 ${logs.data.logs.length} 条，最近一条：${logs.data.logs[0].note} / ${logs.data.logs[0].result}`);

  step(6, '场景一键执行');
  const scene = await request(client, 'scene.run', { sceneId: 'scene-home' });
  assert.ok(scene.data.results.length > 0 && scene.data.results.every((result) => result.ok));
  ok(`"回家"场景执行完成，${scene.data.elapsedMs} ms，动作 ${scene.data.results.length} 个全部成功`);

  step(7, 'MQTT 设备接入（独立 TCP 链路）');
  const mqttDevices = app.registry.listDevices().filter((d) => d.protocol === 'mqtt');
  assert.ok(mqttDevices.some((device) => device.id === 'mqtt-sensor-1'));
  ok(`经 MQTT 接入 ${mqttDevices.length} 台：${mqttDevices.map((d) => d.name).join('、')}`);
  sim.publishSensor('mqtt-sensor-1', { temperature: 28.6, humidity: 48 });
  await readback(() => app.registry.getState('mqtt-sensor-1').temperature === 28.6);
  ok(`传感器上报 28.6℃ 已入库：${app.registry.getState('mqtt-sensor-1').temperature}℃`);

  step(8, '系统自检');
  const check = await request(client, 'ops.selfCheck');
  assert.ok(check.data.checks.every((item) => item.ok));
  for (const c of check.data.checks) ok(`${c.name}：${c.detail}`);

  line('\n' + '─'.repeat(64));
  line(`演示结束：设备 ${app.registry.listDevices().length} 台，审计 ${app.audit.length} 条，事件 ${app.bus.emitted.length} 个`);
  line('─'.repeat(64) + '\n');

}

const dataDir = await mkdtemp(path.join(os.tmpdir(), 'a9-demo-'));
const cleanup = [
  () => rmdir(dataDir),
  () => rm(path.join(dataDir, 'keys.json'), { force: true }),
];
try {
  await main(dataDir, cleanup);
} catch (err) {
  console.error('演示失败:', err);
  process.exitCode = 1;
} finally {
  for (const operation of cleanup.reverse()) {
    try {
      await operation();
    } catch (err) {
      console.error('演示资源清理失败:', err.message);
      process.exitCode = 1;
    }
  }
}
