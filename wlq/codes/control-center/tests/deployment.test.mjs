import assert from 'node:assert/strict';
import { spawn, spawnSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, rm, stat } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { GatewayClient } from '../gateway/services/ws-client.mjs';
import { MqttBroker } from '../gateway/drivers/mqtt/broker.mjs';
import { MqttClient } from '../gateway/drivers/mqtt/client.mjs';
import { DeviceSimulator, demoDevices } from '../simulators/devices.mjs';

const main = fileURLToPath(new URL('../gateway/main.mjs', import.meta.url));
const cleanEnv = Object.fromEntries(Object.entries(process.env).filter(([key]) => !key.startsWith('GATEWAY_')));
const deploymentEnv = {
  ...cleanEnv,
  GATEWAY_ADMIN_PASSWORD: 'test-admin-secret-01',
  GATEWAY_KEYSTORE_PASSPHRASE: 'test-keystore-secret-02',
};

async function startGateway(t, argv, env = cleanEnv) {
  const cwd = await mkdtemp(join(tmpdir(), 'control-center-'));
  const child = spawn(process.execPath, [main, '--port', '0', ...argv], { cwd, env });
  let output = '';
  child.stdout.on('data', (chunk) => { output += chunk; });
  child.stderr.on('data', (chunk) => { output += chunk; });
  const closed = once(child, 'close');
  t.after(async () => {
    child.kill();
    await closed;
    await rm(cwd, { recursive: true, force: true });
  });
  for (let tries = 0; tries < 100; tries += 1) {
    const endpoint = output.match(/WebSocket\s*:\s*(wss?:\/\/\S+)/)?.[1];
    if (endpoint) return { url: new URL(endpoint), cwd };
    if (child.exitCode !== null) break;
    await delay(50);
  }
  assert.fail(`Gateway failed to start: ${output}`);
}

test('rejects exposed listeners without TLS or explicit LAN demo opt-in', () => {
  const run = spawnSync(process.execPath, [main, '--host', '0.0.0.0', '--port', '0'], {
    env: deploymentEnv, encoding: 'utf8', timeout: 7000,
  });
  assert.equal(run.status, 1, run.stderr);
  assert.match(run.stderr, /--allow-insecure-lan/);
});

test('rejects a LAN listener with the built-in demo credentials', () => {
  const run = spawnSync(process.execPath, [main, '--host', '0.0.0.0', '--port', '0', '--allow-insecure-lan'], {
    env: cleanEnv, encoding: 'utf8', timeout: 7000,
  });
  assert.equal(run.status, 1, run.stderr);
  assert.match(run.stderr, /GATEWAY_ADMIN_PASSWORD/);
});

test('LAN gateway reports health and performs authenticated device control', async (t) => {
  const { url, cwd } = await startGateway(t, ['--allow-insecure-lan', '--data-dir', 'state'], {
    ...deploymentEnv,
    GATEWAY_HOST: '0.0.0.0',
    GATEWAY_ID: 'test-office',
  });
  assert.equal(url.hostname, '0.0.0.0');
  const health = await fetch(`http://127.0.0.1:${url.port}/healthz`);
  assert.equal(health.status, 200);
  assert.deepEqual(await health.json(), { status: 'ok' });
  assert.ok((await stat(join(cwd, 'state', 'keys.json'))).isFile());

  const client = new GatewayClient({ port: Number(url.port) });
  t.after(() => client.close());
  await client.connect();
  assert.equal((await client.request('system.hello')).data.gatewayId, 'test-office');
  assert.equal((await client.request('device.list')).ok, false);
  assert.equal((await client.login('guest', 'guest12345')).ok, false);
  assert.equal((await client.login('admin', deploymentEnv.GATEWAY_ADMIN_PASSWORD)).ok, true);
  const list = await client.request('device.list');
  const blocked = await client.request('access.open', { deviceId: 'sim-lock-front', confirm: '2468' });
  assert.equal(blocked.code, 'FORBIDDEN');
  assert.ok(list.data.devices.some(({ id }) => id === 'sim-light-living'));
  for (const value of [true, false]) {
    const event = once(client, 'event', { signal: AbortSignal.timeout(2000) });
    const command = await client.request('control.set', { deviceId: 'sim-light-living', capability: 'switch', value });
    assert.equal(command.data.ok, true);
    assert.equal((await event)[0].event, 'state.changed');
    const state = await client.request('state.get', { deviceId: 'sim-light-living' });
    assert.equal(state.data.states['sim-light-living#switch'].value, value);
  }
});

