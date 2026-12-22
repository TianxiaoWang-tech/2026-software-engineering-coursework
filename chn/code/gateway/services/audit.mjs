import { appendFileSync, mkdirSync, readFileSync, readdirSync, unlinkSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { AppError, ErrorCode } from '../core/errors.mjs';

export const AUDIT_RETENTION_MS = 180 * 24 * 60 * 60 * 1000;
const EXPORT_LIMIT = 10_000_000;
const dayOf = at => new Date(at).toISOString().slice(0, 10);
const digest = line => createHash('sha256').update(line).digest('hex');
const aadFor = (day, previous) => `a9-audit-v1:${day}:${previous}`;

/** 按 UTC 日分文件。每条认证密文绑定日期与上一条记录。 */
export class AuditJournal {
  constructor({ directory, keystore, now }) {
    Object.assign(this, { directory, keystore, now });
    this.tails = new Map();
    this.prunedOn = '';
  }

  prune() {
    mkdirSync(this.directory, { recursive: true, mode: 0o700 });
    const today = dayOf(this.now());
    const firstDay = dayOf(this.now() - AUDIT_RETENTION_MS);
    const days = [];
    for (const file of readdirSync(this.directory).sort()) {
      if (!/^\d{4}-\d{2}-\d{2}\.jsonl$/.test(file)) continue;
      const day = file.slice(0, 10);
      if (day < firstDay) {
        unlinkSync(join(this.directory, file));
        this.tails.delete(day);
      } else {
        days.push(day);
      }
    }
    this.prunedOn = today;
    return days;
  }

  load() {
    const records = [];
    const cutoff = this.now() - AUDIT_RETENTION_MS;
    for (const day of this.prune()) {
      let previous = 'start';
      const contents = readFileSync(join(this.directory, `${day}.jsonl`), 'utf8');
      for (const line of contents ? contents.replace(/\n$/, '').split('\n') : []) {
        try {
          const record = this.keystore.open(JSON.parse(line), { aad: aadFor(day, previous) });
          if (!['audit', 'access'].includes(record.kind) || dayOf(record.entry.at) !== day) throw new Error('record');
          if (record.entry.at > cutoff) records.push(record);
        } catch {
          throw new Error(`审计日志完整性校验失败：${day}.jsonl`);
        }
        previous = digest(line);
      }
      this.tails.set(day, previous);
    }
    return records;
  }

  append(kind, entry) {
    const day = dayOf(entry.at);
    if (day !== this.prunedOn) this.prune();
    const frame = this.keystore.seal({ kind, entry }, { aad: aadFor(day, this.tails.get(day) ?? 'start') });
    const line = JSON.stringify(frame);
    appendFileSync(join(this.directory, `${day}.jsonl`), line + '\n', { mode: 0o600, flush: true });
    this.tails.set(day, digest(line));
  }
}

export function auditRange({ from, to, deviceId, result } = {}, now) {
  if ((from !== undefined && !Number.isSafeInteger(from)) || (to !== undefined && !Number.isSafeInteger(to))
    || (from !== undefined && to !== undefined && from >= to)) {
    throw new AppError('日志时间范围无效', { code: ErrorCode.BAD_PARAMS });
  }
  if ((deviceId !== undefined && (typeof deviceId !== 'string' || !deviceId || deviceId.length > 256))
    || (result !== undefined && !['success', 'failure'].includes(result))) {
    throw new AppError('日志设备或结果筛选无效', { code: ErrorCode.BAD_PARAMS });
  }
  const cutoff = now - AUDIT_RETENTION_MS;
  return entry => entry.at > cutoff && (from === undefined || entry.at >= from) && (to === undefined || entry.at < to)
    && (deviceId === undefined || (entry.deviceId ?? entry.target) === deviceId)
    && (result === undefined || entry.result === result);
}

export function pageLogs(records, { limit = 50, beforeId } = {}, accepts) {
  if (!Number.isSafeInteger(limit) || limit < 1 || limit > 200
    || (beforeId !== undefined && typeof beforeId !== 'string')) {
    throw new AppError('日志分页参数无效', { code: ErrorCode.BAD_PARAMS });
  }
  let start = records.length - 1;
  if (beforeId !== undefined) start = records.findIndex(entry => entry.id === beforeId && accepts(entry)) - 1;
  const logs = [];
  for (let i = start; i >= 0; i -= 1) {
    if (!accepts(records[i])) continue;
    if (logs.length === limit) return { logs, nextBeforeId: logs.at(-1).id };
    logs.push(records[i]);
  }
  return { logs };
}

export function exportLogs(records, accepts) {
  const lines = [];
  let bytes = 0;
  for (let index = records.length - 1; index >= 0; index -= 1) {
    if (!accepts(records[index])) continue;
    const line = JSON.stringify(records[index]) + '\n';
    bytes += Buffer.byteLength(line);
    if (bytes > EXPORT_LIMIT) throw new AppError('导出超过 10 MB，请缩小时间范围', { code: ErrorCode.BAD_PARAMS });
    lines.push(line);
  }
  return { format: 'jsonl', content: lines.join(''), count: lines.length };
}
