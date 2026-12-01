/**
 * simulator/run.mjs
 * 启动局域网模拟器。
 *
 * 用法：
 *   node simulator/run.mjs                         # 网关模式，4 台设备，端口 9100
 *   node simulator/run.mjs --mode device --device ac --port 9101
 *   node simulator/run.mjs --host 0.0.0.0 --port 9100
 *
 * 调试网页：
 *   http://localhost:<port>/
 * 中心网关添加地址：
 *   http://<本机局域网 IP>:<port>
 */

import os from 'node:os';
import { createSimulatorServer } from './server.mjs';
import { DEVICE_TYPES } from './catalog.mjs';

const args = {
  host: '0.0.0.0',
  port: 9100,
  mode: 'gateway',
  device: 'light',
  name: null,
  id: null,
};

const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i += 1) {
  const a = argv[i];
  if (a === '--host') args.host = argv[++i];
  else if (a === '--port') args.port = Number(argv[++i]);
  else if (a === '--mode') args.mode = argv[++i];
  else if (a === '--device') {
    args.device = argv[++i];
    args.mode = 'device';
  } else if (a === '--name') args.name = argv[++i];
  else if (a === '--id') args.id = argv[++i];
  else if (a === '--help' || a === '-h') {
    console.log(`用法: node simulator/run.mjs [选项]

  --host <ip>       监听地址，默认 0.0.0.0
  --port <port>     监听端口，默认 9100
  --mode <mode>     gateway | device，默认 gateway
  --device <type>   设备模式下的设备类型：${DEVICE_TYPES.join(' | ')}
  --id <id>         设备模式下的设备 ID（用于独立设备）
  --name <name>     自定义网关/设备名称
`);
    process.exit(0);
  }
}

if (!['gateway', 'device'].includes(args.mode)) {
  console.error(`--mode 只能是 gateway 或 device（收到 ${args.mode}）`);
  process.exit(1);
}
if (args.mode === 'device' && !DEVICE_TYPES.includes(args.device)) {
  console.error(`--device 只能是 ${DEVICE_TYPES.join(' | ')}（收到 ${args.device}）`);
  process.exit(1);
}
if (!Number.isFinite(args.port) || args.port < 0 || args.port > 65535) {
  console.error(`--port 非法：${args.port}`);
  process.exit(1);
}

const sim = createSimulatorServer({
  ...args,
  deviceId: args.id,
});
const info = await sim.listen();

const urls = [];
if (info.host === '0.0.0.0' || info.host === '::') {
  urls.push(`http://localhost:${info.port}`);
  for (const addrs of Object.values(os.networkInterfaces())) {
    for (const addr of addrs ?? []) {
      if (addr.family === 'IPv4' && !addr.internal) urls.push(`http://${addr.address}:${info.port}`);
    }
  }
} else {
  urls.push(`http://${info.host}:${info.port}`);
}

console.log('');
console.log('  智能家居模拟器已启动');
console.log(`  模式: ${info.mode}  设备: ${info.deviceCount} 台  端口: ${info.port}`);
console.log('  调试网页:');
for (const url of [...new Set(urls)]) console.log(`    ${url}/`);
console.log('  中心网关添加地址:');
for (const url of [...new Set(urls)]) console.log(`    ${url}`);
console.log('  按 Ctrl+C 停止');
console.log('');

const shutdown = async () => {
  console.log('\n正在停止模拟器...');
  await sim.close();
  process.exit(0);
};
process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