test('an independent MQTT broker supplies the devices when simulation is disabled', async (t) => {
  const broker = new MqttBroker({ host: '127.0.0.2', port: 0 });
  const { host, port } = await broker.listen();
  const sim = new DeviceSimulator({ host, port, devices: demoDevices() });
  t.after(async () => {
    await sim.stop();
    await broker.close();
  });
  await sim.start();

  const { url } = await startGateway(t, ['--mqtt', '--mqtt-host', host, '--broker-port', String(port), '--no-sim']);
  const client = new GatewayClient({ port: Number(url.port) });
  t.after(() => client.close());
  await client.connect();
  assert.equal((await client.login('admin', 'admin12345')).ok, true);
  const { data } = await client.request('device.list');
  assert.ok(data.devices.some(({ id }) => id === 'mqtt-light-1'));
  assert.ok(data.devices.every(({ driver }) => driver === 'mqtt'));
  assert.deepEqual((await client.request('scene.list')).data.scenes, []);
  const publisher = new MqttClient({ host, port });
  await publisher.connect();
  try {
    await publisher.publish('home/mqtt-light-1/state', 'null', { qos: 1 });
    await publisher.publish('home/mqtt-light-1/ack', 'null', { qos: 1 });
    const reply = await client.request('control.set', { deviceId: 'mqtt-light-1', capability: 'switch', value: true });
    assert.equal(reply.data.ok, true);
  } finally {
    publisher.end();
  }
  await broker.close();
  const health = await fetch(`http://127.0.0.1:${url.port}/healthz`);
  assert.equal(health.status, 503);
  assert.deepEqual(await health.json(), { status: 'degraded' });
});


test('gateway resumes MQTT device control after its broker restarts', async (t) => {
  const broker = new MqttBroker({ port: 0 });
  const { port } = await broker.listen();
  const sims = [];
  t.after(async () => {
    for (const sim of sims) await sim.stop();
    await broker.close();
  });
  async function startSimulator() {
    const sim = new DeviceSimulator({ port, devices: demoDevices() });
    sims.push(sim);
    await sim.start();
    return sim;
  }
  await startSimulator();

  const { url } = await startGateway(t, ['--mqtt', '--broker-port', String(port), '--no-sim']);
  const client = new GatewayClient({ port: Number(url.port) });
  t.after(() => client.close());
  await client.connect();
  await client.login('admin', 'admin12345');

  await broker.close();
  const healthUrl = `http://127.0.0.1:${url.port}/healthz`;
  assert.equal((await fetch(healthUrl)).status, 503);
  const { data: disconnected } = await client.request('device.list');
  assert.equal(disconnected.devices.find(({ id }) => id === 'mqtt-light-1').online, false);

  await broker.listen();
  const sim = await startSimulator();
  let ready = false;
  for (let tries = 0; tries < 60; tries += 1) {
    const { data } = await client.request('device.list');
    if ((await fetch(healthUrl)).status === 200 && data.devices.find(({ id }) => id === 'mqtt-light-1')?.online) {
      ready = true;
      break;
    }
    await delay(100);
  }
  assert.equal(ready, true, 'Gateway should reconnect and recover online device state');
  const reply = await client.request('control.set', { deviceId: 'mqtt-light-1', capability: 'switch', value: true });
  assert.equal(reply.data.ok, true);
  assert.equal(sim.stateOf('mqtt-light-1').switch, true);
});

test('the client-host check script can authenticate and confirm a switch command', async (t) => {
  const { url } = await startGateway(t, []);
  const check = fileURLToPath(new URL('../scripts/check.mjs', import.meta.url));
  const run = spawnSync(process.execPath, [check, url.href, '--device', 'sim-light-living', '--value', 'true'], {
    env: { ...cleanEnv, GATEWAY_CLIENT_PASSWORD: 'admin12345' }, encoding: 'utf8', timeout: 7000,
  });
  assert.equal(run.status, 0, run.stderr);
  const result = JSON.parse(run.stdout);
  assert.equal(result.gatewayId, 'gateway-001');
  assert.equal(result.role, 'admin');
  assert.deepEqual(result.control, { deviceId: 'sim-light-living', capability: 'switch', value: true });
});
