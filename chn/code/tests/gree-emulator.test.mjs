/**
 * tests/gree-emulator.test.mjs
 * 真实开源协议链路验证：
 *   greeclimate 自带的 gree_emulator（UDP 7000 模拟格力空调，真实协议帧/加密）
 *   ← greeclimate 协议库（Python protocol-host + adapters/gree.py）
 *   ← Node ProtocolDriver
 *   ← 中心网关 Registry / ACL / API。
 *
 * 未安装 greeclimate 时自动跳过。
 */

import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { createLogger } from '../gateway/core/log.mjs';
import { resolvePython } from '../gateway/drivers/protocol/driver.mjs';

const silent = createLogger({ level: 'silent' });
const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
const PYTHON = resolvePython();

function pythonHas(module) {
  try {
    const probe = spawnSync(PYTHON, ['-c', `import ${module}`], {
      stdio: 'ignore',
      timeout: 5000,
      windowsHide: true,
    });
    return probe.status === 0;
  } catch {
    return false;
  }
}

const READY = pythonHas('greeclimate') && pythonHas('gree_emulator');
const SIMULATOR_SCRIPT = fileURLToPath(new URL('../simulator/vendor-gree.mjs', import.meta.url));
const CODE_ROOT = fileURLToPath(new URL('..', import.meta.url));

// 留出 127.0.0.1:7000 给现场演示，测试只控制独立的模拟设备。
const TEST_HOST = '127.0.0.2';

function startEmulator(config) {
  // Windows 强制停止 Node 包装进程不会自动结束 Python 子进程。
  const windows = process.platform === 'win32';
  const child = spawn(
    windows ? PYTHON : process.execPath,
    windows ? ['-u', '-m', 'gree_emulator', '--config', config] : [SIMULATOR_SCRIPT, '--config', config],
    { cwd: CODE_ROOT, stdio: ['ignore', 'pipe', 'pipe'], windowsHide: true },
  );
  let stdout = '';
  let stderr = '';
  child.stdout.setEncoding('utf8');
  child.stderr.setEncoding('utf8');
  const ready = new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(new Error(`gree_emulator 启动超时\n${stdout}\n${stderr}`)), 8000);
    child.stdout.on('data', (chunk) => {
      stdout += chunk;
      if (stdout.includes('Listening on') && stdout.includes('gree-bedroom')) {
        clearTimeout(timer);
        resolve(stdout);
      }
    });
    child.stderr.on('data', (chunk) => { stderr += chunk; });
    child.once('error', (err) => { clearTimeout(timer); reject(err); });
    child.once('exit', (code) => {
      if (!stdout.includes('Listening on')) {
        clearTimeout(timer);
        reject(new Error(`gree_emulator 提前退出 code=${code}: ${stderr}`));
      }
    });
  });
  return { child, ready };
}

async function stopProcess(child) {
  if (!child || child.exitCode !== null) return;
  const exited = new Promise((resolve) => child.once('exit', resolve));
  try { child.kill(); } catch { /* ignore */ }
  await Promise.race([exited, delay(1000)]);
  if (child.exitCode === null) {
    try { child.kill('SIGKILL'); } catch { /* ignore */ }
  }
}

