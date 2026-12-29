/**
 * gateway/services/persistence.mjs
 * 网关侧持久化：成员、ACL、网关配置、自动化、场景、设备名称/区域覆盖。
 *
 * 客户端不落盘任何业务数据；管理员/普通用户只是通过 WebSocket 请求网关数据。
 * 持久化文件默认在网关工作目录的 .runtime/gateway-state.json，属于网关本地文件。
 */

import fs from 'node:fs';
import path from 'node:path';

const STATE_FORMAT = 'a9-gateway-state-v1';

export class PersistenceService {
  constructor({ file, logger = null, debounceMs = 200 }) {
    this.file = file;
    this.logger = logger;
    this.debounceMs = debounceMs;
    this.timer = null;
  }

  load(keystore = this.keystore) {
    if (!this.file) return null;
    this.keystore = keystore;
    try {
      if (!fs.existsSync(this.file)) return null;
      const raw = fs.readFileSync(this.file, 'utf8');
      const data = JSON.parse(raw);
      if (data?.format === STATE_FORMAT) return this.keystore.open(data, { aad: STATE_FORMAT });
      if (data?.version !== 1) throw new Error('状态格式不受支持');
      this.logger?.info(`state loaded: ${this.file}`);
      return data;
    } catch (err) {
      throw new Error(`无法读取网关状态文件 ${this.file}`, { cause: err });
    }
  }

  save(data) {
    if (!this.file) return true;
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      const tmp = `${this.file}.tmp`;
      const frame = this.keystore.seal(data, { aad: STATE_FORMAT });
      fs.writeFileSync(tmp, JSON.stringify({ format: STATE_FORMAT, ...frame }), { mode: 0o600, flush: true });
      fs.renameSync(tmp, this.file);
      return true;
    } catch (err) {
      this.logger?.warn(`state save failed (${this.file}): ${err.message}`);
      return false;
    }
  }

  /** 变更频繁时合并写入；进程退出前调用 flush()。 */
  schedule(getData) {
    if (!this.file) return;
    if (this.timer) clearTimeout(this.timer);
    this.timer = setTimeout(() => {
      this.timer = null;
      this.save(getData());
    }, this.debounceMs);
    if (typeof this.timer.unref === 'function') this.timer.unref();
  }

  flush(getData) {
    if (!this.file) return true;
    if (this.timer) {
      clearTimeout(this.timer);
      this.timer = null;
    }
    return this.save(getData());
  }
}
