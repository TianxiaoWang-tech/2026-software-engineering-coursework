#!/usr/bin/env node
/**
 * simulator/vendor-gree.mjs
 * 格力厂商协议模拟设备网关（基于开源库 greeclimate 自带的 gree_emulator）。
 *
 * 它监听 UDP 7000（格力局域网协议），用真实协议帧完成发现/绑定/加密通信，
 * 可以被中心网关的 `gree` 协议库 Driver 当作真实格力空调接入。
 *
 * 用法：
 *   node simulator/vendor-gree.mjs
 *   node simulator/vendor-gree.mjs --count 3 --seed my-lab
 *   node simulator/vendor-gree.mjs --profile sim-wb05rt13-v1.54 --mid 10001 --count 2
 *
 * 默认：
 *   使用 simulator/vendor-gree.config.json：监听 127.0.0.1:7000，
 *   2 台带房间名称的模拟格力空调；也可用 --profile/--mid/--count 快速生成。
 * 注意：中心网关的 greeclimate 发现固定使用 UDP 7000，端口一般保持默认。
 */

import { spawn, spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { resolvePython } from '../gateway/drivers/protocol/driver.mjs';

const DEFAULT_CONFIG = fileURLToPath(new URL('./vendor-gree.config.json', import.meta.url));

function parseArgs(argv) {
  const args = {
    listen: '127.0.0.1',
    port: '7000',
    profile: 'sim-wb05df13-v2.01-10001',
    mid: '10001',
    count: '2',
    seed: 'demo',
    config: DEFAULT_CONFIG,
    explicitConfig: false,
    custom: false,
    passthrough: [],
  };
  for (let i = 0; i < argv.length; i += 1) {
    const key = argv[i];
    switch (key) {
      case '--listen':
      case '--host':
        args.listen = argv[++i];
        args.custom = true;
        break;
      case '--port':
        args.port = argv[++i];
        args.custom = true;
        break;
      case '--profile':
        args.profile = argv[++i];
        args.custom = true;
        break;
      case '--mid':
        args.mid = argv[++i];
        args.custom = true;
        break;
      case '--count':
        args.count = argv[++i];
        args.custom = true;
        break;
      case '--seed':
        args.seed = argv[++i];
        args.custom = true;
        break;
      case '--list-profiles':
      case '--help':
      case '-h':
        args.passthrough.push(key);
        break;
      case '--config':
        args.config = argv[++i];
        args.explicitConfig = true;
        break;
      default:
        args.passthrough.push(key);
        break;
    }
  }
  return args;
}

const argv = process.argv.slice(2);
const opts = parseArgs(argv);
const python = resolvePython();

let emulatorArgs;
if (opts.passthrough.includes('--list-profiles') || opts.passthrough.includes('--help') || opts.passthrough.includes('-h')) {
  emulatorArgs = ['-u', '-m', 'gree_emulator', ...opts.passthrough];
} else if (opts.explicitConfig || !opts.custom) {
  emulatorArgs = ['-u', '-m', 'gree_emulator', '--config', opts.config];
} else {
  emulatorArgs = [
    '-u',
    '-m',
    'gree_emulator',
    '--listen',
    opts.listen,
    '--port',
    String(opts.port),
    '--profile',
    opts.profile,
    '--mid',
    String(opts.mid),
    '--count',
    String(opts.count),
    '--seed',
    opts.seed,
    ...opts.passthrough,
  ];
}

const probe = spawnSync(python, ['-c', 'import gree_emulator'], { stdio: 'ignore', windowsHide: true });
if (probe.status !== 0) {
  console.error('未安装 greeclimate（包含 gree_emulator）。请先执行：');
  console.error('  python -m pip install -r gateway/drivers/python/requirements.txt');
  process.exit(1);
}

console.log(`[gree-emulator] Python: ${python}`);
if (!emulatorArgs.includes('--list-profiles') && !emulatorArgs.includes('--help') && !emulatorArgs.includes('-h')) {
  if (emulatorArgs.includes('--config')) {
    console.log(`[gree-emulator] 配置: ${emulatorArgs[emulatorArgs.indexOf('--config') + 1]}`);
  } else {
    console.log(`[gree-emulator] 模拟设备: ${opts.count} 台，UDP ${opts.listen}:${opts.port}，profile=${opts.profile}，mid=${opts.mid}，seed=${opts.seed}`);
  }
}

const child = spawn(python, emulatorArgs, { stdio: 'inherit', windowsHide: false });
child.on('error', (err) => {
  console.error(`[gree-emulator] 启动失败: ${err.message}`);
  process.exit(1);
});
child.on('exit', (code, signal) => {
  if (signal) process.kill(process.pid, signal);
  else process.exit(code ?? 0);
});

const shutdown = () => {
  if (child.exitCode === null) child.kill();
};
process.on('SIGINT', shutdown);
process.on('SIGTERM', shutdown);
