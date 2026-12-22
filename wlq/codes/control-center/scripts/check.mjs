import { readFileSync } from 'node:fs';
import { setTimeout as delay } from 'node:timers/promises';
import { parseArgs } from 'node:util';
import { GatewayClient } from '../gateway/services/ws-client.mjs';

async function main() {
  const { values, positionals } = parseArgs({
    allowPositionals: true,
    options: {
      ca: { type: 'string' },
      device: { type: 'string' },
      capability: { type: 'string', default: 'switch' },
      value: { type: 'string' },
      help: { type: 'boolean', short: 'h' },
    },
  });
  const usage = 'Usage: node scripts/check.mjs ws[s]://HOST:PORT [--ca FILE] [--device ID --capability KIND --value JSON]';
  if (values.help) {
    console.log(usage);
    return;
  }
  if (positionals.length !== 1) throw new Error(usage);
  const url = new URL(positionals[0]);
  if (!['ws:', 'wss:'].includes(url.protocol) || url.username || url.password || url.pathname !== '/' || url.search || url.hash) {
    throw new Error('Provide a ws:// or wss:// gateway address with no path, query, or credentials');
  }
  const secure = url.protocol === 'wss:';
  if (values.ca && !secure) throw new Error('--ca requires wss://');
  const password = process.env.GATEWAY_CLIENT_PASSWORD;
  if (!password) throw new Error('Set GATEWAY_CLIENT_PASSWORD on the client host');
  const deviceId = values.device;
  const capability = values.capability;
  if (Boolean(deviceId) !== (values.value !== undefined)) throw new Error('Supply both --device and --value to send a control command');
  const value = values.value === undefined ? undefined : JSON.parse(values.value);

  const client = new GatewayClient({
    host: url.hostname.replace(/^\[(.*)\]$/, '$1'),
    port: Number(url.port || (secure ? 443 : 80)),
    secure,
    ca: values.ca ? readFileSync(values.ca) : undefined,
  });
  async function request(method, params) {
    const reply = await client.request(method, params);
    if (!reply.ok) throw new Error(reply.message ?? `${method} failed`);
    return reply.data;
  }

  try {
    await client.connect();
    const user = await client.login(process.env.GATEWAY_CLIENT_USER ?? 'admin', password);
    if (!user.ok) throw new Error(user.message ?? 'Gateway login failed');
    const { gatewayId } = await request('system.hello');
    const { devices } = await request('device.list');
    const result = { gatewayId, role: user.data.role, deviceCount: devices.length };
    if (deviceId) {
      const applied = await request('control.set', { deviceId, capability, value });
      if (!applied.ok) throw new Error(applied.message ?? 'Device control failed');
      for (let tries = 0; tries < 20; tries += 1) {
        const { states } = await request('state.get', { deviceId });
        if (states[`${deviceId}#${capability}`]?.value === value) {
          result.control = { deviceId, capability, value };
          break;
        }
        await delay(100);
      }
      if (!result.control) throw new Error('Command was acknowledged but the requested state was not observed');
    }
    console.log(JSON.stringify(result));
  } finally {
    client.close();
  }
}

main().catch((err) => {
  console.error(err.message);
  process.exitCode = 1;
});
