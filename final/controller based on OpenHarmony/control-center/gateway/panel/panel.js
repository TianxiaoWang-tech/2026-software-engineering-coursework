const login = document.querySelector('#login');
const workspace = document.querySelector('#workspace');
const session = document.querySelector('.session');
const status = document.querySelector('#status');
const deviceGrid = document.querySelector('#devices');
const routineList = document.querySelector('#routine-list');
const unlock = document.querySelector('#unlock');
const connection = document.querySelector('#connection');
const stale = document.querySelector('#stale');
const empty = document.querySelector('#empty');
const areaSelect = document.querySelector('#area');
const categoryButtons = [...document.querySelectorAll('#categories button')];
const auditPanel = document.querySelector('#audit');
const auditForm = document.querySelector('#audit-query');
const auditStatus = document.querySelector('#audit-status');
const auditResults = document.querySelector('#audit-results');
const auditNext = document.querySelector('#audit-next');
const maintenance = document.querySelector('#maintenance');
const motionStatus = document.querySelector('#motion-status');
const motionToggle = document.querySelector('#motion-toggle');
const upgradeStatus = document.querySelector('#upgrade-status');
const upgradeStage = document.querySelector('#upgrade-stage');
const upgradeApply = document.querySelector('#upgrade-apply');
const upgradePhases = {
  idle: '待检查', downloading: '正在下载并验证', staged: '已验证，待应用',
  restarting: '正在重启', active: '升级完成', failed: '升级失败', 'rolled-back': '已恢复原版本',
};
let motionEnabled = false;
let maintenanceBusy = false;
const labels = {
  switch: '电源', brightness: '亮度', color_temp: '色温', hvac_mode: '模式',
  target_temp: '设定温度', fan_speed: '风速', swing: '摆风',
  temperature: '温度', humidity: '湿度', lock_state: '门锁', door_state: '门状态',
  motion: '人体感应', lux: '照度',
};
const roles = { admin: '管理员', member: '普通用户', guest: '访客 · 只读' };
const categories = { light: '照明', ac: '空调', sensor: '传感器', lock: '门禁' };
const units = { brightness: '%', humidity: '%', temperature: ' ℃', target_temp: ' ℃', color_temp: ' K', lux: ' lx' };
const modes = { auto: '自动', cool: '制冷', heat: '制热', dry: '除湿', fan: '送风', low: '低', medium: '中', high: '高' };

let token = '';
let role = '';
let devicesSnapshot = null;
let routinesKey = '';
let areasKey = '';
const cards = new Map();
let categoryFilter = '';
let areaFilter = '';
let refreshing = false;
let pending = false;
let actionVersion = 0;
let lockId = '';
let logQuery = null;
let beforeId;
let auditBusy = false;

class ConnectionError extends Error {}

function hint(message, error = false) {
  status.textContent = message;
  status.toggleAttribute('data-error', error);
}

async function call(method, params = {}) {
  const current = token;
  const headers = { 'content-type': 'application/json' };
  if (current) headers.authorization = `Bearer ${current}`;
  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), 4000);
  let result;
  try {
    const response = await fetch('/api', {
      method: 'POST', headers, body: JSON.stringify({ method, params }), signal: controller.signal,
    });
    result = await response.json();
  } catch {
    throw new ConnectionError('无法连接本地网关');
  } finally {
    clearTimeout(timer);
  }
  if (!result.ok) {
    if (result.code === 'UNAUTHORIZED' && current && current === token) signOut('会话已失效，请重新登录');
    throw new Error(result.message);
  }
  return result.data;
}

function syncInteractivity() {
  const locked = pending || connection.dataset.state !== 'online';
  for (const group of [deviceGrid, routineList]) {
    group.inert = locked;
    group.setAttribute('aria-disabled', String(locked));
  }
  auditPanel.inert = connection.dataset.state !== 'online';
  maintenance.inert = connection.dataset.state !== 'online';
}

function setConnection(state) {
  if (connection.dataset.state !== state) {
    connection.dataset.state = state;
    connection.textContent = { loading: '正在连接网关', online: '网关已连接', offline: '网关已断开' }[state];
  }
  stale.hidden = state !== 'offline';
  if (state === 'offline' && unlock.open) unlock.close('cancel');
  syncInteractivity();
}

