import { AcFanSpeed, AcMode, DeviceKind, DeviceState, SceneOption } from '../model/DeviceModel';
import { GatewayClient } from '../net/GatewayClient';
import { AccessOpenParams, CommandResult, ControlParams, DeviceIdParams, DeviceListResult, GatewayDevice,
  GatewayValue, SceneListResult, SceneRunParams } from '../net/GatewayTypes';
import { DeviceChangeListener, DevicePort } from '../ports/DevicePort';

interface GatewayLogin {
  endpoint: string;
  username: string;
  password: string;
}

function kindOf(device: GatewayDevice): DeviceKind | undefined {
  switch (device.category) {
    case 'light': return DeviceKind.LIGHT;
    case 'ac': return DeviceKind.AC;
    case 'lock': return DeviceKind.LOCK;
    case 'sensor':
      if (device.capabilities.some((capability) => capability.kind === 'temperature' || capability.kind === 'humidity')) {
        return DeviceKind.SENSOR_TH;
      }
      return undefined;
    default: return undefined;
  }
}

function numberOr(value: GatewayValue | undefined, fallback: number): number {
  return typeof value === 'number' ? value : fallback;
}

export function mapGatewayDevices(snapshot: DeviceListResult, readOnly: boolean): DeviceState[] {
  const devices: DeviceState[] = [];
  for (const record of snapshot.devices) {
    const kind = kindOf(record);
    if (kind === undefined) continue;
    const room = snapshot.areas.find((area) => area.id === record.areaId)?.name ?? '未分区';
    const state = snapshot.states[record.id];
    const device = new DeviceState(record.id, record.name, kind, room);
    device.online = record.online;
    device.writableCapabilities = readOnly ? [] : record.capabilities.filter((cap) => cap.writable).map((cap) => cap.kind);
    for (const cap of record.capabilities) {
      if (cap.enumValues !== undefined) device.controlEnums.set(cap.kind, cap.enumValues.slice());
      if (cap.kind === 'target_temp') {
        device.minTargetTemp = cap.min ?? device.minTargetTemp;
        device.maxTargetTemp = cap.max ?? device.maxTargetTemp;
      }
    }
    device.simulated = record.driver === 'sim';
    if (state !== undefined) {
      device.on = state['switch'] === true;
      device.brightness = numberOr(state['brightness'], 0);
      device.colorTemp = numberOr(state['color_temp'], 0);
      device.temperature = numberOr(state['temperature'], Number.NaN);
      device.humidity = numberOr(state['humidity'], Number.NaN);
      device.targetTemp = numberOr(state['target_temp'], Number.NaN);
      const mode = state['hvac_mode'];
      if (typeof mode === 'string') device.mode = mode as AcMode;
      const speed = state['fan_speed'];
      if (typeof speed === 'string') device.fanSpeed = speed as AcFanSpeed;
      device.locked = state['lock_state'] === undefined ? state['lock'] !== true : state['lock_state'] === 'locked';
    } else {
      device.temperature = Number.NaN;
      device.humidity = Number.NaN;
      device.targetTemp = Number.NaN;
    }
    if (!device.online) {
      device.statusText = '离线';
    } else if (kind === DeviceKind.LIGHT || kind === DeviceKind.AC) {
      device.statusText = device.on ? '已开启' : '已关闭';
    } else if (kind === DeviceKind.LOCK) {
      device.statusText = device.locked ? '已上锁' : '已解锁';
    } else {
      device.statusText = '温湿度上报';
    }
    devices.push(device);
  }
  return devices;
}

export class GatewayAdapter implements DevicePort {
  private client: GatewayClient | null = null;
  private login: GatewayLogin | null = null;
  private snapshot: DeviceListResult | null = null;
  private scenes: SceneOption[] = [];
  private listeners: Set<DeviceChangeListener> = new Set();
  private activeCommands: Set<string> = new Set();
  private actionMessages: Map<string, string> = new Map();
  private refreshTimer: number = -1;
  private pollTimer: number = -1;
  private reconnectTimer: number = -1;
  private refreshBusy: boolean = false;
  private authenticated: boolean = false;
  private attempts: number = 0;
  private connectionText: string = '未连接';
  private role: string = '';
  private sceneText: string = '';

