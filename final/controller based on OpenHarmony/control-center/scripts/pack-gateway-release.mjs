#!/usr/bin/env node
import { createPrivateKey, sign } from 'node:crypto';
import { readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';

const [releaseValue, privateKeyPath, output] = process.argv.slice(2);
const release = Number(releaseValue);
if (!Number.isSafeInteger(release) || release <= 0 || !privateKeyPath || !output) {
  throw new Error('用法: node scripts/pack-gateway-release.mjs <递增整数版本> <Ed25519 私钥 PEM> <输出.json>');
}
const key = createPrivateKey(readFileSync(privateKeyPath));
if (key.asymmetricKeyType !== 'ed25519') throw new Error('升级签名需要 Ed25519 私钥');
const root = fileURLToPath(new URL('../gateway', import.meta.url));
const RELEASE_FILE = /\.(?:mjs|js|json|html|css)$/;
const files = {};
for (const file of readdirSync(root, { recursive: true, withFileTypes: true })) {
  if (!file.isFile() || !RELEASE_FILE.test(file.name)) continue;
  const location = join(file.parentPath ?? file.path, file.name);
  const relativePath = location.slice(root.length + 1).replaceAll('\\', '/');
  if (relativePath.split('/').includes('__pycache__')) continue;
  const name = 'gateway/' + relativePath;
  files[name] = readFileSync(location, 'utf8');
}
const payload = Buffer.from(JSON.stringify({ release, files }));
const bundle = JSON.stringify({
  content: payload.toString('base64'),
  signature: sign(null, payload, key).toString('base64'),
});
writeFileSync(output, bundle, { flag: 'wx' });
