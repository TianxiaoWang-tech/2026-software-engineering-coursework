#!/usr/bin/env node
/**
 * gateway/main.mjs
 * 网关进程入口。
 *
 * 用法：
 *   node gateway/main.mjs                       # 仿真设备 + WS 服务（默认 8765）
 *   node gateway/main.mjs --host 0.0.0.0 --allow-insecure-lan
 *   node gateway/main.mjs --tls-cert server.crt --tls-key server.key
 *   node gateway/main.mjs --broker --mqtt       # 同时启动内置 MQTT Broker 与 MQTT 驱动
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
    port: null,
    host: null,
    gatewayId: null,
    broker: false,
    brokerPort: undefined,
    mqtt: false,
    mqttOptions: {},
    log: 'info',
    lan: [],
    gree: [],
    dataDir: '.runtime',
    state: undefined,
    sim: true,
    allowInsecureLan: false,
    tlsCert: null,
    tlsKey: null,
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
      case '--gateway-id':
        args.gatewayId = argv[++i];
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
        if (a === '--tls-key') args.tlsKey = value;
        if (a === '--tls-cert') args.tlsCert = value;
        if (a === '--mqtt-host') args.mqttOptions.host = value;
        if (a === '--mqtt-port') args.mqttOptions.port = value;
        if (a === '--mqtt-ca') args.mqttOptions.caPath = value;
        if (a.startsWith('--mqtt-')) args.mqtt = true;
        break;
      }
      case '--lan':
        args.lan.push(argv[++i]);
        break;
      case '--gree': {
        const value = argv[++i];
        if (!value || value.startsWith('--')) throw new Error('--gree 需要设备 IP 地址');
        args.gree.push(value);
        break;
      }
      case '--state':
        args.state = argv[++i];
        break;
      case '--no-persist':
        args.state = null;
        break;
      case '--no-sim':
        args.sim = false;
        break;
      case '--allow-insecure-lan':
        args.allowInsecureLan = true;
        break;
      case '--help':
      case '-h':
        console.log('用法: node gateway/main.mjs [--port 8765] [--host 0.0.0.0] [--lan http://127.0.0.1:9100]');
        console.log('       [--gree 127.0.0.1]  # 自动接入格力协议库网关（greeclimate）');
        console.log('       [--mqtt] [--broker] [--broker-port 1883] [--log info] [--state <file>] [--no-persist] [--no-sim]');
        console.log('       [--data-dir <dir>] [--tls-cert <pem> --tls-key <pem>]');
        console.log('       [--mqtt-host <host>] [--mqtt-port <port>] [--mqtt-tls] [--mqtt-ca <PEM>]');
        console.log('       [--panel-port <port>]  # 仅 127.0.0.1 启用本地面板');
        console.log('       [--allow-insecure-lan] [--gateway-id <id>]');
        console.log('');
        console.log('非回环监听需要设置：');
        console.log('  GATEWAY_ADMIN_PASSWORD      管理员口令，至少 12 位');
        console.log('  GATEWAY_KEYSTORE_PASSPHRASE 密钥库口令，至少 12 位且不同于管理员口令');
        console.log('  GATEWAY_ACCESS_PIN          可选，4-8 位门禁 PIN');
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

function loadConfig(argv, env = process.env) {
  const args = parseArgs(argv);
  args.host = args.host ?? env.GATEWAY_HOST ?? '127.0.0.1';
  args.port = Number(args.port ?? env.GATEWAY_PORT ?? 8765);
  args.gatewayId = args.gatewayId ?? env.GATEWAY_ID ?? 'gateway-001';
  args.tlsCert = args.tlsCert ?? env.GATEWAY_TLS_CERT ?? null;
  args.tlsKey = args.tlsKey ?? env.GATEWAY_TLS_KEY ?? null;

  if (!Number.isInteger(args.port) || args.port < 0 || args.port > 65535) {
    throw new Error('网关端口必须是 0-65535 的整数');
  }
  if (!args.host.trim() || !args.gatewayId.trim()) {
    throw new Error('网关 host 和 gateway-id 不能为空');
  }

  const loopback = ['127.0.0.1', '::1', 'localhost'].includes(args.host);
  const adminName = env.GATEWAY_ADMIN_NAME ?? 'admin';
  const adminPassword = env.GATEWAY_ADMIN_PASSWORD;
  const keystorePassphrase = env.GATEWAY_KEYSTORE_PASSPHRASE ?? 'home-control-dev';
  const accessPin = env.GATEWAY_ACCESS_PIN;

  if (!adminName.trim()) throw new Error('GATEWAY_ADMIN_NAME 不能为空');
  if (accessPin !== undefined && !/^\d{4,8}$/.test(accessPin)) {
    throw new Error('GATEWAY_ACCESS_PIN 必须是 4-8 位数字');
  }

  // --allow-insecure-lan 且未显式配置管理员口令时，保留一键演示的默认账号；
  // 只要配置了管理员口令或 TLS，就必须满足强口令要求。
  const demoLan = !loopback && args.allowInsecureLan && adminPassword === undefined;
  if (!loopback) {
    if (!args.tlsCert && !args.tlsKey && !args.allowInsecureLan) {
      throw new Error('非回环监听需要 TLS 证书，或显式使用 --allow-insecure-lan 仅限可信局域网');
    }
    if (!demoLan) {
      if ((adminPassword?.trim().length ?? 0) < 12) {
        throw new Error('非回环监听要求 GATEWAY_ADMIN_PASSWORD 至少 12 位');
      }
      if (keystorePassphrase.length < 12 ||
          keystorePassphrase === 'home-control-dev' ||
          keystorePassphrase === adminPassword) {
        throw new Error('非回环监听要求 GATEWAY_KEYSTORE_PASSPHRASE 至少 12 位，且不能与管理员口令相同');
      }
      if (accessPin === '2468') {
        throw new Error('非回环监听不能使用默认门禁 PIN 2468');
      }
    }
  } else if (adminPassword !== undefined && adminPassword.trim().length < 8) {
    throw new Error('管理员口令至少 8 位');
  }

  if (Boolean(args.tlsCert) !== Boolean(args.tlsKey)) {
    throw new Error('TLS 证书和私钥必须同时配置');
  }

  args.loopback = loopback;
  args.adminName = adminName;
  args.accounts = adminPassword === undefined
    ? {}
    : { adminName, adminPassword, demoAccounts: false };
  args.access = accessPin !== undefined
    ? { pin: accessPin }
    : (loopback || demoLan ? {} : { pin: null });
  args.keystorePassphrase = keystorePassphrase;
  return args;
}

async function main() {
  const args = loadConfig(process.argv.slice(2));
  const logger = createLogger({ level: args.log, scope: 'main' });
  const tls = loadTlsConfig({ keyPath: args.tlsKey, certPath: args.tlsCert });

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
      gatewayId: args.gatewayId,
      mqtt: { enabled: args.mqtt, host: '127.0.0.1', port: args.brokerPort },
      keystore: {
        file: join(args.dataDir, 'keys.json'),
        passphrase: args.keystorePassphrase,
      },
      accounts: args.accounts,
      access: args.access,
      lanGateways: args.lan,
      protocolGateways: args.gree.map((host) => {
        const loopback = ['127.0.0.1', 'localhost', '::1'].includes(host.trim());
        return {
          type: 'gree',
          name: '格力模拟协议网关',
          config: {
            host,
            discoveryTimeoutSec: 1.5,
            stateTimeoutSec: 3,
            pollIntervalSec: 5,
            // 模拟器/多数新固件走 CipherV2，缩短先试 V1 的超时；真实设备可通过 App 配置更大值。
            bindTimeoutSec: loopback ? 1 : 10,
          },
        };
      }),
      persistenceFile: args.state,
      simDriver: args.sim,
    },
  });

  await app.start({ withMqtt: args.mqtt });

  const api = new ApiService({ app, upgrades });
  const ws = new GatewayWsServer({
    api,
    app,
    logger: logger.child('ws'),
    host: args.host,
    port: args.port,
    tls,
  });
  const info = await ws.listen();
  const panel = args.panelPort === undefined ? null : createLocalPanel({ api, port: args.panelPort });
  const panelUrl = await panel?.listen();
  const scheme = info.secure ? 'wss' : 'ws';

  console.log('');
  console.log('  家居设备控制系统 · OpenHarmony 网关');
  console.log(`  设备 ${app.registry.listDevices().length} 台 / 区域 ${app.registry.listAreas().length} 个 / 适配器 ${app.adapters.list().length} 个`);
  console.log(`  WebSocket : ${scheme}://${info.host}:${info.port}${args.broker ? `  MQTT: ${args.brokerPort}` : ''}`);
  console.log(`  健康检查  : ${scheme === 'wss' ? 'https' : 'http'}://${info.host}:${info.port}/healthz`);
  if (panelUrl) console.log(`  本地面板  : ${panelUrl}`);
  if (args.accounts.adminPassword) {
    console.log(`  管理员    : ${args.adminName} / GATEWAY_ADMIN_PASSWORD`);
    console.log('  演示账号  : 已关闭（生产/局域网模式）');
  } else {
    console.log('  账户      : admin/admin12345 · member/member12345 · guest/guest12345');
  }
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