function signOut(message = '') {
  token = '';
  role = '';
  lockId = '';
  if (unlock.open) unlock.close();
  devicesSnapshot = null;
  routinesKey = '';
  areasKey = '';
  cards.clear();
  categoryFilter = '';
  areaFilter = '';
  for (const item of categoryButtons) item.setAttribute('aria-pressed', String(item.dataset.filter === ''));
  fillAreas([]);
  deviceGrid.replaceChildren();
  routineList.replaceChildren();
  auditPanel.hidden = true;
  auditPanel.open = false;
  maintenance.hidden = true;
  maintenance.open = false;
  resetAuditView();
  workspace.hidden = true;
  session.hidden = true;
  login.hidden = false;
  setConnection('loading');
  hint(message);
}

function element(tag, text, css) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (css) node.className = css;
  return node;
}

function auditFilters() {
  const form = new FormData(auditForm);
  const params = {};
  for (const field of ['from', 'to']) {
    const input = form.get(field);
    if (input) params[field] = new Date(input).getTime();
  }
  const deviceId = String(form.get('deviceId') ?? '').trim();
  if (deviceId) params.deviceId = deviceId;
  if (form.get('result')) params.result = form.get('result');
  return { kind: form.get('kind'), params };
}

function resetAuditView() {
  logQuery = null;
  beforeId = undefined;
  auditResults.replaceChildren();
  auditStatus.textContent = '';
  auditNext.hidden = true;
}

async function runAudit(action) {
  if (role !== 'admin' || auditBusy || connection.dataset.state !== 'online') return;
  auditBusy = true;
  const current = token;
  auditStatus.textContent = '正在读取日志…';
  try {
    if (action === 'export') {
      const { kind, params } = auditFilters();
      const result = await call('audit.export', { kind, ...params });
      if (current !== token) return;
      const url = URL.createObjectURL(new Blob([result.content], { type: 'application/x-ndjson' }));
      const link = element('a');
      link.href = url;
      link.download = `a9-${kind}.jsonl`;
      link.click();
      setTimeout(() => URL.revokeObjectURL(url), 1000);
      auditStatus.textContent = `已导出 ${result.count} 条记录`;
      return;
    }
    if (action === 'query') {
      resetAuditView();
      logQuery = auditFilters();
    }
    if (!logQuery) return;
    const method = logQuery.kind === 'access' ? 'access.logs' : 'audit.list';
    const result = await call(method, { ...logQuery.params, limit: 50, beforeId });
    if (current !== token) return;
    for (const row of result.logs) {
      const description = [row.action ?? row.method, row.target ?? row.deviceId, row.note, row.code].filter(Boolean).join(' · ');
      const outcome = row.result === 'success' ? '成功' : '失败';
      auditResults.append(element('li', `${new Date(row.at).toLocaleString()} · ${row.userId ?? '未知账号'} · ${outcome} · ${description}`));
    }
    beforeId = result.nextBeforeId;
    auditNext.hidden = !beforeId;
    auditStatus.textContent = auditResults.children.length ? `已加载 ${auditResults.children.length} 条记录` : '没有匹配的记录';
  } catch (err) {
    if (current === token) auditStatus.textContent = err.message;
  } finally {
    auditBusy = false;
  }
}

function button(text, action, disabled = false) {
  const node = element('button', text);
  node.disabled = disabled;
  node.addEventListener('click', action);
  return node;
}

function displayValue(kind, value) {
  if (kind === 'lock_state') return value === 'locked' ? '已上锁' : value === 'unlocked' ? '已开锁' : '未知';
  if (kind === 'door_state') return value === 'closed' ? '已关闭' : value === 'open' ? '已打开' : '未知';
  if (kind === 'motion' && typeof value === 'boolean') return value ? '有人' : '无人';
  if (typeof value === 'boolean') return value ? '开' : '关';
  if (typeof value === 'number' && units[kind]) return `${value}${units[kind]}`;
  if ((kind === 'hvac_mode' || kind === 'fan_speed') && modes[value]) return modes[value];
  return value ?? '—';
}

