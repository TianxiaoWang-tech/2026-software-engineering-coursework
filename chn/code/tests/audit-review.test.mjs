import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtemp, readFile, readdir, rm, writeFile } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { setTimeout as delay } from 'node:timers/promises';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { GatewayWsServer } from '../gateway/services/ws.mjs';
import { GatewayClient } from '../gateway/services/ws-client.mjs';
import { createLogger } from '../gateway/core/log.mjs';

const logger = createLogger({ level: 'silent' });
const lock = 'sim-lock-front';
const day = 24 * 60 * 60 * 1000;

async function gateway(t, options = {}) {
  const app = new GatewayApp({ logger, ...options });
  await app.start();
  t.after(() => app.stop());
  return { app, api: new ApiService({ app }) };
}

async function login(api, name, password) {
  return (await api.call({ method: 'auth.login', params: { name, password } })).data.token;
}

async function socket(t, port, name, password) {
  const client = new GatewayClient({ port });
  const events = [];
  client.on('event', event => events.push(event));
  t.after(() => client.close());
  await client.connect();
  assert.equal((await client.login(name, password)).ok, true);
  return { client, events };
}

test('audit: 失败登录和越权操作留痕，门禁离线返回失败', async (t) => {
  const { app, api } = await gateway(t);
  const admin = await login(api, 'admin', 'admin12345');
  const guest = await login(api, 'guest', 'guest12345');
  const badPassword = 'a9-wrong-password';
  await assert.rejects(login(api, 'admin', badPassword));
  await assert.rejects(api.call({
    method: 'control.set', token: guest,
    params: { deviceId: 'sim-light-living', capability: 'switch', value: true },
  }), err => err.code === 'FORBIDDEN');
  app.registry.markOnline(lock, false);
  await assert.rejects(api.call({ method: 'access.open', token: admin, params: { deviceId: lock, confirm: '2468' } }),
    err => err.code === 'OFFLINE');

  const failures = app.audit.filter(row => row.result === 'failure');
  assert.deepEqual(failures.map(row => [row.action, row.code]), [
    ['login', 'UNAUTHORIZED'], ['control.set', 'FORBIDDEN'], ['access.open', 'OFFLINE'],
  ]);
  assert.equal(failures.at(-1).target, lock);
  assert.equal(app.access.logs.at(-1).result, 'failure');
  assert.doesNotMatch(JSON.stringify(failures), /a9-wrong-password|2468/);
});

test('audit: 门禁历史按设备授权过滤后分页，导出仅管理员可用', async (t) => {
  const { app, api } = await gateway(t);
  const admin = await login(api, 'admin', 'admin12345');
  const guest = await login(api, 'guest', 'guest12345');
  const secondLock = 'review-visible-lock';
  app.registry.addDevice({
    id: secondLock, name: '测试门锁', category: 'lock', driver: 'sim', protocol: 'virtual',
    capabilities: app.registry.getDevice(lock).capabilities,
  });
  app.access.record('fixture', 'app', 'success', 'visible', secondLock);
  app.access.record('fixture', 'app', 'success', 'hidden', lock);
  await api.call({ method: 'device.acl.set', token: admin, params: { deviceId: lock, visibleToMembers: false } });
  const { data } = await api.call({ method: 'access.logs', token: guest, params: { limit: 1 } });
  assert.deepEqual(data.logs.map(row => row.deviceId), [secondLock]);
  await assert.rejects(api.call({ method: 'audit.export', token: guest, params: { kind: 'access' } }),
    err => err.code === 'FORBIDDEN');
  const report = await api.call({ method: 'audit.export', token: admin, params: { kind: 'access' } });
  assert.deepEqual(report.data.content.trim().split('\n').map(line => JSON.parse(line).note), ['hidden', 'visible']);
});

test('audit: 两类记录持久化，按时段查阅并滚动保留 180 天', async () => {
  const dir = await mkdtemp(join(tmpdir(), 'a9-audit-test-'));
  const state = join(dir, 'state.json');
  const config = { persistenceFile: state, keystore: { file: join(dir, 'keys.json'), passphrase: 'journal-fixture' } };
  let at = Date.UTC(2026, 11, 3, 0);
  const original = at;
  let app = new GatewayApp({ logger, config, now: () => at });
  try {
    await app.start();
    app.recordAudit({ userId: 'fixture', action: 'device.add', target: 'fixture-light' });
    at += day;
    app.access.record('fixture', 'app', 'failure', 'test-record', lock);
    await app.stop();

    const journalDir = state + '.audit';
    const buckets = await readdir(journalDir);
    const onDisk = await readFile(join(journalDir, buckets.at(-1)), 'utf8');
    assert.doesNotMatch(onDisk, /test-record|sim-lock-front/);
    app = new GatewayApp({ logger, config, now: () => at });
    await app.start();
    const api = new ApiService({ app });
    const admin = await login(api, 'admin', 'admin12345');
    const {data} = await api.call({ method: 'audit.list', token: admin, params: { from: original, to: original + 1 } });
    assert.deepEqual(data.logs.map(row => row.target), ['fixture-light']);
    const access = await api.call({ method: 'access.logs', token: admin });
    assert.equal(access.data.logs[0].note, 'test-record');
    await app.stop();

    at += 181 * day;
    app = new GatewayApp({ logger, config, now: () => at });
    await app.start();
    assert.equal(app.audit.length, 0);
    assert.equal(app.access.logs.length, 0);
    assert.deepEqual(await readdir(journalDir), []);
  } finally {
    await app.stop();
    await rm(dir, { recursive: true, force: true });
  }
});