test('gree-emulator: 发现并控制模拟格力空调（真实协议库）', { skip: !READY }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'gree-test-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const config = join(dir, 'emulator.json');
  const defaults = JSON.parse(await readFile(join(CODE_ROOT, 'simulator/vendor-gree.config.json'), 'utf8'));
  await writeFile(config, JSON.stringify({ ...defaults, listen: TEST_HOST }));
  const emulator = startEmulator(config);
  let app = null;
  try {
    const banner = await emulator.ready;
    assert.ok(banner.includes(`Listening on ${TEST_HOST}:7000`));
    assert.match(banner, /gree-living/);
    assert.match(banner, /gree-bedroom/);

    app = new GatewayApp({ logger: silent, config: { simDriver: false } });
    await app.start({ withMqtt: false });
    const api = new ApiService({ app });
    const login = await api.call({ method: 'auth.login', params: { name: 'admin', password: 'admin12345' } });
    const token = login.data.token;

    const added = await api.call({
      method: 'gateway.add',
      token,
      params: {
        type: 'gree',
        name: '格力协议模拟网关',
        config: {
          host: TEST_HOST,
          discoveryTimeoutSec: 1.5,
          pollIntervalSec: 5,
          bindTimeoutSec: 1,
        },
      },
    });
    const gateway = added.data.gateway;
    assert.equal(gateway.type, 'gree');
    assert.equal(gateway.protocol, 'lan');
    assert.equal(gateway.deviceCount, 2);
    assert.equal(gateway.deviceIds.length, 2);
    assert.ok(gateway.deviceIds.every((id) => id.startsWith('gree:')));

    const list = await api.call({ method: 'device.list', token });
    const acs = list.data.devices.filter((d) => d.driver.startsWith('gree:'));
    assert.equal(acs.length, 2);
    assert.equal(acs.every((d) => d.category === 'ac' && d.brand === 'gree'), true);
    assert.ok(acs.every((d) => d.vendorRef.protocolDriver === 'gree'));
    assert.ok(acs.every((d) => d.name === '客厅格力空调' || d.name === '主卧格力空调'));
    assert.ok(acs[0].capabilities.some((c) => c.kind === 'target_temp'));
    assert.ok(acs[0].capabilities.some((c) => c.kind === 'temperature' && !c.writable));
    assert.equal(typeof list.data.states[acs[0].id].target_temp, 'number');

    // 管理员只选择其中一台设备接入，另一台应从 Registry 移除。
    const living = acs.find((d) => d.name === '客厅格力空调');
    const bedroom = acs.find((d) => d.name === '主卧格力空调');
    assert.ok(living && bedroom);
    const target = living.id;
    const other = bedroom.id;
    const selected = await api.call({
      method: 'gateway.selectDevices',
      token,
      params: { gatewayId: gateway.id, deviceIds: [target] },
    });
    assert.equal(selected.data.gateway.deviceCount, 1);
    assert.equal(app.registry.hasDevice(target), true);
    assert.equal(app.registry.hasDevice(other), false);

    const profile = await api.call({
      method: 'climate.profile',
      token,
      params: { deviceId: target },
    });
    assert.ok(profile.data.modes.includes('cool'));
    assert.ok(profile.data.fanSpeeds.includes('medium_high'));
    assert.equal(profile.data.minTemp, 16);
    assert.equal(profile.data.maxTemp, 30);

    await api.call({
      method: 'control.set',
      token,
      params: { deviceId: target, capability: 'switch', value: true },
    });
    await api.call({
      method: 'control.set',
      token,
      params: { deviceId: target, capability: 'hvac_mode', value: 'cool' },
    });
    await api.call({
      method: 'control.set',
      token,
      params: { deviceId: target, capability: 'target_temp', value: 23 },
    });
    await api.call({
      method: 'control.set',
      token,
      params: { deviceId: target, capability: 'fan_speed', value: 'high' },
    });
    await api.call({
      method: 'control.set',
      token,
      params: { deviceId: target, capability: 'swing', value: true },
    });
    await delay(150);

    const state = app.registry.getState(target);
    assert.equal(state.switch, true);
    assert.equal(state.hvac_mode, 'cool');
    assert.equal(state.target_temp, 23);
    assert.equal(state.fan_speed, 'high');
    assert.equal(state.swing, true);

    // TTL 补偿读走真实 greeclimate update_state 往返。
    app.registry.staleMs = -1;
    const repairsBefore = app.metrics.readRepairs;
    app.readRepair();
    await delay(500);
    assert.ok(app.metrics.readRepairs > repairsBefore);
    assert.equal(app.registry.getState(target).target_temp, 23);

    const driver = app.gateways.get(gateway.id).driver;
    await api.call({ method: 'gateway.remove', token, params: { gatewayId: gateway.id } });
    await delay(150);
    assert.equal(app.registry.hasDevice(target), false);
    assert.equal(driver.proc, null);
  } finally {
    if (app) await app.stop();
    await stopProcess(emulator.child);
  }
});