  async connect(endpoint: string, username: string, password: string): Promise<void> {
    if (!/^wss?:\/\/(?:\[[0-9a-fA-F:]+\]|[a-zA-Z0-9.-]+)(?::\d{1,5})?\/?$/.test(endpoint)) {
      throw new Error('请输入完整网关地址，例如 wss://gateway.example.net:8765');
    }
    if (!username || !password) throw new Error('请输入网关用户名和口令');
    this.stop();
    const login: GatewayLogin = { endpoint: endpoint, username: username, password: password };
    this.login = login;
    try {
      await this.open(login);
    } catch (error) {
      if (this.login === login) this.stop();
      throw new Error((error as Error).message);
    }
  }

  private async open(login: GatewayLogin): Promise<void> {
    const client = new GatewayClient();
    this.client = client;
    this.connectionText = '正在连接网关…';
    this.notify();
    client.onPush = () => this.queueRefresh();
    client.onDisconnect = (message: string) => this.disconnected(client, message);
    await client.connect(login.endpoint);
    const role = await client.login(login.username, login.password);
    if (this.client !== client) throw new Error('网关连接已改变');
    this.role = role;
    await this.refresh(client);
    const scenes = await client.request<SceneListResult>('scene.list');
    if (this.client !== client) throw new Error('网关连接已改变');
    if (!scenes.ok || scenes.data === undefined) throw new Error(scenes.message ?? '无法读取网关场景');
    this.scenes = scenes.data.scenes.map((scene) => new SceneOption(scene.id, scene.name));
    this.authenticated = true;
    this.attempts = 0;
    this.connectionText = '网关已连接';
    this.pollTimer = setInterval(() => this.queueRefresh(), 5000);
    this.notify();
  }

  private disconnected(client: GatewayClient, message: string): void {
    if (this.client !== client) return;
    this.client = null;
    clearInterval(this.pollTimer);
    clearTimeout(this.refreshTimer);
    this.refreshTimer = -1;
    this.refreshBusy = false;
    this.connectionText = message;
    this.notify();
    if (this.authenticated) this.scheduleReconnect();
  }

  private scheduleReconnect(): void {
    const login = this.login;
    if (login === null || this.reconnectTimer !== -1) return;
    if (this.attempts >= 5) {
      this.connectionText = '无法自动重连，请重新连接网关';
      this.notify();
      return;
    }
    this.attempts += 1;
    this.reconnectTimer = setTimeout(() => {
      this.reconnectTimer = -1;
      if (this.login !== login) return;
      this.open(login).catch((error: Error) => {
        if (this.login !== login) return;
        const failedClient = this.client;
        if (failedClient !== null) {
          failedClient.close();
          this.disconnected(failedClient, error.message);
        } else {
          this.scheduleReconnect();
        }
      });
    }, this.attempts * 2000);
  }

  private queueRefresh(): void {
    const client = this.client;
    if (client === null || this.refreshTimer !== -1 || this.refreshBusy || !this.isOnline()) return;
    this.refreshTimer = setTimeout(() => {
      this.refreshTimer = -1;
      if (this.client !== client) return;
      this.refreshBusy = true;
      this.refresh(client).catch((error: Error) => {
        if (this.client !== client) return;
        client.close(error.message);
        this.disconnected(client, error.message);
      }).finally(() => {
        if (this.client === client) this.refreshBusy = false;
      });
    }, 120);
  }

  private async refresh(client: GatewayClient): Promise<void> {
    const result = await client.request<DeviceListResult>('device.list');
    if (this.client !== client) throw new Error('网关连接已改变');
    if (!result.ok || result.data === undefined) throw new Error(result.message ?? '读取网关设备失败');
    this.snapshot = result.data;
    this.notify();
  }

  start(): void {}

  stop(): void {
    clearInterval(this.pollTimer);
    clearTimeout(this.refreshTimer);
    clearTimeout(this.reconnectTimer);
    this.refreshTimer = -1;
    this.reconnectTimer = -1;
    this.refreshBusy = false;
    this.client?.close();
    this.client = null;
    this.login = null;
    this.snapshot = null;
    this.scenes = [];
    this.role = '';
    this.sceneText = '';
    this.attempts = 0;
    this.authenticated = false;
    this.connectionText = '未连接';
    this.activeCommands.clear();
    this.actionMessages.clear();
    this.notify();
  }

  isOnline(): boolean { return this.client !== null && this.connectionText === '网关已连接'; }
  canWrite(): boolean { return this.isOnline() && (this.role === 'admin' || this.role === 'member'); }
  getConnectionText(): string { return this.connectionText; }
  getScenes(): SceneOption[] { return this.scenes.slice(); }
  getSceneText(): string { return this.sceneText; }

