const login = document.querySelector('#login');
const workspace = document.querySelector('#workspace');
const session = document.querySelector('.session');
const status = document.querySelector('#status');
const deviceGrid = document.querySelector('#devices');
const routineList = document.querySelector('#routine-list');
const unlock = document.querySelector('#unlock');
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
let snapshot = '';
let refreshing = false;
let pending = false;
let lockId = '';

function hint(message, error = false) {
  status.textContent = message;
  status.toggleAttribute('data-error', error);
}

async function call(method, params = {}) {
  const current = token;
  const headers = { 'content-type': 'application/json' };
  if (current) headers.authorization = `Bearer ${current}`;
  const response = await fetch('/api', { method: 'POST', headers, body: JSON.stringify({ method, params }) });
  const result = await response.json();
  if (!result.ok) {
    if (result.code === 'UNAUTHORIZED' && current && current === token) signOut('会话已失效，请重新登录');
    throw new Error(result.message);
  }
  return result.data;
}

function signOut(message = '') {
  token = '';
  role = '';
  lockId = '';
  if (unlock.open) unlock.close();
  snapshot = '';
  deviceGrid.replaceChildren();
  routineList.replaceChildren();
  workspace.hidden = true;
  session.hidden = true;
  login.hidden = false;
  hint(message);
}

function element(tag, text, css) {
  const node = document.createElement(tag);
  if (text) node.textContent = text;
  if (css) node.className = css;
  return node;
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
  if (pending || !token) return;
  pending = true;
  const current = token;
  hint('执行中…');
  try {
    const data = await call(method, params);
    if (current !== token) return;
    if (data?.ok === false || data?.results?.some(result => result.ok === false)) {
      hint(data?.message ?? '部分操作失败，请检查设备状态', true);
    } else {
      hint('已收到回执');
    }
  } catch (err) {
    if (current === token) hint(err.message, true);
  } finally {
    pending = false;
    if (current === token) await refresh(true);
  }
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

function renderDevices({ devices, areas, states }) {
  const room = new Map(areas.map(area => [area.id, area.name]));
  document.querySelector('#count').textContent = `${devices.length} 台 · ${devices.filter(device => device.online).length} 台在线`;
  const cards = devices.map(device => {
    const card = element('article');
    const values = states[device.id] ?? {};
    const kind = categories[device.category] ?? device.category;
    card.append(element('h3', device.name), element('p', `${room.get(device.areaId) ?? '未分配'} · ${kind} · ${device.online ? '在线' : '离线'}`, 'meta'));
    const details = Object.entries(values).filter(([key]) => labels[key])
      .map(([key, value]) => `${labels[key]} ${displayValue(key, value)}`);
    if (details.length) card.append(element('p', details.join(' · ')));

    const controls = element('div', '', 'controls');
    const writable = device.capabilities.filter(cap => cap.writable && cap.allowed !== false);
    if (role !== 'guest' && device.online) {
      if (device.category === 'lock' && writable.some(cap => cap.kind === 'lock')) {
        controls.append(button('开锁', () => {
          lockId = device.id;
          unlock.returnValue = '';
          unlock.querySelector('input').value = '';
          unlock.showModal();
        }));
      } else if (device.category !== 'lock') {
        for (const cap of writable.filter(cap => labels[cap.kind])) {
          controls.append(controlFor(device, cap, values[cap.kind]));
        }
      }
    }
    card.append(controls);
    return card;
  });
  deviceGrid.replaceChildren(...(cards.length ? cards : [element('p', '当前账号没有可见设备')]));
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

async function refresh(force = false) {
  if (!token || refreshing || pending || unlock.open) return;
  if (!force && ['INPUT', 'SELECT'].includes(document.activeElement.tagName)) return;
  const current = token;
  refreshing = true;
  try {
    const [devices, scenes, automations] = await Promise.all([
      call('device.list'), call('scene.list'), call('automation.list'),
    ]);
    if (current !== token) return;
    const next = JSON.stringify([devices, scenes, automations]);
    if (!force && next === snapshot) return;
    snapshot = next;
    renderDevices(devices);
    renderRoutines(scenes.scenes, automations.automations);
  } catch (err) {
    if (current !== token) return;
    snapshot = '';
    for (const control of workspace.querySelectorAll('button, input, select')) control.disabled = true;
    hint(err.message, true);
  } finally {
    refreshing = false;
  }
}

login.addEventListener('submit', async event => {
  event.preventDefault();
  const fields = new FormData(login);
  const submit = login.querySelector('button');
  submit.disabled = true;
  try {
    const auth = await call('auth.login', { name: fields.get('name'), password: fields.get('password') });
    token = auth.token;
    role = auth.role;
    document.querySelector('#role').textContent = `${auth.user.displayName} · ${roles[role]}`;
    login.reset();
    login.hidden = true;
    session.hidden = false;
    workspace.hidden = false;
    hint('');
    await refresh(true);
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
