/**
 * gateway/services/members.mjs
 * 成员管理：管理员创建/修改/删除成员、重置口令；成员修改自己的口令。
 *
 * 约束：
 *   - 至少保留一个启用的管理员；
 *   - 不能删除自己（避免误操作把自己锁在外面）；
 *   - 删除/降权/改密后立即吊销该用户全部会话。
 */

import { AppError, ErrorCode } from '../core/errors.mjs';

export class MemberService {
  constructor({ users, sessions, audit = null, logger = null, onChange = null }) {
    this.users = users;
    this.sessions = sessions;
    this.audit = audit;
    this.logger = logger;
    this.onChange = onChange;
  }

  list() {
    return this.users.listSafe();
  }

  create({ name, password, role = 'member', displayName } = {}, actor = null) {
    const user = this.users.create({ name, password, role, displayName });
    this.record(actor, 'member.create', user.id);
    this.onChange?.();
    return safeUser(user);
  }

  update({ userId, role, displayName, enabled } = {}, actor = null) {
    const user = this.get(userId);
    const oldRole = user.role;
    const oldEnabled = user.enabled !== false;
    const nextRole = role ?? user.role;
    const nextEnabled = enabled === undefined ? oldEnabled : Boolean(enabled);
    if (oldRole === 'admin' && (nextRole !== 'admin' || !nextEnabled)) {
      this.assertNotLastAdmin(userId, '不能降级或禁用最后一个管理员');
    }
    const updated = this.users.update(userId, { role, displayName, enabled });
    if (updated.role !== oldRole || (oldEnabled && updated.enabled === false)) {
      this.sessions.revokeByUser(userId);
    }
    this.record(actor, 'member.update', userId);
    this.onChange?.();
    return safeUser(updated);
  }

  remove({ userId } = {}, actor = null) {
    const user = this.get(userId);
    if (actor?.userId === userId) {
      throw new AppError('不能删除当前登录的管理员自己', { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }
    if (user.role === 'admin') {
      this.assertNotLastAdmin(userId, '不能删除最后一个管理员');
    }
    this.sessions.revokeByUser(userId);
    this.users.remove(userId);
    this.record(actor, 'member.remove', userId);
    this.onChange?.();
    return { userId, removed: true };
  }

  resetPassword({ userId, password } = {}, actor = null) {
    this.get(userId);
    this.users.setPassword(userId, password);
    this.sessions.revokeByUser(userId);
    this.record(actor, 'member.resetPassword', userId);
    this.onChange?.();
    return { userId, reset: true };
  }

  changePassword({ userId, oldPassword, newPassword } = {}) {
    const user = this.get(userId);
    this.users.authenticate(user.name, oldPassword);
    this.users.setPassword(userId, newPassword);
    this.sessions.revokeByUser(userId);
    this.record({ userId, name: user.name, role: user.role }, 'member.changePassword', userId);
    this.onChange?.();
    return { userId, changed: true, relogin: true };
  }

  get(userId) {
    const user = this.users.getById(userId);
    if (!user) throw new AppError('成员不存在', { code: ErrorCode.NOT_FOUND });
    return user;
  }

  assertNotLastAdmin(userId, message) {
    const admins = this.users.list().filter((u) => u.role === 'admin' && u.enabled !== false);
    if (admins.length <= 1 && admins.some((u) => u.id === userId)) {
      throw new AppError(message, { code: ErrorCode.FORBIDDEN, reason: 'forbidden' });
    }
  }

  record(actor, action, target) {
    if (!this.audit) return;
    this.audit({ userId: actor?.userId ?? 'system', action, target, result: 'success' });
  }
}

function safeUser(user) {
  return {
    id: user.id,
    name: user.name,
    displayName: user.displayName,
    role: user.role,
    enabled: user.enabled !== false,
    createdAt: user.createdAt,
    updatedAt: user.updatedAt,
  };
}
