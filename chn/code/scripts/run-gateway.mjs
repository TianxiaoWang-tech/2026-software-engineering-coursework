#!/usr/bin/env node
import { fork } from 'node:child_process';
import { createPublicKey } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { readReleaseState, verifyStagedEntry, writeReleaseState } from '../gateway/services/upgrade.mjs';

const base = fileURLToPath(new URL('../gateway/main.mjs', import.meta.url));
const directory = resolve(process.env.GATEWAY_RELEASE_DIR ?? '.runtime/releases');
const keyPath = process.env.GATEWAY_RELEASE_PUBLIC_KEY;
const publicKey = keyPath ? createPublicKey(readFileSync(keyPath)) : null;
let child;
let stopping = false;

function stop() {
  if (stopping) return;
  stopping = true;
  if (child?.connected) child.send({ type: 'gateway.shutdown' });
  setTimeout(() => child?.kill(), 5000).unref();
}
process.on('SIGINT', stop);
process.on('SIGTERM', stop);
if (process.send) {
  process.on('message', message => { if (message?.type === 'gateway.shutdown') stop(); });
  process.on('disconnect', stop);
}

function run(entry, release, onReady) {
  return new Promise(resolveExit => {
    let ready = false;
    child = fork(entry, process.argv.slice(2), {
      env: { ...process.env, GATEWAY_RELEASE_DIR: directory, GATEWAY_RELEASE_NUMBER: String(release) },
      stdio: ['inherit', 'inherit', 'inherit', 'ipc'],
    });
    const timer = setTimeout(() => { if (!ready) child.kill(); }, 40_000);
    child.on('message', message => {
      if (ready || message?.type !== 'gateway.ready') return;
      if (stopping) return;
      try {
        onReady?.();
        ready = true;
        clearTimeout(timer);
      } catch (error) {
        console.error('无法写入升级结果', error.message);
        child.kill();
      }
    });
    child.once('error', error => { console.error(error.message); });
    child.once('close', code => {
      clearTimeout(timer);
      child = null;
      resolveExit(code ?? 1);
    });
  });
}

async function main() {
  while (!stopping) {
    const state = readReleaseState(directory);
    if (state.phase === 'restarting') {
      let activated = false;
      try {
        const entry = verifyStagedEntry(directory, state.candidate, publicKey);
        const code = await run(entry, state.candidate.release, () => {
          writeReleaseState(directory, {
            active: state.candidate, candidate: null, phase: 'active', updatedAt: Date.now(),
          });
          activated = true;
        });
        if (stopping) return 0;
        if (activated && readReleaseState(directory).phase !== 'restarting') return code;
      } catch (error) {
        console.error('候选版本无法启动', error.message);
      }
      if (!activated) {
        writeReleaseState(directory, {
          ...state, phase: 'rolled-back', candidate: null, message: '候选版本启动或校验失败，已恢复原版本',
          updatedAt: Date.now(),
        });
      }
      continue;
    }
    if (state.phase === 'downloading') {
      writeReleaseState(directory, {
        ...state, phase: 'failed', message: '下载中断，请重新检查升级', updatedAt: Date.now(),
      });
    }
    const entry = state.active ? verifyStagedEntry(directory, state.active, publicKey) : base;
    const code = await run(entry, state.active?.release ?? 0);
    if (stopping) return 0;
    if (readReleaseState(directory).phase !== 'restarting') return code;
  }
  return 0;
}

process.exitCode = await main();
if (process.connected) process.disconnect();
