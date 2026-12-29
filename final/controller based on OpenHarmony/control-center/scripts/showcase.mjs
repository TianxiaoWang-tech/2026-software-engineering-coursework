// Local-only demonstration of real gateway events, using the built-in nine-device simulator.
import { createInterface } from 'node:readline';
import { mkdtemp, rm, rmdir } from 'node:fs/promises';
import { randomUUID } from 'node:crypto';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { GatewayApp } from '../gateway/app.mjs';
import { ApiService } from '../gateway/services/api.mjs';
import { GatewayWsServer } from '../gateway/services/ws.mjs';

const dir = await mkdtemp(join(tmpdir(), 'a9-demo-'));
const file = join(dir, 'keys.json');
const app = new GatewayApp({ config: { logLevel: 'silent', keystore: { file, passphrase: randomUUID() } } });
const host = '127.0.0.1', port = 8877;
const ws = new GatewayWsServer({ app, api: new ApiService({ app }), host, port });
const lamp = 'sim-light-corridor';
const scene = 'scene-home';
const clock = new Date();
clock.setHours(23, 0, 0, 0);
let base = Date.now();
app.lighting.now = () => clock.getTime() + Date.now() - base;

async function run(key) {
  if (key === '1' || key === '2') {
    app.sim.setAvailability(lamp, key === '2');
    console.log(key === '1' ? '走廊灯离线，请打开看板的告警中心。' : '走廊灯恢复，请查看已恢复记录。');
  } else if (key === '9' || key === '0') {
    app.sim.setAvailability('ac-gree-living', key === '0');
    console.log(key === '9' ? '客厅空调离线，请预览回家场景。' : '客厅空调已上线，可在场景回执中确认补做未下发的动作。');
  } else if (key === '3' || key === '4') {
    const lux = key === '3' ? 80 : 20;
    app.sim.triggerMotion('sim-motion-corridor', { lux });
    console.log('模拟夜间有人经过，照度 ' + lux + ' lx。请在照明中心查看走廊灯。');
  } else if (key === '5') {
    base -= 120001;
    await app.lighting.autoOff('corridor');
    console.log('照明测试时钟快进两分钟，已检查无人关灯。');
  } else if (key === '6') {
    const record = await app.scenes.run(scene);
    console.log('回家场景完成，成功 ' + record.results.filter(r => r.ok).length + '/' + record.results.length);
  } else if (key === '7' || key === '8') {
    const sensor = 'sim-sensor-living';
    const state = app.sim.devices.get(sensor).state;
    Object.assign(state, key === '7' ? { temperature: 36, humidity: 75 } : { temperature: 26, humidity: 45 });
    app.registry.setState(sensor, { temperature: state.temperature, humidity: state.humidity });
    console.log('模拟温湿度上报', state.temperature, '℃', state.humidity, '%');
  } else {
    console.log('请输入 0 至 9 或 q。');
  }
}

try {
  await app.start({ withMqtt: false });
  await ws.listen();
  console.log('九设备仿真网关 127.0.0.1:8877，手机登录页选择演示账号。仅照明时钟从 23:00 开始。');
  console.log('1 走廊灯离线    2 恢复在线    3 有人经过 80 lx    4 有人经过 20 lx');
  console.log('5 快进两分钟    6 回家场景    7 模拟高温高湿        8 恢复正常');
  console.log('9 客厅空调离线  0 恢复客厅空调');
  console.log('输入数字后回车。输入 q 退出并丢弃本次仿真状态。');
  const input = createInterface({ input: process.stdin, crlfDelay: Infinity });
  for await (const line of input) {
    const key = line.trim().toLowerCase();
    if (key === 'q') break;
    await run(key);
  }
} finally {
  await ws.close();
  await app.stop();
  await rm(file, { force: true });
  await rmdir(dir);
}
// A Windows terminal may retain an input handle after readline closes.
// All gateway, WebSocket and temporary storage cleanup has finished here.
process.exit(0);
