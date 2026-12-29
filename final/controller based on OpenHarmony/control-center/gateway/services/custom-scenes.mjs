import { AppError, ErrorCode } from '../core/errors.mjs';

const invalid = message => new AppError(message, { code: ErrorCode.BAD_PARAMS });

function checkCustom(app, id) {
  if (typeof id !== 'string' || !id) throw invalid('请选择要修改的场景');
  const scene = app.scenes.get(id);
  if (!scene) throw new AppError('场景不存在，请刷新列表', { code: ErrorCode.NOT_FOUND });
  if (scene.custom !== true) throw new AppError('内置场景不可修改或删除', { code: ErrorCode.FORBIDDEN });
}

function validateActions(registry, actions) {
  if (!Array.isArray(actions) || actions.length < 1 || actions.length > 12) {
    throw invalid('场景需包含 1 至 12 个动作');
  }
  const seen = new Set();
  return Array.from(actions, (item, index) => {
    const { deviceId, capability, value } = item ?? {};
    const label = `第 ${index + 1} 个动作`;
    const device = registry.devices.get(deviceId);
    if (!device || !['light', 'ac'].includes(device.category)) {
      throw invalid(`${label}只能选择已接入的灯或空调`);
    }
    const cap = device.capabilities.find(c => c.kind === capability);
    if (typeof capability !== 'string' || capability === 'lock' || cap?.writable !== true ||
        cap.role === 'setting' || !['boolean', 'number', 'enum'].includes(cap.valueType)) {
      throw invalid(`${label}不是可用的设备控制项`);
    }
    const key = JSON.stringify([deviceId, capability]);
    if (seen.has(key)) throw invalid(`${label}重复设置了同一台设备的同一控制项`);
    seen.add(key);
    try {
      registry.normalize(cap, value);
    } catch (err) {
      if (!(err instanceof AppError)) throw err;
      throw invalid(`${label}的值不符合设备类型或范围`);
    }
    if (cap.valueType === 'number' && cap.step > 0) {
      const steps = (value - (cap.min ?? 0)) / cap.step;
      if (Math.abs(steps - Math.round(steps)) > 1e-8) throw invalid(`${label}的调节步长为 ${cap.step}`);
    }
    return { deviceId, capability, value };
  });
}

function changed(app, sceneId, session, action) {
  // Existing listeners schedule an encrypted snapshot and refresh connected clients.
  app.bus.emit('acl_changed', { sceneId });
  app.recordAudit({ userId: session.userId, action, target: sceneId, result: 'success' });
}

export function saveScene(app, { scene, visibleToMembers = false, runnableByMembers = false }, session) {
  app.sessions.requireRole(session, 'admin');
  const { id, name, enabled = true, actions } = scene ?? {};
  const updating = id !== undefined && id !== '';
  if (updating) checkCustom(app, id);
  if (typeof name !== 'string' || !name.trim() || [...name.trim()].length > 32 || /[\x00-\x1f\x7f]/.test(name)) {
    throw invalid('请输入 1 至 32 字的单行场景名称');
  }
  if (app.scenes.list().some(s => s.id !== id && s.name === name.trim())) throw invalid('场景名称已存在');
  if (![enabled, visibleToMembers, runnableByMembers].every(flag => typeof flag === 'boolean')) {
    throw invalid('启用状态和成员权限必须为布尔值');
  }
  // Keep only validated device setpoints. New IDs must be assigned by SceneService.
  const entry = app.scenes.save({
    ...(updating ? { id } : {}),
    custom: true, name: name.trim(), enabled, actions: validateActions(app.registry, actions),
  });
  app.permissions.sceneAcl.set(entry.id, {
    sceneId: entry.id, visibleToMembers,
    runnableByMembers: visibleToMembers && runnableByMembers, updatedAt: app.now(),
  });
  changed(app, entry.id, session, 'scene.save');
  return { id: entry.id };
}

export function removeScene(app, { sceneId }, session) {
  app.sessions.requireRole(session, 'admin');
  checkCustom(app, sceneId);
  app.scenes.scenes.delete(sceneId);
  app.permissions.sceneAcl.delete(sceneId);
  changed(app, sceneId, session, 'scene.remove');
  return { sceneId, removed: true };
}
