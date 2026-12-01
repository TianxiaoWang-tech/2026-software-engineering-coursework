/**
 * gateway/security/users.mjs
 * 本地账户与登录策略（FR-7.1 / FR-7.2）。
 * 口令只以 scrypt 加盐哈希保存；连续失败 5 次锁定 5 分钟。
 */

import { AppError, ErrorCode } from '../core/errors.mjs';
import { hashPassword, verifyPassword, randomId } from './crypto.mjs';

const MAX_FAILURES = 5;
const LOCK_MS = 5 * 60 * 1000;
const VALID_ROLES = new Set(['admin', 'member', 'guest']);

export class UserStore {
  constructor({ now = () => Date.now(), logger = null } = {}) {
    this.now = now;
    this.logger = logger;
    /** @type {Map<string, any>} name -> user */
    this.byName = new Map();
    /** @type {Map<string, any>} id -> user */
    this.byId = new Map();
    /** @type {Map<string, {count:number, lockUntil:number}>} */
    this.failures = new Map();
  }

  create({ name, password, role = 'member', displayName = '' }) {
    if (!name) throw new AppError('user.name is required', { code: ErrorCode.BAD_PARAMS });
    if (!password || String(password).length < 6) {
      throw new AppError('口令至少 6 位', { code: ErrorCode.BAD_PARAMS });
    }
    if (this.byName.has(name)) throw new AppError('user already exists', { code: ErrorCode.BAD_PARAMS });
    if (!VALID_ROLES.has(role)) throw new AppError(`非法角色: ${role}`, { code: ErrorCode.BAD_PARAMS });
    const { hash, salt } = hashPassword(password);
    const user = {
      id: randomId('u_'),
      name,
      displayName: displayName || name,
      role,
      enabled: true,
      passwordHash: hash,
      salt,
      createdAt: this.now(),
      updatedAt: this.now(),
    };
    this.byName.set(name, user);
    this.byId.set(user.id, user);
    return user;
  }

  getByName(name) {
    return this.byName.get(name);
  }

  getById(id) {
    return this.byId.get(id);
  }

  list() {
    return [...this.byName.values()];
  }

  /** 持久化用：包含口令哈希/盐，只允许写网关本地状态文件。 */
  toJSON() {
    return this.list().map((u) => ({
      id: u.id,
      name: u.name,
      displayName: u.displayName,
      role: u.role,
      enabled: u.enabled !== false,
      passwordHash: u.passwordHash,
      salt: u.salt,
      createdAt: u.createdAt,
      updatedAt: u.updatedAt,
    }));
  }

  load(list) {
    if (!Array.isArray(list)) return;
    this.byName.clear();
    this.byId.clear();
    for (const item of list) {
      if (!item?.id || !item?.name || !item?.passwordHash || !item?.salt) continue;
      const user = {
        id: item.id,
        name: item.name,
        displayName: item.displayName ?? item.name,
        role: VALID_ROLES.has(item.role) ? item.role : 'member',
        enabled: item.enabled !== false,
        passwordHash: item.passwordHash,
        salt: item.salt,
        createdAt: item.createdAt ?? this.now(),
        updatedAt: item.updatedAt ?? item.createdAt ?? this.now(),
      };
      this.byName.set(user.name, user);
      this.byId.set(user.id, user);
    }
  }

  /** 对外返回的成员信息，绝不包含 passwordHash / salt。 */
  listSafe() {
    return this.list().map((u) => ({
      id: u.id,
      name: u.name,
      displayName: u.displayName,
      role: u.role,
      enabled: u.enabled !== false,
      createdAt: u.createdAt,
      updatedAt: u.updatedAt,
    }));
  }

  update(id, patch = {}) {
    const user = this.byId.get(id);
    if (!user) throw new AppError('成员不存在', { code: ErrorCode.NOT_FOUND });
    if (patch.role !== undefined) {
      if (!VALID_ROLES.has(patch.role)) throw new AppError(`非法角色: ${patch.role}`, { code: ErrorCode.BAD_PARAMS });
      user.role = patch.role;
    }
    if (patch.displayName !== undefined) user.displayName = String(patch.displayName);
    if (patch.enabled !== undefined) user.enabled = Boolean(patch.enabled);
    user.updatedAt = this.now();
    return user;
  }

  remove(id) {
    const user = this.byId.get(id);
    if (!user) throw new AppError('成员不存在', { code: ErrorCode.NOT_FOUND });
    this.byName.delete(user.name);
    this.byId.delete(user.id);
    this.failures.delete(user.name);
    return user;
  }

  setPassword(id, password) {
    if (!password || String(password).length < 6) {
      throw new AppError('口令至少 6 位', { code: ErrorCode.BAD_PARAMS });
    }
    const user = this.byId.get(id);
    if (!user) throw new AppError('成员不存在', { code: ErrorCode.NOT_FOUND });
    const { hash, salt } = hashPassword(password);
    user.passwordHash = hash;
    user.salt = salt;
    user.updatedAt = this.now();
    this.failures.delete(user.name);
    return user;
  }

  /**
   * 认证：成功返回用户，失败抛 UNAUTHORIZED（不区分"用户不存在"与"口令错误"）。
   * 锁定期间直接拒绝，避免暴力破解。
   */
  authenticate(name, password) {
    const state = this.failures.get(name);
    if (state && state.lockUntil > this.now()) {
      const secs = Math.ceil((state.lockUntil - this.now()) / 1000);
      throw new AppError(`账户已锁定，请 ${secs} 秒后重试`, { code: ErrorCode.UNAUTHORIZED });
    }

    const user = this.byName.get(name);
    if (user && user.enabled === false) {
      throw new AppError('账户已禁用', { code: ErrorCode.UNAUTHORIZED });
    }
    const ok = user ? verifyPassword(password, { hash: user.passwordHash, salt: user.salt }) : false;
    if (!ok) {
      const next = { count: (state?.count ?? 0) + 1, lockUntil: 0 };
      if (next.count >= MAX_FAILURES) {
        next.lockUntil = this.now() + LOCK_MS;
        next.count = 0;
        this.logger?.warn(`account locked: ${name}`);
      }
      this.failures.set(name, next);
      throw new AppError('用户名或口令错误', { code: ErrorCode.UNAUTHORIZED });
    }

    this.failures.delete(name);
    return user;
  }

  /** 测试/运维用：查看失败计数 */
  failureCount(name) {
    return this.failures.get(name)?.count ?? 0;
  }
}
