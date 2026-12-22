import test from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPairSync, sign } from 'node:crypto';
import { fork, execFileSync } from 'node:child_process';
import { once } from 'node:events';
import { mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { setTimeout as delay } from 'node:timers/promises';
import { ReleaseService, readReleaseState } from '../gateway/services/upgrade.mjs';

function artifact(release, privateKey, files = { 'gateway/main.mjs': 'export {};\n' }) {
  const content = Buffer.from(JSON.stringify({ release, files }));
  return JSON.stringify({ content: content.toString('base64'), signature: sign(null, content, privateKey).toString('base64') });
}

test('V1.4 §3.5: 在线获取签名网关版本、保留结果并阻止错误签名和降级', async (t) => {
  const directory = await mkdtemp(join(tmpdir(), 'a9-update-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const wrong = generateKeyPairSync('ed25519').privateKey;
  let body = artifact(2, wrong);
  let restart = false;
  const releaseUrl = 'https://deployment.example/release.json';
  const service = new ReleaseService({
    directory, publicKey, url: releaseUrl, current: 1,
    fetchRelease: async (url, options) => {
      assert.equal(url, releaseUrl);
      assert.equal(options.redirect, 'error');
      return new Response(body);
    },
    restart: () => { restart = true; },
  });

  assert.equal(service.getStatus().phase, 'idle');
  await assert.rejects(service.stage(), /签名/);
  assert.equal(service.getStatus().phase, 'failed');
  body = artifact(1, privateKey);
  await assert.rejects(service.stage(), /高于/);
  body = artifact(2, privateKey, { 'gateway/main.mjs': 'export {};', 'gateway/../outside.mjs': '' });
  await assert.rejects(service.stage(), /路径/);
  body = artifact(2, privateKey);
  const staged = await service.stage();
  assert.equal(staged.phase, 'staged');
  assert.equal(staged.candidate.release, 2);
  assert.equal(await readFile(join(directory, staged.candidate.directory, 'gateway', 'main.mjs'), 'utf8'), 'export {};\n');
  assert.equal(service.apply().phase, 'restarting');
  assert.equal(restart, true);
  assert.equal(new ReleaseService({ directory, current: 1 }).getStatus().phase, 'restarting');
});

test('V1.4 §3.5: 管理员触发版本切换，启动失败自动回退并保留配置', { timeout: 20_000 }, async () => {
  const root = fileURLToPath(new URL('..', import.meta.url));
  const directory = await mkdtemp(join(tmpdir(), 'a9-managed-'));
  const { publicKey, privateKey } = generateKeyPairSync('ed25519');
  const publicPath = join(directory, 'public.pem');
  const privatePath = join(directory, 'private.pem');
  const bundle = join(directory, 'bundle.json');
  await writeFile(publicPath, publicKey.export({ type: 'spki', format: 'pem' }));
  await writeFile(privatePath, privateKey.export({ type: 'pkcs8', format: 'pem' }), { mode: 0o600 });
  let gateway;
  try {
    execFileSync(process.execPath, ['scripts/pack-gateway-release.mjs', '1', privatePath, bundle], { cwd: root });
    const releases = join(directory, 'releases');
    gateway = fork(join(root, 'scripts', 'run-gateway.mjs'), [
      '--port', '0', '--panel-port', '0', '--log', 'silent', '--data-dir', join(directory, 'data'),
    ], {
      cwd: root, silent: true,
      env: { ...process.env, GATEWAY_RELEASE_DIR: releases, GATEWAY_RELEASE_PUBLIC_KEY: publicPath },
    });
    const exits = once(gateway, 'exit');
    let output = '';
    gateway.stdout.on('data', chunk => { output += chunk.toString(); });
    gateway.stderr.on('data', chunk => { output += chunk.toString(); });
    const waitForPanel = async (generation) => {
      for (let i = 0; i < 160 && gateway.exitCode === null; i += 1) {
        const urls = [...output.matchAll(/本地面板\s*:\s*(http:\/\/127\.0\.0\.1:\d+)/g)];
        if (urls.length >= generation) return urls[generation - 1][1];
        await delay(40);
      }
      assert.fail(output);
    };
    const call = async (url, method, params = {}, token) => {
      const headers = { origin: url, 'content-type': 'application/json' };
      if (token) headers.authorization = `Bearer ${token}`;
      return (await fetch(url + '/api', { method: 'POST', headers, body: JSON.stringify({ method, params }) })).json();
    };
    const login = async (url, name) => (await call(url, 'auth.login', { name, password: name + '12345' })).data.token;
    const base = await waitForPanel(1);
    const firstToken = await login(base, 'admin');
    assert.equal((await call(base, 'ops.upgrade.status', {}, await login(base, 'member'))).code, 'FORBIDDEN');
    await call(base, 'lighting.motion.set', { enabled: false }, firstToken);
    const stage = (current, body) => new ReleaseService({
      directory: releases, publicKey, current, url: 'https://deployment.example/release.json',
      fetchRelease: async () => new Response(body),
    }).stage();
    await stage(0, await readFile(bundle, 'utf8'));
    assert.equal((await call(base, 'ops.upgrade.apply', {}, firstToken)).data.phase, 'restarting');
    const upgraded = await waitForPanel(2);
    const secondToken = await login(upgraded, 'admin');
    assert.equal((await call(upgraded, 'ops.upgrade.status', {}, secondToken)).data.current, 1);
    assert.equal(readReleaseState(releases).phase, 'active');
    assert.equal((await call(upgraded, 'lighting.motion.get', {}, secondToken)).data.enabled, false);

    await stage(1, artifact(2, privateKey, { 'gateway/main.mjs': "throw new Error('fixture cannot start');" }));
    assert.equal((await call(upgraded, 'ops.upgrade.apply', {}, secondToken)).ok, true);
    const restored = await waitForPanel(3);
    const finalToken = await login(restored, 'admin');
    const status = (await call(restored, 'ops.upgrade.status', {}, finalToken)).data;
    assert.equal(status.phase, 'rolled-back');
    assert.equal(status.current, 1);
    assert.equal((await call(restored, 'lighting.motion.get', {}, finalToken)).data.enabled, false);
    gateway.send({ type: 'gateway.shutdown' });
    assert.deepEqual(await exits, [0, null]);
  } finally {
    if (gateway?.connected && gateway.exitCode === null) {
      const closed = once(gateway, 'exit');
      gateway.send({ type: 'gateway.shutdown' });
      await closed;
    }
    await rm(directory, { recursive: true, force: true });
  }
});
