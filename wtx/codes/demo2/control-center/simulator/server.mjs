/**
 * simulator/server.mjs
 * 局域网模拟器 HTTP/SSE 服务。
 *
 * 设计目标：
 *   - 模拟真实厂商网关/设备：暴露 manifest、状态、控制接口；
 *   - 同时提供一个调试网页，便于在 PC 浏览器观察设备实时状态；
 *   - 中心网关通过 LanDriver 连接这里，App 不直接访问。
 */

import http from 'node:http';
import { readFile } from 'node:fs/promises';
import { fileURLToPath } from 'node:url';
import { dirname, join } from 'node:path';
import { SimulatorEngine } from './engine.mjs';
import { createDevice, createGatewayDevices, DEVICE_TYPES } from './catalog.mjs';

const __dirname = dirname(fileURLToPath(import.meta.url));

const CORS = {
  'access-control-allow-origin': '*',
  'access-control-allow-methods': 'GET, POST, OPTIONS',
  'access-control-allow-headers': 'content-type',
};

export function createSimulatorServer({
  host = '0.0.0.0',
  port = 9100,
  mode = 'gateway',
  deviceType = 'light',
  name = null,
  deviceId = null,
} = {}) {
  const gateway = mode !== 'device';
  const devices = gateway ? createGatewayDevices() : [createDevice(deviceType)];
  if (!gateway) {
    if (deviceId) devices[0].id = deviceId;
    if (name) devices[0].name = name;
  }
  const engine = new SimulatorEngine({
    devices,
    gateway,
    name: name ?? (gateway ? '模拟家庭网关' : devices[0].name),
  });

  const clients = new Set();
  const broadcast = (event, data) => {
    const payload = `event: ${event}\ndata: ${JSON.stringify(data)}\n\n`;
    for (const res of clients) {
      try {
        res.write(payload);
      } catch {
        clients.delete(res);
      }
    }
  };
  engine.on('state', (data) => broadcast('state', data));
  engine.on('availability', (data) => broadcast('availability', data));
  engine.on('removed', (data) => broadcast('removed', data));

  const server = http.createServer(async (req, res) => {
    const url = new URL(req.url ?? '/', `http://${req.headers.host ?? 'localhost'}`);
    setHeaders(res);

    if (req.method === 'OPTIONS') {
      res.writeHead(204);
      res.end();
      return;
    }

    try {
      if (req.method === 'GET' && (url.pathname === '/' || url.pathname === '/index.html')) {
        const html = await readFile(join(__dirname, 'debug.html'), 'utf8');
        send(res, 200, html, 'text/html; charset=utf-8');
        return;
      }

      if (req.method === 'GET' && url.pathname === '/api/manifest') {
        json(res, engine.manifest());
        return;
      }

      if (req.method === 'GET' && url.pathname === '/api/state') {
        json(res, engine.snapshot());
        return;
      }

      if (req.method === 'GET' && url.pathname === '/api/health') {
        json(res, { ok: true, uptime: process.uptime(), devices: engine.devices.size });
        return;
      }

      if (req.method === 'GET' && url.pathname === '/api/events') {
        res.writeHead(200, {
          ...CORS,
          'content-type': 'text/event-stream; charset=utf-8',
          'cache-control': 'no-cache',
          connection: 'keep-alive',
        });
        res.write(`event: snapshot\ndata: ${JSON.stringify(engine.snapshot())}\n\n`);
        clients.add(res);
        req.on('close', () => clients.delete(res));
        return;
      }

      if (req.method === 'GET' && url.pathname.startsWith('/api/devices/')) {
        const deviceId = decodeURIComponent(url.pathname.slice('/api/devices/'.length));
        const device = engine.getDevice(deviceId);
        if (!device) return json(res, { error: 'device not found' }, 404);
        return json(res, device);
      }

      if (req.method === 'POST' && (url.pathname === '/api/control' || url.pathname.startsWith('/api/devices/'))) {
        const body = await readJson(req);
        const deviceId = body.deviceId ?? (url.pathname.startsWith('/api/devices/')
          ? decodeURIComponent(url.pathname.slice('/api/devices/'.length).replace(/\/control$/, ''))
          : null);
        const capability = body.capability;
        const value = body.value;
        if (!deviceId || capability === undefined) {
          return json(res, { error: 'deviceId and capability are required' }, 400);
        }
        const result = engine.set(deviceId, capability, value, { source: body.source ?? 'api' });
        return json(res, result);
      }

      if (req.method === 'POST' && url.pathname === '/api/availability') {
        const body = await readJson(req);
        return json(res, engine.setOnline(body.deviceId, body.online));
      }

      json(res, { error: 'not found' }, 404);
    } catch (err) {
      json(res, { error: err.message }, 400);
    }
  });

  const keepalive = setInterval(() => {
    for (const res of clients) {
      try {
        res.write(': keepalive\n\n');
      } catch {
        clients.delete(res);
      }
    }
  }, 20_000);
  if (typeof keepalive.unref === 'function') keepalive.unref();

  let listening = null;

  async function listen() {
    if (listening) return listening;
    await new Promise((resolve, reject) => {
      server.once('error', reject);
      server.listen(port, host, () => {
        server.removeListener('error', reject);
        resolve();
      });
    });
    const address = server.address();
    const actualPort = typeof address === 'object' && address ? address.port : port;
    listening = { host, port: actualPort, mode, deviceCount: engine.devices.size };
    return listening;
  }

  async function close() {
    clearInterval(keepalive);
    for (const res of clients) res.end();
    clients.clear();
    engine.stop();
    if (server.listening) {
      await new Promise((resolve) => server.close(resolve));
    }
  }

  return { server, engine, listen, close, get url() { return listening; } };
}

function setHeaders(res) {
  for (const [k, v] of Object.entries(CORS)) res.setHeader(k, v);
}

function send(res, status, body, contentType = 'application/json; charset=utf-8') {
  res.writeHead(status, { ...CORS, 'content-type': contentType });
  res.end(body);
}

function json(res, data, status = 200) {
  send(res, status, JSON.stringify(data));
}

function readJson(req) {
  return new Promise((resolve, reject) => {
    let body = '';
    req.setEncoding('utf8');
    req.on('data', (chunk) => {
      body += chunk;
      if (body.length > 1024 * 1024) {
        reject(new Error('request body too large'));
        req.destroy();
      }
    });
    req.on('end', () => {
      try {
        resolve(body ? JSON.parse(body) : {});
      } catch (err) {
        reject(new Error(`invalid JSON: ${err.message}`));
      }
    });
    req.on('error', reject);
  });
}

export { DEVICE_TYPES };
