#!/usr/bin/env node
import { join } from 'node:path';
import { GatewayApp } from './app.mjs';
import { loadConfig } from './config.mjs';
import { createLogger } from './core/log.mjs';
import { MqttBroker } from './drivers/mqtt/broker.mjs';
import { ApiService } from './services/api.mjs';
import { GatewayWsServer, loadTlsConfig } from './services/ws.mjs';

async function main() {
  const args = loadConfig(process.argv.slice(2));
  if (args.help) {
    console.log(`Usage: node gateway/main.mjs [options]
  --host ADDRESS         WebSocket bind address (default 127.0.0.1)
  --port PORT            WebSocket port (default 8765)
  --gateway-id ID        Identifier returned to clients (default gateway-001)
  --data-dir PATH        Keystore directory (default .runtime)
  --tls-cert PATH        PEM server certificate
  --tls-key PATH         PEM server private key
  --allow-insecure-lan   Allow ws:// on a trusted demo network
  --no-sim              Disable in-process demo devices and scenarios
  --mqtt                Connect to an external MQTT broker
  --mqtt-host ADDRESS   External MQTT broker address (default 127.0.0.1)
  --broker              Start the loopback-only demo MQTT broker and enable MQTT
  --broker-port PORT    MQTT port (default 1883)
  --log LEVEL           debug, info, warn, error, silent
Non-loopback listeners require GATEWAY_ADMIN_PASSWORD and GATEWAY_KEYSTORE_PASSPHRASE.
Set GATEWAY_ACCESS_PIN to enable unlocking from a non-loopback listener.`);
    return;
  }

  const logger = createLogger({ level: args.log, scope: 'main' });
  const tls = loadTlsConfig(args);
  let broker;
  let app;
  let ws;
  async function close() {
    try {
      await ws?.close();
    } finally {
      try {
        await app?.stop();
      } finally {
        await broker?.close();
      }
    }
  }

  try {
    if (args.broker) {
      broker = new MqttBroker({ port: args.mqtt.port, logger: logger.child('broker') });
      args.mqtt.port = (await broker.listen()).port;
    }
    app = new GatewayApp({
      logger,
      config: {
        gatewayId: args.gatewayId,
        simulation: args.simulation,
        accounts: args.accounts,
        access: args.access,
        mqtt: args.mqtt,
        keystore: { file: join(args.dataDir, 'keys.json'), passphrase: args.passphrase ?? 'home-control-dev' },
      },
    });
    await app.start();
    const api = new ApiService({ app });
    ws = new GatewayWsServer({ api, app, logger: logger.child('ws'), host: args.host, port: args.port, tls });
    const info = await ws.listen();
    const host = info.host.includes(':') ? `[${info.host}]` : info.host;
    console.log(`  网关 ${args.gatewayId} · 设备 ${app.registry.listDevices().length} 台`);
    console.log(`  WebSocket : ${info.secure ? 'wss' : 'ws'}://${host}:${info.port}`);
    if (args.mqtt.enabled) console.log(`  MQTT      : ${args.mqtt.host}:${args.mqtt.port}`);
    if (args.accounts.demoAccounts !== false) console.log('  本机演示账户已启用');
  } catch (err) {
    await close();
    throw err;
  }

  let shutdownStarted = false;
  const shutdown = async (signal) => {
    if (shutdownStarted) return;
    shutdownStarted = true;
    logger.info(`收到 ${signal}，正在关闭…`);
    try {
      await close();
    } catch (err) {
      console.error('关闭失败:', err.message);
      process.exitCode = 1;
    }
  };
  process.on('SIGINT', () => shutdown('SIGINT'));
  process.on('SIGTERM', () => shutdown('SIGTERM'));
}

main().catch((err) => {
  console.error('启动失败:', err.message);
  process.exitCode = 1;
});
