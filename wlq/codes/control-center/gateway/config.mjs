import { resolve } from 'node:path';
import { parseArgs } from 'node:util';

const options = {
  host: { type: 'string' },
  port: { type: 'string' },
  'data-dir': { type: 'string' },
  'gateway-id': { type: 'string' },
  'tls-key': { type: 'string' },
  'tls-cert': { type: 'string' },
  'allow-insecure-lan': { type: 'boolean' },
  'no-sim': { type: 'boolean' },
  mqtt: { type: 'boolean' },
  'mqtt-host': { type: 'string' },
  broker: { type: 'boolean' },
  'broker-port': { type: 'string' },
  log: { type: 'string' },
  help: { type: 'boolean', short: 'h' },
};

function portNumber(value, label, min = 0) {
  if (!/^\d+$/.test(value) || Number(value) < min || Number(value) > 65535) {
    throw new Error(`${label} must be an integer between ${min} and 65535`);
  }
  return Number(value);
}

export function loadConfig(argv, env = process.env) {
  const { values } = parseArgs({ args: argv, options });
  if (values.help) return { help: true };

  const host = values.host ?? env.GATEWAY_HOST ?? '127.0.0.1';
  const port = portNumber(values.port ?? env.GATEWAY_PORT ?? '8765', 'Gateway port');
  const dataDir = resolve(values['data-dir'] ?? env.GATEWAY_DATA_DIR ?? '.runtime');
  const gatewayId = values['gateway-id'] ?? env.GATEWAY_ID ?? 'gateway-001';
  const log = values.log ?? env.GATEWAY_LOG ?? 'info';
  const simulation = !values['no-sim'];
  if (!host.trim() || !gatewayId.trim()) throw new Error('Gateway host and ID must not be empty');
  if (!['debug', 'info', 'warn', 'error', 'silent'].includes(log)) throw new Error('Invalid gateway log level');

  const keyPath = values['tls-key'] ?? env.GATEWAY_TLS_KEY;
  const certPath = values['tls-cert'] ?? env.GATEWAY_TLS_CERT;
  if (Boolean(keyPath) !== Boolean(certPath)) throw new Error('Configure both TLS key and certificate');

  const loopback = ['127.0.0.1', '::1', 'localhost'].includes(host);
  const adminName = env.GATEWAY_ADMIN_NAME ?? 'admin';
  const adminPassword = env.GATEWAY_ADMIN_PASSWORD;
  const passphrase = env.GATEWAY_KEYSTORE_PASSPHRASE;
  if (!adminName.trim()) throw new Error('GATEWAY_ADMIN_NAME must not be empty');
  if (!loopback) {
    if (!certPath && !values['allow-insecure-lan']) {
      throw new Error('Non-loopback listeners require TLS or --allow-insecure-lan for a trusted demo network');
    }
    if ((adminPassword?.trim().length ?? 0) < 12) {
      throw new Error('GATEWAY_ADMIN_PASSWORD must be at least 12 characters for a non-loopback listener');
    }
    const usablePassphrase = (passphrase?.trim().length ?? 0) >= 12 &&
      passphrase !== adminPassword && passphrase !== 'home-control-dev';
    if (!usablePassphrase) {
      throw new Error('GATEWAY_KEYSTORE_PASSPHRASE must be at least 12 characters and differ from the administrator password');
    }
  }
  if (passphrase !== undefined && passphrase.trim().length < 8) {
    throw new Error('GATEWAY_KEYSTORE_PASSPHRASE must be at least 8 characters');
  }
  if (adminPassword !== undefined && !adminPassword.trim()) throw new Error('GATEWAY_ADMIN_PASSWORD must not be empty');

  const broker = Boolean(values.broker);
  const mqtt = {
    enabled: broker || Boolean(values.mqtt),
    host: values['mqtt-host'] ?? env.GATEWAY_MQTT_HOST ?? '127.0.0.1',
    port: portNumber(values['broker-port'] ?? env.GATEWAY_MQTT_PORT ?? '1883', 'MQTT port', broker ? 0 : 1),
    username: env.GATEWAY_MQTT_USERNAME,
    password: env.GATEWAY_MQTT_PASSWORD,
  };
  if (mqtt.enabled && !mqtt.host.trim()) throw new Error('MQTT host must not be empty');
  if (broker && (mqtt.host !== '127.0.0.1' || mqtt.username !== undefined || mqtt.password !== undefined)) {
    throw new Error('The embedded broker is loopback-only. Use --mqtt without --broker for an external broker');
  }
  if (mqtt.enabled && mqtt.password !== undefined && !mqtt.username) throw new Error('MQTT password requires an MQTT username');

  const configuredPin = env.GATEWAY_ACCESS_PIN;
  if (configuredPin !== undefined && (!/^\d{4,8}$/.test(configuredPin) || (!loopback && configuredPin === '2468'))) {
    throw new Error('GATEWAY_ACCESS_PIN must be 4–8 digits and cannot be the demo PIN for a non-loopback listener');
  }
  const access = configuredPin !== undefined ? { pin: configuredPin } : loopback ? {} : { pin: null };
  const accounts = adminPassword === undefined ? {} : { adminName, adminPassword, demoAccounts: false };
  return { host, port, dataDir, gatewayId, log, simulation, keyPath, certPath, broker, mqtt, accounts, access, passphrase };
}