  listDevices(): DeviceState[] {
    const snapshot = this.snapshot;
    if (snapshot === null) return [];
    const devices = mapGatewayDevices(snapshot, !this.canWrite());
    for (const device of devices) {
      if (!this.isOnline()) {
        device.online = false;
        device.statusText = '离线 · 上次上报状态';
      }
      device.pending = this.activeCommands.has(device.id);
      device.commandText = this.actionMessages.get(device.id) ?? '';
    }
    return devices;
  }

  getDevice(id: string): DeviceState | undefined {
    return this.listDevices().find((device) => device.id === id);
  }

  subscribe(listener: DeviceChangeListener): void { this.listeners.add(listener); }
  unsubscribe(listener: DeviceChangeListener): void { this.listeners.delete(listener); }
  private notify(): void { this.listeners.forEach((listener) => listener()); }

  private control(id: string, capability: string, value: GatewayValue): void {
    const params: ControlParams = { deviceId: id, capability: capability, value: value };
    this.perform(id, 'control.set', params, capability, value);
  }

  private async updateCommand(client: GatewayClient, id: string, method: string, params: Object,
    capability: string, expected: GatewayValue): Promise<string> {
    const reply = await client.request<CommandResult>(method, params);
    if (!reply.ok || !reply.data?.ok) {
      throw new Error(reply.message ?? reply.data?.message ?? '控制执行失败');
    }
    if (capability === '') return '网关场景已执行';
    for (let attempt = 0; attempt < 6; attempt += 1) {
      await new Promise<void>((resolve) => setTimeout(resolve, 120));
      await this.refresh(client);
      const values = this.snapshot?.states[id];
      if (values?.[capability] === expected) return '设备状态已确认';
    }
    return '网关已回执，设备状态尚未确认';
  }

  private perform(id: string, method: string, params: Object, capability: string, expected: GatewayValue): void {
    const client = this.client;
    const login = this.login;
    if (client === null || login === null || !this.canWrite() || this.activeCommands.has(id)) return;
    this.activeCommands.add(id);
    this.setCommandText(id, '正在执行…');
    this.updateCommand(client, id, method, params, capability, expected).then((message: string) => {
      if (this.login === login) this.setCommandText(id, message);
    }).catch((error: Error) => {
      if (this.login === login) this.setCommandText(id, error.message || '设备结果未确认');
    }).finally(() => {
      if (this.login !== login) return;
      this.activeCommands.delete(id);
      this.notify();
    });
  }

  private setCommandText(id: string, text: string): void {
    if (id === '@scene') this.sceneText = text;
    else this.actionMessages.set(id, text);
    this.notify();
  }

  setPower(id: string, on: boolean): void { this.control(id, 'switch', on); }
  setBrightness(id: string, value: number): void { this.control(id, 'brightness', value); }
  setTargetTemp(id: string, value: number): void { this.control(id, 'target_temp', value); }
  setAcMode(id: string, mode: AcMode): void { this.control(id, 'hvac_mode', mode); }
  setAcFanSpeed(id: string, speed: AcFanSpeed): void { this.control(id, 'fan_speed', speed); }
  setCurtainPosition(id: string, _value: number): void { this.setCommandText(id, '网关未提供窗帘控制'); }
  triggerSmokeAlarm(id: string): void { this.setCommandText(id, '网关未提供烟感模拟操作'); }
  acknowledgeAlarm(id: string): void { this.setCommandText(id, '网关未提供烟感解除操作'); }

  setLockState(id: string, locked: boolean): void {
    if (!locked) {
      this.setCommandText(id, '输入网关门禁 PIN 后解锁');
      return;
    }
    const params: DeviceIdParams = { deviceId: id };
    this.perform(id, 'access.lock', params, 'lock_state', 'locked');
  }

  openLock(id: string, pin: string): void {
    if (!/^\d{4,8}$/.test(pin)) {
      this.setCommandText(id, '请输入 4–8 位门禁 PIN');
      return;
    }
    const params: AccessOpenParams = { deviceId: id, confirm: pin };
    this.perform(id, 'access.open', params, 'lock_state', 'unlocked');
  }

  runScene(id: string): void {
    const params: SceneRunParams = { sceneId: id };
    this.perform('@scene', 'scene.run', params, '', false);
  }
}
