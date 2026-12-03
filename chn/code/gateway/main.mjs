#!/usr/bin/env node
/**
 * gateway/main.mjs
 * 网关进程入口。
 *
 * 用法：
 *   node gateway/main.mjs                       # 仿真设备 + WS 服务（默认 8765）
 *   node gateway/main.mjs --broker --mqtt       # 同时启动内置 MQTT Broker 与 MQTT 驱动
 *   node gateway/main.mjs --port 9000 --log debug
 */

import { join } from 'node:path';
import { readFileSync } from 'node:fs';
import { GatewayApp } from './app.mjs';
import { ApiService } from './services/api.mjs';
import { GatewayWsServer, loadTlsConfig } from './services/ws.mjs';
import { createLocalPanel } from './services/panel.mjs';
import { MqttBroker } from './drivers/mqtt/broker.mjs';
import { loadMqttOptions, mqttEndpoint } from './drivers/mqtt/options.mjs';
import { createLogger } from './core/log.mjs';
import { ReleaseService } from './services/upgrade.mjs';

function parseArgs(argv) {
  const args = {
    port: 8765,
    host: '127.0.0.1',
    broker: false,
    brokerPort: undefined,
    mqtt: false,
    mqttOptions: {},
    log: 'info',
    lan: [],
    dataDir: '.runtime',
    state: undefined,
    sim: true,
  };
  for (let i = 0; i < argv.length; i += 1) {
    const a = argv[i];
    switch (a) {
      case '--port':
        args.port = Number(argv[++i]);
        break;
      case '--panel-port':
        args.panelPort = Number(argv[++i]);
        if (!Number.isInteger(args.panelPort) || args.panelPort < 0 || args.panelPort > 65535) {
          throw new Error('本地面板端口无效');
        }
        break;
      case '--host':
        args.host = argv[++i];
        break;
      case '--broker':
        args.broker = true;
        break;
      case '--broker-port':
        args.brokerPort = Number(argv[++i]);
        break;
      case '--mqtt':
        args.mqtt = true;
        break;
      case '--mqtt-tls':
        args.mqtt = true;
        args.mqttOptions.secure = true;
        break;
      case '--log':
        args.log = argv[++i];
        break;
      case '--data-dir':
      case '--tls-key':
      case '--tls-cert':
      case '--mqtt-host':
      case '--mqtt-port':
      case '--mqtt-ca': {
        const value = argv[++i];
        if (!value || value.startsWith('--')) throw new Error(`${a} 需要文件或目录路径`);
        if (a === '--data-dir') args.dataDir = value;
        if (a === '--tls-key') args.keyPath = value;
        if (a === '--tls-cert') args.certPath = value;
        if (a === '--mqtt-host') args.mqttOptions.host = value;
        if (a === '--mqtt-port') args.mqttOptions.port = value;
        if (a === '--mqtt-ca') args.mqttOptions.caPath = value;
        if (a.startsWith('--mqtt-')) args.mqtt = true;
        break;
      }
      case '--lan':
        args.lan.push(argv[++i]);
        break;
      case '--state':
        args.state = argv[++i];
        break;
      case '--no-persist':
        args.state = null;
        break;
      case '--no-sim':
        args.sim = false;
        break;
      case '--help':
      case '-h':
        console.log('用法: node gateway/main.mjs [--port 8765] [--host 0.0.0.0] [--lan http://127.0.0.1:9100]');
        console.log('       [--mqtt] [--broker] [--broker-port 1883] [--log info] [--state <file>] [--no-persist] [--no-sim]');
        console.log('       [--data-dir <dir>] [--tls-key <PEM> --tls-cert <PEM>]');
        console.log('       [--mqtt-host <host>] [--mqtt-port <port>] [--mqtt-tls] [--mqtt-ca <PEM>]');
        console.log('       [--panel-port <port>]  在 127.0.0.1 启用本地面板');
        process.exit(0);
        break;
      default:
        break;
    }
  }
  if (args.broker) {
    if (Object.keys(args.mqttOptions).length) throw new Error('--broker 与外部 Broker 参数不能同时使用');
    args.mqtt = true;
  }
  if (args.state === undefined) args.state = join(args.dataDir, 'gateway-state.json');
  return args;
}

