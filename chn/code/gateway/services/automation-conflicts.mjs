import { AppError, ErrorCode } from '../core/errors.mjs';
import { compare, inTimeRange, timeMatches } from '../domains/rules/rules.mjs';

// Conservative preflight only: never fire rules, change their priority or query drivers.
function compatible(conditions) {
  const groups = new Map();
  for (const c of conditions) {
    if (!groups.has(c.entity)) groups.set(c.entity, []);
    groups.get(c.entity).push(c);
  }
  for (const tests of groups.values()) {
    const fixed = tests.find(t => t.op === 'eq');
    const allows = value => tests.every(t => compare(value, t.op, t.value, t.value2));
    if (fixed) {
      if (!allows(fixed.value)) return false;
      continue;
    }
    let low = -Infinity, high = Infinity;
    for (const t of tests) {
      if (t.op === 'gt' || t.op === 'between') low = Math.max(low, t.value);
      if (t.op === 'lt') high = Math.min(high, t.value);
      if (t.op === 'between') high = Math.min(high, t.value2);
    }
    if (low > high || (low === high && !allows(low))) return false;
  }
  return true;
}

function sharedTrigger(left, right) {
  const a = left.trigger, b = right.trigger;
  if (!a || a.kind !== b?.kind) return;
  const conditions = [...(left.conditions ?? []), ...(right.conditions ?? [])];
  if (a.kind === 'time') {
    if (!a.at || a.at !== b.at ||
      ![1,2,3,4,5,6,7].some(day => timeMatches(a, a.at, day) && timeMatches(b, a.at, day))) return;
    const [hour, minute] = a.at.split(':').map(Number);
    const at = { getHours: () => hour, getMinutes: () => minute };
    if (conditions.some(c => c.timeRange && !inTimeRange(at, c.timeRange))) return;
    return compatible(conditions) ? a.at : undefined;
  }
  if (a.kind === 'state' && a.entity && a.entity === b.entity) {
    const operators = { above: 'gt', below: 'lt', equals: 'eq' };
    for (const t of [a,b]) {
      if (operators[t.on]) conditions.push({ entity: t.entity, op: operators[t.on], value: t.value });
    }
    if (compatible(conditions)) return '同一传感器触发';
  }
}

export function findConflicts(app, draft) {
  if (!draft?.trigger || !Array.isArray(draft.actions) || draft.actions.some(a => !a?.deviceId || !a.capability)
      || (draft.conditions != null && !Array.isArray(draft.conditions))) {
    throw new AppError('请先设置触发方式和动作', { code: ErrorCode.BAD_PARAMS });
  }
  const result = [];
  for (const other of app.automations.list()) {
    if (!other.enabled || other.id === draft.id) continue;
    const at = sharedTrigger(draft, other);
    if (!at) continue;
    const seen = new Set();
    for (const a of draft.actions) {
      const key = JSON.stringify([a.deviceId, a.capability]);
      if (seen.has(key) || !other.actions?.some(b => b.deviceId === a.deviceId &&
        b.capability === a.capability && b.value !== a.value)) continue;
      const device = app.registry.devices.get(a.deviceId);
      if (!device) continue;
      seen.add(key);
      result.push({ name: other.name, deviceName: device.name, capability: a.capability, at });
    }
  }
  return result;
}
