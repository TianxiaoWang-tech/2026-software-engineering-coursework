import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';

const STORE: string = 'acPresetsV1';
const FIELDS: string[] = ['hvac_mode', 'target_temp', 'fan_speed', 'swing'];
const BLUE: string = '#3468DF';
const MUTED: string = '#526B85';

interface Preset {
  scope: string;
  values: StateMap;
}

interface Adjustment {
  key: string;
  label: string;
  value: boolean | number | string;
  status: string;
  canApply: boolean;
}

const LABELS: Map<string, string> = new Map<string, string>([
  ['hvac_mode', '模式'], ['target_temp', '温度'], ['fan_speed', '风速'], ['swing', '摆风'],
  ['cool', '制冷'], ['heat', '制热'], ['dry', '除湿'], ['fan', '送风'], ['auto', '自动'],
  ['low', '低'], ['medium_low', '中低'], ['medium', '中'], ['medium_high', '中高'], ['high', '高'],
]);

function format(key: string, value: boolean | number | string): string {
  if (typeof value === 'number') return value + '℃';
  if (typeof value === 'boolean') return value ? '开启' : '关闭';
  const label = LABELS.get(value) ?? value;
  return key === 'fan_speed' ? label + '风' : label;
}

function scopeOf(id: string): string {
  const address = (AppStorage.get<string>('gatewayHost') ?? '').trim().toLowerCase();
  const match = /^(?:(wss?):\/\/)?([a-z0-9._-]+|\[[0-9a-f:.]+\])(?::([0-9]+))?\/?$/.exec(address);
  const port = match?.[3] ?? AppStorage.get<string>('gatewayPort') ?? '8765';
  return JSON.stringify([match?.[1] ?? 'ws', match?.[2] ?? address, port, gateway.currentUserName, id]);
}

function blocked(d: DeviceRecord, key: string, value: boolean | number | string): string {
  const cap = d.capabilities.find((c: CapabilityDescriptor) => c.kind === key);
  if (!cap || cap.role === 'setting' || !cap.writable) return '不支持';
  if (cap.allowed === false) return '无权限';
  if (key === 'target_temp' && typeof value === 'number' && cap.valueType === 'number') {
    const min = cap.min ?? 16;
    const step = cap.step ?? 1;
    const position = (value - min) / step;
    return Number.isFinite(value) && value >= min && value <= (cap.max ?? 30) && step > 0 &&
      Math.abs(position - Math.round(position)) < 0.0001 ? '' : '超出范围';
  }
  if (key === 'swing' && cap.valueType === 'boolean' && typeof value === 'boolean') return '';
  if ((key === 'hvac_mode' || key === 'fan_speed') && cap.valueType === 'enum' &&
    typeof value === 'string' && cap.enumValues?.includes(value)) return '';
  return '不支持';
}

@Component
export struct ClimatePreset {
  @Prop @Watch('reset') deviceId: string;
  @Prop available: boolean;
  @Link pending: boolean;
  @State saved: StateMap = {};
  @State changes: Adjustment[] = [];
  @State preview: boolean = false;
  @State status: string = '';
  private scope: string = '';
  private mounted: boolean = false;

  aboutToAppear(): void {
    this.mounted = true;
    if (!AppStorage.has(STORE)) PersistentStorage.persistProp(STORE, '[]');
    this.reset();
  }

  aboutToDisappear(): void {
    this.mounted = false;
  }

  private presets(): Preset[] {
    try {
      const items = JSON.parse(AppStorage.get<string>(STORE) ?? '[]') as Preset[];
      if (Array.isArray(items)) return items.filter((p: Preset) => typeof p?.scope === 'string' && !!p.values);
    } catch {
      // Older or incomplete entries cannot be used.
    }
    return [];
  }

  reset(): void {
    this.scope = scopeOf(this.deviceId);
    const preset = this.presets().find((p: Preset) => p.scope === this.scope);
    this.saved = preset?.values ?? {};
    this.changes = [];
    this.preview = false;
    this.status = '';
  }

  private summary(): string {
    return FIELDS.filter((key: string) => this.saved[key] !== undefined)
      .map((key: string) => (key === 'swing' ? '摆风' : '') + format(key, this.saved[key])).join(' · ');
  }

  private running(data: DeviceListResult | undefined, id: string): DeviceRecord | undefined {
    if (!this.mounted || this.deviceId !== id || scopeOf(id) !== this.scope || gateway.role === 'guest' ||
      !this.available || !data || data.states[id]?.switch !== true) return undefined;
    return data.devices.find((d: DeviceRecord) => d.id === id && d.category === 'ac' && d.online);
  }

