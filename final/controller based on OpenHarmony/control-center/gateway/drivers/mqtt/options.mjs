import { readFileSync } from 'node:fs';

export function loadMqttOptions({ host = '127.0.0.1', port, secure = false, caPath }, env = process.env) {
  const actualPort = port === undefined ? (secure ? 8883 : 1883) : Number(port);
  if (!host || /[\s/]/.test(host)) throw new Error('请填写 Broker 主机名或 IP 地址');
  if (!Number.isInteger(actualPort) || actualPort < 1 || actualPort > 65535) throw new Error('MQTT 端口无效');
  if (caPath !== undefined && !secure) throw new Error('配置 MQTT CA 时必须启用 TLS');
  const username = env.MQTT_USERNAME;
  const password = env.MQTT_PASSWORD;
  if (password !== undefined && !username) throw new Error('MQTT_PASSWORD 需要配合 MQTT_USERNAME');
  if (username !== undefined && !secure) throw new Error('配置 MQTT 账户时必须启用 TLS');
  const tls = secure ? { ca: caPath === undefined ? undefined : readFileSync(caPath) } : null;
  return { host, port: actualPort, tls, username, password };
}

export function mqttEndpoint({ host, port, tls }) {
  return `${tls ? 'mqtts' : 'mqtt'}://${host.includes(':') ? `[${host}]` : host}:${port}`;
}