async function act(method, params) {
  if (pending || !token || connection.dataset.state !== 'online') return;
  pending = true;
  actionVersion += 1;
  syncInteractivity();
  const current = token;
  hint('执行中…');
  try {
    const data = await call(method, params);
    if (current !== token) return;
    if (data?.ok === false || data?.results?.some(result => result.ok === false)) {
      hint(data?.message ?? '部分操作失败，请检查设备状态', true);
    } else if (method === 'control.set' || method === 'access.open' || method === 'access.lock') {
      hint('已收到回执，正在读取设备状态…');
      const confirmed = await confirmState(method, params, current);
      if (current === token) {
        hint(confirmed ? '状态已确认' : '已收到回执，设备状态尚未确认', !confirmed);
      }
    } else {
      hint('已收到回执');
    }
  } catch (err) {
    if (current === token) {
      if (err instanceof ConnectionError) {
        setConnection('offline');
        hint('连接中断，操作结果尚未确认', true);
      } else {
        hint(err.message, true);
      }
    }
  } finally {
    pending = false;
    syncInteractivity();
    if (current === token) await refresh();
  }
}

async function confirmState(method, params, current) {
  const capability = method.startsWith('access.') ? 'lock_state' : params.capability;
  const target = method === 'access.open' ? 'unlocked' : method === 'access.lock' ? 'locked' : params.value;
  for (let attempt = 0; attempt < 5 && current === token; attempt += 1) {
    if (attempt > 0) await new Promise(resolve => setTimeout(resolve, 180));
    if (current !== token) return false;
    const snapshot = await call('device.list');
    if (current !== token) return false;
    updateDevices(snapshot);
    if (snapshot.devices.some(device => device.id === params.deviceId && device.online)
      && snapshot.states[params.deviceId]?.[capability] === target) return true;
  }
  return false;
}

function controlFor(device, cap, value) {
  const set = next => act('control.set', { deviceId: device.id, capability: cap.kind, value: next });
  if (cap.kind === 'switch' || cap.kind === 'swing') {
    return button(`${value === true ? '关闭' : '开启'}${labels[cap.kind]}`, () => set(value !== true));
  }
  const label = element('label', labels[cap.kind]);
  if (cap.valueType === 'enum') {
    const select = element('select');
    for (const option of cap.enumValues ?? []) {
      const choice = element('option', modes[option] ?? option);
      choice.value = option;
      select.append(choice);
    }
    select.value = value ?? '';
    select.addEventListener('change', () => set(select.value));
    label.append(select);
    return label;
  }
  const number = element('input');
  number.type = 'number';
  number.value = value ?? '';
  number.min = cap.min ?? '';
  number.max = cap.max ?? '';
  number.step = 'any';
  number.addEventListener('change', () => {
    if (number.reportValidity() && number.value !== '') set(number.valueAsNumber);
  });
  label.append(number);
  return label;
}

function deviceCard(device, roomName, values, sample) {
  const card = element('article');
  const kind = categories[device.category] ?? device.category;
  const heading = element('div', '', 'device-heading');
  const availability = element('span', device.online ? '在线' : '离线', 'device-state');
  availability.dataset.state = device.online ? 'online' : 'offline';
  heading.append(element('h3', device.name), availability);
  card.append(heading, element('p', `${roomName} · ${kind}`, 'meta'));
  const isEnvironment = device.category === 'sensor' && device.capabilities.some(cap => cap.kind === 'temperature');
  const details = Object.entries(values).filter(([key]) => labels[key] && !(isEnvironment && ['temperature', 'humidity'].includes(key)))
    .map(([key, value]) => `${labels[key]} ${displayValue(key, value)}`);
  if (isEnvironment) {
    details.unshift(sample
      ? `${sample.temperature}℃ / ${sample.humidity}% · ${sample.current ? '当前读数' : '历史读数'}`
      : '温湿度数据不可用');
  }
  if (details.length) card.append(element('p', details.join(' · ')));

  const controls = element('div', '', 'controls');
  const writable = device.capabilities.filter(cap => cap.writable && cap.allowed !== false);
  if (role !== 'guest' && device.online) {
    if (device.category === 'lock' && writable.some(cap => cap.kind === 'lock')) {
      controls.append(button('开锁', () => {
        if (pending || connection.dataset.state !== 'online') return;
        lockId = device.id;
        document.querySelector('#unlock-title').textContent = `${device.name} · 二次确认`;
        unlock.returnValue = '';
        unlock.querySelector('input').value = '';
        unlock.showModal();
      }));
      controls.append(button('上锁', () => act('access.lock', { deviceId: device.id })));
    } else if (device.category !== 'lock') {
      for (const cap of writable.filter(cap => labels[cap.kind])) {
        controls.append(controlFor(device, cap, values[cap.kind]));
      }
    }
  }
  card.append(controls);
  return card;
}