async function main() {
  const args = parseArgs(process.argv.slice(2));
  const logger = createLogger({ level: args.log, scope: 'main' });
  const tls = loadTlsConfig(args);
  const passphrase = process.env.GATEWAY_KEYSTORE_PASSPHRASE;
  const adminPassword = process.env.GATEWAY_ADMIN_PASSWORD;
  const accessPin = process.env.GATEWAY_ACCESS_PIN;
  if (tls && (!passphrase || passphrase.length < 12 || !adminPassword || adminPassword.length < 12)) {
    throw new Error('WSS 需要设置至少 12 字符的 GATEWAY_ADMIN_PASSWORD 和 GATEWAY_KEYSTORE_PASSPHRASE');
  }
  if (tls && accessPin !== undefined && (!/^\d{4,8}$/.test(accessPin) || accessPin === '2468')) {
    throw new Error('GATEWAY_ACCESS_PIN 必须为 4–8 位数字，且需更换演示 PIN');
  }

  let broker = null;
  const upgrades = new ReleaseService({
    directory: process.env.GATEWAY_RELEASE_DIR,
    publicKey: process.env.GATEWAY_RELEASE_PUBLIC_KEY && readFileSync(process.env.GATEWAY_RELEASE_PUBLIC_KEY),
    url: process.env.GATEWAY_RELEASE_URL,
    current: Number(process.env.GATEWAY_RELEASE_NUMBER ?? 0),
    restart: process.send && (() => setTimeout(() => shutdown('软件升级'), 500)),
  });
  let mqtt = args.mqtt && !args.broker
    ? loadMqttOptions({ ...args.mqttOptions, port: args.mqttOptions.port ?? args.brokerPort })
    : null;
  if (args.broker) {
    broker = new MqttBroker({ port: args.brokerPort ?? 1883, logger: logger.child('broker') });
    const info = await broker.listen();
    logger.info(`built-in MQTT broker on ${info.host}:${info.port}`);
    mqtt = loadMqttOptions(info, {});
  }

  const app = new GatewayApp({
    logger,
    config: {
      logLevel: args.log,
      gatewayId: 'gateway-001',
      mqtt: { ...mqtt, enabled: args.mqtt },
      keystore: { file: join(args.dataDir, 'keys.json'), passphrase: passphrase ?? 'home-control-dev' },
      accounts: tls ? { adminPassword, demoAccounts: false } : undefined,
      access: tls ? { pin: accessPin ?? null } : undefined,
      lanGateways: args.lan,
      persistenceFile: args.state,
      simDriver: args.sim,
    },
  });

  await app.start({ withMqtt: args.mqtt });

  const api = new ApiService({ app, upgrades });
  const ws = new GatewayWsServer({ api, app, logger: logger.child('ws'), host: args.host, port: args.port, tls });
  const info = await ws.listen();
  const panel = args.panelPort === undefined ? null : createLocalPanel({ api, port: args.panelPort });
  const panelUrl = await panel?.listen();
  app.recordAudit({ userId: null, action: 'gateway.start' });

  console.log('');
  console.log('  家居设备控制系统 · OpenHarmony 网关');
  console.log(`  设备 ${app.registry.listDevices().length} 台 / 区域 ${app.registry.listAreas().length} 个 / 适配器 ${app.adapters.list().length} 个`);
  const host = info.host.includes(':') ? `[${info.host}]` : info.host;
  console.log(`  WebSocket : ${info.secure ? 'wss' : 'ws'}://${host}:${info.port}`);
  if (mqtt) console.log(`  MQTT      : ${mqttEndpoint(mqtt)}`);
  if (panelUrl) console.log(`  本地面板  : ${panelUrl}`);
  console.log(info.secure ? '  账户      : 参照部署配置' : '  演示账户  : admin / member / guest');
  console.log('  状态文件  :', args.state ?? '(已关闭持久化)');
  console.log('  契约指纹  :', app.keystore?.fingerprint);
  console.log('');

  let stopping = false;
  const shutdown = async (signal) => {
    if (stopping) return;
    stopping = true;
    logger.info(`收到 ${signal}，正在关闭…`);
    app.recordAudit({ userId: null, action: 'gateway.stop' });
    await panel?.close();
    await ws.close();
    await app.stop();
    await broker?.close();
    process.exit(0);
  };
  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('SIGTERM', () => shutdown('SIGTERM'));
  if (process.send) {
    process.on('message', message => { if (message?.type === 'gateway.shutdown') shutdown('启动器退出'); });
    process.send({ type: 'gateway.ready' });
  }
}

main().catch((err) => {
  console.error('启动失败:', err);
  process.exit(1);
});
