import { createServer } from 'node:http';
import { readFile } from 'node:fs/promises';
import { AppError } from '../core/errors.mjs';

const HOST = '127.0.0.1';
const ASSETS = new Map([
  ['/', ['index.html', 'text/html; charset=utf-8']],
  ['/panel.css', ['panel.css', 'text/css; charset=utf-8']],
  ['/panel.js', ['panel.js', 'text/javascript; charset=utf-8']],
]);
const METHODS = new Set([
  'auth.login', 'auth.logout', 'device.list', 'control.set', 'access.open', 'access.lock',
  'scene.list', 'scene.run', 'automation.list', 'automation.run',
  'access.logs', 'audit.list', 'audit.export',
  'lighting.motion.get', 'lighting.motion.set',
  'ops.upgrade.status', 'ops.upgrade.stage', 'ops.upgrade.apply',
]);

function sendJson(res, status, body) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(body));
}

async function readJson(req) {
  let length = 0;
  const chunks = [];
  for await (const chunk of req) {
    length += chunk.length;
    if (length > 16_384) throw new Error('请求体过大');
    chunks.push(chunk);
  }
  const value = JSON.parse(Buffer.concat(chunks).toString('utf8'));
  if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('无效的请求体');
  return value;
}

export function createLocalPanel({ api, port = 8780 }) {
  let address;
  const server = createServer({ requestTimeout: 15_000 }, (req, res) => {
    handle(req, res).catch(() => sendJson(res, 500, { ok: false, code: 'INTERNAL', message: '本地面板服务异常' }));
  });

  async function handle(req, res) {
    res.setHeader('cache-control', 'no-store');
    res.setHeader('x-content-type-options', 'nosniff');
    res.setHeader('content-security-policy', "default-src 'self'; base-uri 'none'; frame-ancestors 'none'; form-action 'self'");
    if (req.headers.host !== address.host) {
      sendJson(res, 403, { ok: false, code: 'FORBIDDEN', message: '仅允许通过本机面板地址访问' });
      return;
    }
    const asset = ASSETS.get(req.url);
    if (asset && req.method === 'GET') {
      const [file, type] = asset;
      const data = await readFile(new URL(`../panel/${file}`, import.meta.url));
      res.writeHead(200, { 'content-type': type });
      res.end(data);
      return;
    }
    if (req.url !== '/api' || req.method !== 'POST') {
      sendJson(res, 404, { ok: false, code: 'NOT_FOUND', message: '面板资源不存在' });
      return;
    }
    if (req.headers.origin !== address.origin || req.headers['content-type'] !== 'application/json') {
      sendJson(res, 403, { ok: false, code: 'FORBIDDEN', message: '请求来源无效' });
      return;
    }
    let request;
    try {
      request = await readJson(req);
    } catch {
      sendJson(res, 400, { ok: false, code: 'BAD_PARAMS', message: 'JSON 请求无效' });
      return;
    }
    if (!METHODS.has(request.method)) {
      sendJson(res, 400, { ok: false, code: 'BAD_PARAMS', message: '此面板不支持该操作' });
      return;
    }
    if (request.params != null && (typeof request.params !== 'object' || Array.isArray(request.params))) {
      sendJson(res, 400, { ok: false, code: 'BAD_PARAMS', message: '操作参数必须是对象' });
      return;
    }
    const token = /^Bearer (\S+)$/.exec(req.headers.authorization ?? '')?.[1];
    try {
      const result = await api.call({ method: request.method, params: request.params ?? {}, token }, { source: 'panel' });
      sendJson(res, 200, result);
    } catch (err) {
      if (!(err instanceof AppError)) throw err;
      const status = { UNAUTHORIZED: 401, FORBIDDEN: 403, OFFLINE: 409, NOT_FOUND: 404 }[err.code] ?? 400;
      sendJson(res, status, { ok: false, code: err.code, message: err.message });
    }
  }

  return {
    async listen() {
      await new Promise((resolve, reject) => {
        server.once('error', reject);
        server.listen(port, HOST, resolve);
      });
      address = new URL(`http://${HOST}:${server.address().port}`);
      return address.origin;
    },
    async close() {
      if (server.listening) await new Promise((resolve) => server.close(resolve));
    },
  };
}