function fillAreas(areas) {
  const options = [new Option('全部房间', ''), ...areas.map(area => new Option(area.name, area.id))];
  areaSelect.replaceChildren(...options);
  if (![...areaSelect.options].some(option => option.value === areaFilter)) areaFilter = '';
  areaSelect.value = areaFilter;
}

function updateDevices(snapshot) {
  devicesSnapshot = snapshot;
  const nextAreas = JSON.stringify(snapshot.areas);
  if (nextAreas !== areasKey) {
    areasKey = nextAreas;
    fillAreas(snapshot.areas);
  }
  renderDevices();
}

function renderDevices() {
  if (!devicesSnapshot) return;
  const { devices, areas, states, environment = {} } = devicesSnapshot;
  const room = new Map(areas.map(area => [area.id, area.name]));
  const ids = new Set(devices.map(device => device.id));
  for (const [id, card] of cards) {
    if (ids.has(id)) continue;
    card.node.remove();
    cards.delete(id);
  }
  let visibleCount = 0;
  let onlineCount = 0;
  for (const device of devices) {
    const roomName = room.get(device.areaId) ?? '未分配';
    const values = states[device.id] ?? {};
    const sample = environment[device.id];
    const permissions = JSON.stringify([role, device.online, device.capabilities]);
    const key = JSON.stringify([device.name, roomName, device.category, values, sample, permissions]);
    let card = cards.get(device.id);
    const editing = card?.permissions === permissions && card.node.contains(document.activeElement)
      && document.activeElement.matches('.controls input, .controls select');
    if (card?.key !== key && !editing) {
      const node = deviceCard(device, roomName, values, sample);
      if (card) card.node.replaceWith(node);
      else deviceGrid.append(node);
      card = { node, key, permissions };
      cards.set(device.id, card);
    }
    const visible = (!categoryFilter || categoryFilter === device.category) && (!areaFilter || areaFilter === device.areaId);
    card.node.hidden = !visible;
    if (!visible) continue;
    visibleCount += 1;
    if (device.online) onlineCount += 1;
  }
  document.querySelector('#count').textContent = `${visibleCount} 台 · ${onlineCount} 台在线`;
  empty.hidden = visibleCount > 0;
  empty.textContent = devices.length === 0 ? '当前账号没有可见设备' : '当前筛选条件下没有设备';
}

function renderRoutines(scenes, automations) {
  const buttons = [];
  for (const scene of scenes) {
    buttons.push(button(scene.name, () => act('scene.run', { sceneId: scene.id }),
      role === 'guest' || !scene.enabled || scene.allowedToRun === false));
  }
  for (const automation of automations) {
    buttons.push(button(automation.name, () => act('automation.run', { automationId: automation.id }),
      role === 'guest' || !automation.enabled || automation.allowedToRun === false));
  }
  routineList.replaceChildren(...buttons);
  document.querySelector('#routines').hidden = buttons.length === 0;
}