test('ws audit: 会话过期停止推送并拒绝 ACK 和 resync', async (t) => {
  let at = Date.now();
  const { app, api } = await gateway(t, { now: () => at });
  const server = new GatewayWsServer({ app, api, logger, port: 0 });
  const { port } = await server.listen();
  t.after(() => server.close());
  const { client, events } = await socket(t, port, 'admin', 'admin12345');

  const before = app.access.record('fixture', 'app', 'success', 'visible-before-expiry', lock);
  await delay(80);
  assert.ok(events.some(event => event.event === 'access.logged' && event.data.id === before.id));

  at += day;
  const after = app.access.record('fixture', 'app', 'success', 'expired-session', lock);
  assert.equal((await client.request('event.resync', { lastSeq: 0 })).code, 'UNAUTHORIZED');
  assert.equal((await client.request('event.ack', { lastSeq: 1 })).code, 'UNAUTHORIZED');
  await delay(80);
  assert.ok(!events.some(event => event.event === 'access.logged' && event.data.id === after.id));
  const [conn] = server.connections;
  assert.equal(conn.outbox.length, 0);
  assert.equal(conn.retryTimer, null);
});

test('audit: 启动时检出日文件中移除记录导致的链断裂', async (t) => {
  const dir = await mkdtemp(join(tmpdir(), 'a9-audit-chain-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const state = join(dir, 'state.json');
  const config = { persistenceFile: state, keystore: { file: join(dir, 'keys.json'), passphrase: 'journal-fixture' } };
  const now = () => Date.UTC(2026, 11, 3, 0);
  const app = new GatewayApp({ logger, config, now });
  await app.start();
  app.recordAudit({ userId: 'fixture', action: 'device.add' });
  app.recordAudit({ userId: 'fixture', action: 'device.remove' });
  await app.stop();
  const file = join(state + '.audit', '2026-12-03.jsonl');
  const contents = await readFile(file, 'utf8');
  await writeFile(file, contents.split('\n').slice(1).join('\n'));
  const restarted = new GatewayApp({ logger, config, now });
  await assert.rejects(restarted.start(), /审计日志完整性校验失败/);
});

test('ws audit: 撤回设备权限后不重发旧的开锁事件', async (t) => {
  const { app, api } = await gateway(t);
  const server = new GatewayWsServer({ app, api, logger, port: 0 });
  const { port } = await server.listen();
  t.after(() => server.close());
  const { client, events } = await socket(t, port, 'guest', 'guest12345');
  const request = client.request.bind(client);
  client.request = (method, ...args) => method === 'event.ack' ? Promise.resolve({ ok: true }) : request(method, ...args);
  const entry = app.access.record('fixture', 'app', 'success', 'before-permission-change', lock);
  await delay(80);
  const [conn] = server.connections;
  const pending = conn.outbox.find(item => item.body.data.id === entry.id);
  assert.ok(pending);
  assert.equal(events.filter(event => event.data.id === entry.id).length, 1);

  const admin = await login(api, 'admin', 'admin12345');
  await api.call({ method: 'device.acl.set', token: admin, params: { deviceId: lock, visibleToMembers: false } });
  pending.sentAt = 0;
  server.retryUnacked(conn);
  await delay(80);
  assert.equal(events.filter(event => event.data.id === entry.id).length, 1);
  assert.ok(!conn.outbox.includes(pending));
});

test('ws audit: 访客先订阅时，管理员仍收到完整的专属设置变更', async (t) => {
  const { app, api } = await gateway(t);
  const id = 'fixture-settings-light';
  app.registry.addDevice({ id, name: id, category: 'light', driver: 'sim', protocol: 'virtual',
    capabilities: [{ kind: 'power_on_state', valueType: 'enum', enumValues: ['off', 'on'], role: 'setting', writable: true }] });
  const server = new GatewayWsServer({ app, api, logger, port: 0 });
  const { port } = await server.listen();
  t.after(() => server.close());
  const guest = await socket(t, port, 'guest', 'guest12345');
  const admin = await socket(t, port, 'admin', 'admin12345');
  app.registry.setState(id, { power_on_state: 'on' });
  await delay(100);
  assert.ok(!guest.events.some(event => event.event === 'state.batch' && event.data.deviceId === id));
  const batch = admin.events.find(event => event.event === 'state.batch' && event.data.deviceId === id);
  assert.equal(batch?.data.state.power_on_state, 'on');
  assert.equal(batch?.data.changes[0].capability, 'power_on_state');
});
