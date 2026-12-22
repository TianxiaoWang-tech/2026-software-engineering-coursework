/**
 * simulators/run.mjs
 * 独立运行设备仿真器（配合 `npm start` 的网关联调）。
 *
 * 用法：
 *   node simulators/run.mjs --port 1883
 * 依赖一个可用的 MQTT Broker（可用 `node gateway/main.mjs --broker` 自带）。
 */

import { DeviceSimulator, demoDevices } from './devices.mjs';
import { createLogger } from '../gateway/core/log.mjs';
import { loadMqttOptions, mqttEndpoint } from '../gateway/drivers/mqtt/options.mjs';

const args = {};
const argv = process.argv.slice(2);
for (let i = 0; i < argv.length; i += 1) {
  const flag = argv[i];
  if (flag === '--host' || flag === '--port' || flag === '--ca') {
    const value = argv[++i];
    if (!value || value.startsWith('--')) throw new Error(`${flag} 需要参数值`);
    const key = flag === '--ca' ? 'caPath' : flag.slice(2);
    args[key] = value;
  } else if (flag === '--tls') {
    args.secure = true;
  } else if (flag === '--help') {
    console.log('用法: node simulators/run.mjs [--host <host>] [--port <port>] [--tls] [--ca <PEM>]');
    process.exit(0);
  } else {
    throw new Error(`未知参数：${flag}`);
  }
}

const logger = createLogger({ level: 'info', scope: 'sim' });
const config = loadMqttOptions(args);
const sim = new DeviceSimulator({ ...config, devices: demoDevices(), logger });

await sim.start();
console.log(`\n设备仿真器已启动：${[...sim.devices.keys()].join(', ')}`);
console.log(`Broker: ${mqttEndpoint(config)}\n`);

const shutdown = async () => {
  await sim.stop();
  process.exit(0);
};
process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