async function refresh() {
  if (!token || refreshing || pending) return;
  const current = token;
  const version = actionVersion;
  refreshing = true;
  try {
    const [devices, scenes, automations] = await Promise.all([
      call('device.list'), call('scene.list'), call('automation.list'),
    ]);
    if (current !== token || version !== actionVersion) return;
    updateDevices(devices);
    const next = JSON.stringify([scenes, automations]);
    if (next !== routinesKey) {
      routinesKey = next;
      renderRoutines(scenes.scenes, automations.automations);
    }
    setConnection('online');
    if (maintenance.open) refreshMaintenance();
  } catch (err) {
    if (current !== token || version !== actionVersion) return;
    if (err instanceof ConnectionError) setConnection('offline');
    else hint(err.message, true);
  } finally {
    refreshing = false;
  }
}

async function refreshMaintenance(method, params) {
  if (role !== 'admin' || maintenanceBusy || connection.dataset.state !== 'online') return;
  const current = token;
  maintenanceBusy = true;
  motionToggle.disabled = true;
  upgradeStage.disabled = true;
  upgradeApply.disabled = true;
  try {
    if (method) await call(method, params);
    const [motion, upgrade] = await Promise.all([call('lighting.motion.get'), call('ops.upgrade.status')]);
    if (current !== token) return;
    motionEnabled = motion.enabled;
    motionStatus.textContent = motionEnabled ? '人体感应联动已启用' : '人体感应联动已停用';
    motionToggle.textContent = motionEnabled ? '停用联动' : '启用联动';
    motionToggle.disabled = false;
    upgradeStatus.textContent = !upgrade.enabled ? '未配置在线升级' : [
      `当前版本 ${upgrade.current}`, upgradePhases[upgrade.phase],
      upgrade.candidate && `目标版本 ${upgrade.candidate.release}`, upgrade.message,
    ].filter(Boolean).join(' · ');
    upgradeStage.disabled = !upgrade.enabled || ['downloading', 'staged', 'restarting'].includes(upgrade.phase);
    upgradeApply.disabled = !upgrade.canApply || upgrade.phase !== 'staged';
  } catch (err) {
    if (current === token) hint(err.message, true);
  } finally {
    maintenanceBusy = false;
  }
}

for (const item of categoryButtons) {
  item.addEventListener('click', () => {
    categoryFilter = item.dataset.filter;
    for (const peer of categoryButtons) peer.setAttribute('aria-pressed', String(peer === item));
    renderDevices();
  });
}

areaSelect.addEventListener('change', () => {
  areaFilter = areaSelect.value;
  renderDevices();
});

auditForm.addEventListener('submit', event => { event.preventDefault(); runAudit('query'); });
document.querySelector('#audit-export').addEventListener('click', () => runAudit('export'));
auditNext.addEventListener('click', () => runAudit('next'));
maintenance.addEventListener('toggle', () => { if (maintenance.open) refreshMaintenance(); });
motionToggle.addEventListener('click', () => refreshMaintenance('lighting.motion.set', { enabled: !motionEnabled }));
upgradeStage.addEventListener('click', () => refreshMaintenance('ops.upgrade.stage'));
upgradeApply.addEventListener('click', () => refreshMaintenance('ops.upgrade.apply'));

login.addEventListener('submit', async event => {
  event.preventDefault();
  const fields = new FormData(login);
  const submit = login.querySelector('button');
  submit.disabled = true;
  try {
    const auth = await call('auth.login', { name: fields.get('name'), password: fields.get('password') });
    token = auth.token;
    role = auth.role;
    auditPanel.hidden = role !== 'admin';
    maintenance.hidden = role !== 'admin';
    document.querySelector('#role').textContent = `${auth.user.displayName} · ${roles[role]}`;
    login.reset();
    login.hidden = true;
    session.hidden = false;
    workspace.hidden = false;
    hint('');
    await refresh();
  } catch (err) {
    login.elements.password.value = '';
    hint(err.message, true);
  } finally {
    submit.disabled = false;
  }
});

document.querySelector('#logout').addEventListener('click', async () => {
  try { await call('auth.logout'); } catch { /* The local session is cleared below. */ }
  signOut();
});
unlock.addEventListener('close', () => {
  const input = unlock.querySelector('input');
  const pin = input.value;
  input.value = '';
  if (unlock.returnValue === 'unlock' && lockId) act('access.open', { deviceId: lockId, confirm: pin });
  lockId = '';
});
setInterval(refresh, 2000);