  private async prepare(save: boolean): Promise<void> {
    if (this.pending || !this.available) return;
    const id = this.deviceId;
    this.pending = true;
    this.changes = [];
    this.preview = false;
    this.status = '';
    try {
      const data = await gateway.loadDevices();
      const d = this.running(data, id);
      if (!d || !data) {
        promptAction.showToast({ message: '请确认所选空调已开机并在线' });
        return;
      }
      const values: StateMap = {};
      const rows: Adjustment[] = [];
      for (const key of FIELDS) {
        const value = save ? data.states[id][key] : this.saved[key];
        if (value === undefined) continue;
        const reason = blocked(d, key, value);
        if (save) {
          if (reason === '') values[key] = value;
          continue;
        }
        const current = data.states[id][key];
        const label = (LABELS.get(key) ?? key) + '  ' + (current === undefined ? '未知' : format(key, current)) +
          ' → ' + format(key, value);
        const status = reason || (current === value ? '无需调整' : '待恢复');
        const row: Adjustment = { key: key, value: value, label: label, status: status, canApply: status === '待恢复' };
        rows.push(row);
      }
      if (save) {
        if (Object.keys(values).length === 0) {
          promptAction.showToast({ message: '暂无已授权且可保存的参数' });
          return;
        }
        const entries = this.presets().filter((p: Preset) => p.scope !== this.scope);
        const item: Preset = { scope: this.scope, values: values };
        entries.push(item);
        AppStorage.setOrCreate<string>(STORE, JSON.stringify(entries));
        this.saved = values;
        promptAction.showToast({ message: '已保存到本机，仅对当前账号和空调生效' });
      } else {
        this.changes = rows;
        this.preview = true;
      }
    } catch {
      promptAction.showToast({ message: '读取或保存失败，请重试' });
    } finally {
      this.pending = false;
    }
  }

  private async restoreOne(id: string, row: Adjustment): Promise<string> {
    if (!row.canApply || !FIELDS.includes(row.key)) return row.status;
    try {
      // Re-check power and capability permissions between successive commands.
      const before = await gateway.loadDevices();
      const d = this.running(before, id);
      if (!d || !before) return '设备不可用';
      const reason = blocked(d, row.key, row.value);
      if (reason) return reason;
      if (before.states[id][row.key] === row.value) return '无需调整';
      const res = await gateway.control(id, row.key, row.value);
      if (!res.ok) return '执行失败';
      for (let n = 0; n < 4; n++) {
        if (n > 0) await new Promise<void>(resolve => { setTimeout(resolve, 200); });
        const confirmed = await gateway.loadDevices();
        if (!this.running(confirmed, id)) break;
        if (confirmed?.states[id]?.[row.key] === row.value) return '已恢复';
      }
    } catch {
      return '通信异常';
    }
    return '尚未确认';
  }

  private async restore(): Promise<void> {
    if (!this.preview || this.pending || !this.available) return;
    const id = this.deviceId;
    this.pending = true;
    this.preview = false;
    this.status = '逐项核对中';
    const results = this.changes.slice();
    try {
      for (const row of results) {
        if (!this.mounted || this.deviceId !== id) return;
        const status = await this.restoreOne(id, row);
        row.status = status;
      }
      if (this.mounted && this.deviceId === id) {
        this.changes = results;
        this.status = '本次结果';
      }
    } finally {
      this.pending = false;
    }
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        Text('我的常用设置').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
        Text(this.preview ? '恢复预览' : this.status).fontSize(11).fontColor(BLUE)
      }.width('100%')
      Text(this.summary() || '可保存模式、温度、风速和摆风，不包含开关。')
        .fontSize(13).fontColor(MUTED).width('100%')
      if (!this.available) {
        Text('请先开机并确认设备在线。').fontSize(12).fontColor('#B45309').width('100%')
      }
      ForEach(this.changes, (row: Adjustment) => {
        Row() {
          Text(row.label).fontSize(12).fontColor('#364B64').layoutWeight(1)
          Text(row.status).fontSize(12).fontColor(row.status === '已恢复' ? '#087C72' :
            (row.status === '无需调整' || row.status === '待恢复' ? MUTED : '#B45309'))
        }.width('100%')
      }, (row: Adjustment) => row.key + ':' + row.status + ':' + row.label)
      Row({ space: 8 }) {
        if (this.preview) {
          Button('取消').layoutWeight(1).height(36).fontSize(13).backgroundColor('#EEF3FF').fontColor(BLUE)
            .onClick(() => { this.reset(); })
          Button('确认恢复').layoutWeight(1).height(36).fontSize(13).backgroundColor(BLUE)
            .enabled(this.available && !this.pending && this.changes.some((r: Adjustment) => r.canApply))
            .onClick(() => this.restore())
        } else {
          Button(this.summary() ? '覆盖保存' : '保存当前参数').layoutWeight(1).height(36).fontSize(13)
            .backgroundColor('#EEF3FF').fontColor(BLUE)
            .enabled(!this.pending && this.available).onClick(() => this.prepare(true))
          if (this.summary()) {
            Button('预览恢复').layoutWeight(1).height(36).fontSize(13).backgroundColor(BLUE)
              .enabled(!this.pending && this.available).onClick(() => this.prepare(false))
          }
        }
      }.width('100%')
    }.padding(16).width('100%').backgroundColor(Color.White).borderRadius(16)
  }
}
