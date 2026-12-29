/**
 * simulator/catalog.mjs
 * 局域网模拟设备的“厂商清单”。
 *
 * 这个文件模拟真实厂商网关/设备返回的物模型：
 *   - 有哪些设备；
 *   - 每台设备有哪些能力（信息 / 控制 / 设置）；
 *   - 能力的类型、范围、枚举、单位。
 *
 * 中心网关只消费这些声明，不预设设备类型。新增设备 = 在这里加一个 defineDevice。
 */

const cap = (kind, label, valueType, extra = {}) => ({
  kind,
  label,
  valueType,
  readable: true,
  writable: false,
  role: 'info',
  ...extra,
});

const info = (kind, label, valueType, extra = {}) =>
  cap(kind, label, valueType, { readable: true, writable: false, role: 'info', ...extra });

const control = (kind, label, valueType, extra = {}) =>
  cap(kind, label, valueType, { readable: true, writable: true, role: 'control', ...extra });

const setting = (kind, label, valueType, extra = {}) =>
  cap(kind, label, valueType, { readable: true, writable: true, role: 'setting', ...extra });

function light() {
  return {
    id: 'sim-light-1',
    name: '客厅智能灯',
    category: 'light',
    area: '客厅',
    brand: 'SimLux',
    model: 'L100',
    capabilities: [
      control('switch', '开关', 'boolean'),
      control('brightness', '亮度', 'number', { unit: '%', min: 1, max: 100, step: 1 }),
      control('color_temp', '色温', 'number', { unit: 'K', min: 2700, max: 6500, step: 100 }),
      control('effect', '灯光模式', 'enum', { enumValues: ['none', 'reading', 'movie', 'night'] }),
      control('night_mode', '夜灯模式', 'boolean'),
      setting('power_on_state', '上电行为', 'enum', {
        enumValues: ['on', 'off', 'last'],
        description: '设备重新上电后的默认状态',
      }),
      setting('min_brightness', '最低亮度', 'number', { unit: '%', min: 1, max: 20, step: 1 }),
      setting('auto_off_min', '自动关灯', 'number', { unit: '分钟', min: 0, max: 120, step: 5 }),
    ],
    initial: {
      switch: false,
      brightness: 80,
      color_temp: 4000,
      effect: 'none',
      night_mode: false,
      power_on_state: 'last',
      min_brightness: 5,
      auto_off_min: 0,
    },
  };
}

function airConditioner() {
  return {
    id: 'sim-ac-1',
    name: '客厅空调',
    category: 'ac',
    area: '客厅',
    brand: 'SimAir',
    model: 'AC-26',
    capabilities: [
      control('switch', '开关', 'boolean'),
      control('target_temp', '目标温度', 'number', { unit: '°C', min: 16, max: 30, step: 1 }),
      control('hvac_mode', '模式', 'enum', { enumValues: ['cool', 'heat', 'fan', 'dry', 'auto'] }),
      control('fan_speed', '风速', 'enum', { enumValues: ['auto', 'low', 'medium', 'high'] }),
      control('swing', '摆风', 'boolean'),
      control('eco_mode', '节能模式', 'boolean'),
      control('sleep_mode', '睡眠模式', 'boolean'),
      info('current_temp', '当前室温', 'number', { unit: '°C' }),
      setting('temperature_unit', '温度单位', 'enum', { enumValues: ['celsius', 'fahrenheit'] }),
      setting('timer_off_min', '定时关机', 'number', { unit: '分钟', min: 0, max: 480, step: 30 }),
    ],
    initial: {
      switch: false,
      target_temp: 26,
      hvac_mode: 'cool',
      fan_speed: 'auto',
      swing: false,
      eco_mode: false,
      sleep_mode: false,
      current_temp: 27.2,
      temperature_unit: 'celsius',
      timer_off_min: 0,
    },
  };
}

function temperatureSensor() {
  return {
    id: 'sim-sensor-1',
    name: '客厅温湿度传感器',
    category: 'sensor',
    area: '客厅',
    brand: 'SimSense',
    model: 'TH-01',
    capabilities: [
      info('temperature', '温度', 'number', { unit: '°C' }),
      info('humidity', '湿度', 'number', { unit: '%RH' }),
      info('battery', '电量', 'number', { unit: '%' }),
      info('pressure', '气压', 'number', { unit: 'hPa' }),
      info('signal', '信号强度', 'number', { unit: 'dBm' }),
      setting('report_interval', '上报间隔', 'number', { unit: '秒', min: 5, max: 300, step: 5 }),
      setting('temp_offset', '温度校准', 'number', { unit: '°C', min: -5, max: 5, step: 0.1 }),
      setting('led_enabled', '指示灯', 'boolean'),
    ],
    initial: {
      temperature: 25.6,
      humidity: 52,
      battery: 92,
      pressure: 1013,
      signal: -48,
      report_interval: 5,
      temp_offset: 0,
      led_enabled: true,
    },
  };
}

function doorLock() {
  return {
    id: 'sim-lock-1',
    name: '入户智能门锁',
    category: 'lock',
    area: '玄关',
    brand: 'SimLock',
    model: 'DL-01',
    capabilities: [
      control('lock', '开锁', 'boolean', { description: 'true=开锁，false=上锁' }),
      info('lock_state', '锁状态', 'enum', { enumValues: ['locked', 'unlocked'] }),
      info('door_state', '门状态', 'enum', { enumValues: ['closed', 'open'] }),
      info('battery', '电量', 'number', { unit: '%' }),
      info('tamper_alarm', '防拆告警', 'boolean'),
      setting('auto_lock_seconds', '自动回锁', 'number', { unit: '秒', min: 0, max: 60, step: 1 }),
      setting('volume', '提示音量', 'enum', { enumValues: ['low', 'medium', 'high'] }),
    ],
    initial: {
      lock: false,
      lock_state: 'locked',
      door_state: 'closed',
      battery: 76,
      tamper_alarm: false,
      auto_lock_seconds: 15,
      volume: 'medium',
    },
  };
}

const FACTORIES = {
  light,
  ac: airConditioner,
  sensor: temperatureSensor,
  lock: doorLock,
};

export const DEVICE_TYPES = Object.keys(FACTORIES);

/** 返回一份全新的单设备定义，避免多个模拟器实例共享状态。 */
export function createDevice(type = 'light') {
  const factory = FACTORIES[type];
  if (!factory) throw new Error(`未知设备类型: ${type}（可选: ${DEVICE_TYPES.join(', ')}）`);
  return factory();
}

/** 返回一份全新的网关定义，包含首批四类设备。 */
export function createGatewayDevices() {
  return DEVICE_TYPES.map((type) => createDevice(type));
}

export function deviceTypeOf(id) {
  for (const type of DEVICE_TYPES) {
    if (createDevice(type).id === id) return type;
  }
  return null;
}
