import { createPublicKey, verify } from 'node:crypto';
import { existsSync, lstatSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, renameSync, writeFileSync } from 'node:fs';
import { basename, join, relative, sep } from 'node:path';
import { AppError, ErrorCode } from '../core/errors.mjs';

const MAX_BYTES = 8_000_000;
const ENTRY = 'gateway/main.mjs';
const FILE_PATH = /^gateway\/(?:[a-z0-9_-]+\/)*[a-z0-9_-]+\.(?:mjs|js|json|html|css)$/;

function failure(message, code = ErrorCode.BAD_PARAMS) {
  return new AppError(message, { code });
}

export function readReleaseState(directory) {
  if (!directory) return { phase: 'idle', active: null, candidate: null };
  const file = join(directory, 'release-state.json');
  return existsSync(file) ? JSON.parse(readFileSync(file, 'utf8')) : readReleaseState();
}

export function writeReleaseState(directory, state) {
  mkdirSync(directory, { recursive: true, mode: 0o700 });
  const file = join(directory, 'release-state.json');
  writeFileSync(file + '.tmp', JSON.stringify(state), { mode: 0o600, flush: true });
  renameSync(file + '.tmp', file);
}

export function releaseEntry(directory, candidate) {
  if (!Number.isSafeInteger(candidate?.release) || !/^release-[1-9]\d*-[A-Za-z0-9]+$/.test(candidate.directory)
    || !candidate.directory.startsWith(`release-${candidate.release}-`)) {
    throw failure('升级记录无效');
  }
  return join(directory, candidate.directory, ENTRY);
}

function decodeRelease(raw, publicKey, current) {
  const { content, signature } = JSON.parse(raw);
  if (typeof content !== 'string' || typeof signature !== 'string') throw failure('升级包格式无效');
  const payload = Buffer.from(content, 'base64');
  if (!verify(null, payload, publicKey, Buffer.from(signature, 'base64'))) throw failure('升级包签名无效');
  const { release, files } = JSON.parse(payload);
  if (!Number.isSafeInteger(release) || release < 1 || release <= current) throw failure('升级版本号必须高于当前版本');
  if (!files || typeof files[ENTRY] !== 'string') throw failure('升级包缺少网关入口');
  for (const [name, code] of Object.entries(files)) {
    if (!FILE_PATH.test(name) || typeof code !== 'string'
      || name.split('/').some(part => /^(?:con|prn|aux|nul|com[1-9]|lpt[1-9])(?:\.|$)/.test(part))) {
      throw failure('升级包包含无效文件路径');
    }
  }
  return { release, files, content, signature };
}

async function download(fetchRelease, url) {
  const response = await fetchRelease(url, { redirect: 'error', signal: AbortSignal.timeout(30_000) });
  if (!response.ok || !response.body) throw failure('无法下载升级包', ErrorCode.OFFLINE);
  let bytes = 0;
  const chunks = [];
  for await (const chunk of response.body) {
    bytes += chunk.length;
    if (bytes > MAX_BYTES) throw failure('升级包超过 8 MB');
    chunks.push(chunk);
  }
  return Buffer.concat(chunks).toString('utf8');
}

export class ReleaseService {
  constructor({ directory, publicKey, url, current = 0, restart, fetchRelease = fetch } = {}) {
    this.directory = directory;
    this.publicKey = publicKey ? (publicKey.type === 'public' ? publicKey : createPublicKey(publicKey)) : null;
    this.url = url;
    this.current = current;
    this.restart = restart;
    this.fetchRelease = fetchRelease;
    this.downloading = false;
    if (url && (new URL(url).protocol !== 'https:' || this.publicKey?.asymmetricKeyType !== 'ed25519' || !directory)) {
      throw new Error('在线升级需要 HTTPS 地址、Ed25519 公钥与独立升级目录');
    }
  }

  getStatus() {
    const status = readReleaseState(this.directory);
    return { ...status, current: this.current, enabled: Boolean(this.url), canApply: Boolean(this.restart) };
  }

  async stage() {
    if (!this.url) throw failure('在线升级未配置', ErrorCode.UNSUPPORTED);
    const previous = readReleaseState(this.directory);
    if (this.downloading || previous.phase === 'restarting') throw failure('已有升级任务正在执行');
    if (previous.phase === 'staged') return this.getStatus();
    this.downloading = true;
    try {
      writeReleaseState(this.directory, { ...previous, phase: 'downloading', candidate: null, updatedAt: Date.now() });
      const raw = await download(this.fetchRelease, this.url);
      const { release, files, content, signature } = decodeRelease(raw, this.publicKey, this.current);
      const prefix = `release-${release}-`;
      const target = mkdtempSync(join(this.directory, prefix));
      for (const [name, code] of Object.entries(files)) {
        const parts = name.split('/');
        const folder = join(target, ...parts.slice(0, -1));
        mkdirSync(folder, { recursive: true, mode: 0o700 });
        writeFileSync(join(folder, parts.at(-1)), code, { mode: 0o600, flag: 'wx' });
      }
      writeFileSync(join(target, 'signed-release.json'), JSON.stringify({ content, signature }), { mode: 0o600 });
      const candidate = { release, directory: basename(target) };
      writeReleaseState(this.directory, { active: previous.active, candidate, phase: 'staged', updatedAt: Date.now() });
      return this.getStatus();
    } catch (error) {
      const message = error instanceof AppError ? error.message : '升级包读取、验证或写入失败';
      writeReleaseState(this.directory, { active: previous.active, candidate: null, phase: 'failed', message, updatedAt: Date.now() });
      throw failure(message, error.code === ErrorCode.OFFLINE ? ErrorCode.OFFLINE : ErrorCode.BAD_PARAMS);
    } finally {
      this.downloading = false;
    }
  }

  apply() {
    const status = readReleaseState(this.directory);
    if (!this.restart) throw failure('需由受管网关启动器启动后才能应用升级', ErrorCode.UNSUPPORTED);
    if (status.phase !== 'staged') throw failure('没有待应用的升级包');
    if (status.candidate.release <= this.current) throw failure('升级版本号必须高于当前版本');
    writeReleaseState(this.directory, { ...status, phase: 'restarting', updatedAt: Date.now() });
    this.restart();
    return this.getStatus();
  }
}

/** 运行前复验签名和将要执行的文件，防止候选版本暂存后被修改。 */
export function verifyStagedEntry(directory, candidate, publicKey) {
  const entry = releaseEntry(directory, candidate);
  const root = join(directory, candidate.directory);
  if (!lstatSync(root).isDirectory()) throw failure('暂存目录无效');
  const raw = readFileSync(join(root, 'signed-release.json'), 'utf8');
  const { release, files } = decodeRelease(raw, publicKey, candidate.release - 1);
  if (release !== candidate.release) throw failure('暂存版本号不一致');
  for (const item of readdirSync(root, { recursive: true, withFileTypes: true })) {
    if (item.isDirectory()) continue;
    const name = relative(root, join(item.parentPath ?? item.path, item.name)).split(sep).join('/');
    if (!item.isFile() || (name !== 'signed-release.json' && !Object.hasOwn(files, name))) {
      throw failure('暂存目录包含未签名文件');
    }
  }
  for (const [name, content] of Object.entries(files)) {
    if (readFileSync(join(root, name), 'utf8') !== content) throw failure('暂存文件已改变');
  }
  return entry;
}
