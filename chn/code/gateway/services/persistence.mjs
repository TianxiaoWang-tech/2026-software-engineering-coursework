/**
 * gateway/services/persistence.mjs
 * 网关侧持久化：成员、ACL、网关配置、自动化、场景、设备名称/区域覆盖。
 *
 * 客户端不落盘任何业务数据；管理员/普通用户只是通过 WebSocket 请求网关数据。
 * 持久化文件默认在网关工作目录的 .runtime/gateway-state.json，属于网关本地文件。
 */

import fs from 'node:fs';
import path from 'node:path';

export class PersistenceService {
  constructor({ file, logger = null, debounceMs = 200 }) {
    this.file = file;
    this.logger = logger;
    this.debounceMs = debounceMs;
    this.timer = null;
  }

  load() {
    if (!this.file) return null;
    try {
      if (!fs.existsSync(this.file)) return null;
      const raw = fs.readFileSync(this.file, 'utf8');
      if (!raw.trim()) return null;
      const data = JSON.parse(raw);
      this.logger?.info(`state loaded: ${this.file}`);
      return data;
    } catch (err) {
      this.logger?.warn(`state load failed (${this.file}): ${err.message}`);
      return null;
    }
  }

  save(data) {
    if (!this.file) return true;
    try {
      fs.mkdirSync(path.dirname(this.file), { recursive: true });
      const tmp = `${this.file}.tmp`;
      fs.writeFileSync(tmp, JSON.stringify(data, null, 2), 'utf8');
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
