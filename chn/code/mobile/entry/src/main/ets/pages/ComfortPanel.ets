import { gateway } from '../net/GatewayClient';

export interface ComfortReading {
  id: string;
  name: string;
  temperature: number;
  humidity: number;
  current: boolean;
  at: number;
}

interface ComfortRange {
  scope: string;
  low: number;
  high: number;
  dry: number;
  wet: number;
}

const STORE: string = 'comfortRangesV1';
const INK: string = '#182E49';
const BLUE: string = '#3468DF';
const TEAL: string = '#087C72';
const MUTED: string = '#526B85';
const AMBER: string = '#AC481A';

function scopeOf(): string {
  const address = (AppStorage.get<string>('gatewayHost') ?? '').trim().toLowerCase();
  const match = /^(?:(wss?):\/\/)?([a-z0-9._-]+|\[[0-9a-f:.]+\])(?::([0-9]+))?\/?$/.exec(address);
  const port = match?.[3] ?? AppStorage.get<string>('gatewayPort') ?? '8765';
  return JSON.stringify([match?.[1] ?? 'ws', match?.[2] ?? address, port, gateway.currentUserName]);
}

function savedRanges(): ComfortRange[] {
  try {
    const rows = JSON.parse(AppStorage.get<string>(STORE) ?? '[]') as ComfortRange[];
    if (Array.isArray(rows)) {
      return rows.filter((r: ComfortRange) => typeof r?.scope === 'string' &&
        Number.isInteger(r.low) && Number.isInteger(r.high) && Number.isInteger(r.dry) && Number.isInteger(r.wet) &&
        r.low >= 10 && r.low < r.high && r.high <= 40 && r.dry >= 10 && r.dry < r.wet && r.wet <= 95);
    }
  } catch {
    // Ignore unreadable preferences. The user can still select and save a new range.
  }
  return [];
}

function sampleTime(at: number): string {
  const d = new Date(at);
  return (d.getMonth() + 1) + '/' + d.getDate() + ' ' + d.getHours().toString().padStart(2, '0') +
    ':' + d.getMinutes().toString().padStart(2, '0');
}

@Component
export struct ComfortPanel {
  @Prop sensors: ComfortReading[] = [];
  @StorageProp('gatewayConnected') connected: boolean = false;
  @State low: number = 20;
  @State high: number = 26;
  @State dry: number = 40;
  @State wet: number = 60;
  @State editing: boolean = false;
  @State error: boolean = false;
  private scope: string = '';

  aboutToAppear(): void {
    if (!AppStorage.has(STORE)) PersistentStorage.persistProp(STORE, '[]');
    this.scope = scopeOf();
    this.restore();
  }

  private restore(defaults: boolean = false): void {
    const r = defaults ? undefined : savedRanges().find((item: ComfortRange) => item.scope === this.scope);
    this.low = r?.low ?? 20;
    this.high = r?.high ?? 26;
    this.dry = r?.dry ?? 40;
    this.wet = r?.wet ?? 60;
    this.error = false;
  }

  private save(): void {
    if (!gateway.currentUserName || this.scope !== scopeOf()) {
      this.error = true;
      return;
    }
    try {
      const others = savedRanges().filter((r: ComfortRange) => r.scope !== this.scope);
      const range: ComfortRange = { scope: this.scope, low: this.low, high: this.high, dry: this.dry, wet: this.wet };
      others.push(range);
      AppStorage.setOrCreate<string>(STORE, JSON.stringify(others));
      this.editing = false;
      this.error = false;
    } catch {
      this.error = true;
    }
  }

  private advice(r: ComfortReading): string {
    const tips: string[] = [];
    if (r.temperature > this.high) tips.push('偏热，可调低空调目标温度');
    if (r.temperature < this.low) tips.push('偏冷，可适当升温');
    if (r.humidity > this.wet) tips.push('偏湿，可开启除湿模式');
    if (r.humidity < this.dry) tips.push('偏干，可适当加湿');
    return tips.join('。') + (tips.length ? '。' : '');
  }

  @Builder
  adjust(title: string, value: () => number, unit: string, min: () => number, max: () => number, step: number, change: (n: number) => void) {
    Row({ space: 8 }) {
      Text(title).fontSize(13).fontColor(INK).layoutWeight(1)
      Button('−').height(32).width(40).fontColor(BLUE).backgroundColor('#E6EFFF')
        .enabled(value() - step >= min()).onClick(() => change(value() - step))
      Text(value() + unit).width(58).fontSize(15).textAlign(TextAlign.Center).fontWeight(FontWeight.Bold).fontColor(INK)
      Button('+').height(32).width(40).fontColor(BLUE).backgroundColor('#E6EFFF')
        .enabled(value() + step <= max()).onClick(() => change(value() + step))
    }.width('100%')
  }

  @Builder
  room(r: ComfortReading) {
    Column({ space: 6 }) {
      Row({ space: 6 }) {
        Text(r.name).fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK)
          .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.connected && r.current && Number.isFinite(r.temperature) && Number.isFinite(r.humidity)) {
          Text(r.temperature.toFixed(1) + ' ℃   ' + r.humidity.toFixed(0) + '%')
            .fontColor(INK).fontSize(14).fontWeight(FontWeight.Bold)
        }
      }.width('100%')
      if (!this.connected || !r.current || !Number.isFinite(r.temperature) || !Number.isFinite(r.humidity)) {
        Text('暂无实时数据 · 上次采样 ' + sampleTime(r.at)).fontSize(12).fontColor(MUTED)
      } else if (this.advice(r)) {
        Text(this.advice(r)).fontSize(13).fontColor(AMBER).lineHeight(20)
      } else {
        Text('温度和湿度均在偏好范围内').fontSize(13).fontColor(TEAL)
      }
    }.width('100%').alignItems(HorizontalAlign.Start).padding(12).backgroundColor('#F3F7FC').borderRadius(12)
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        Text('个人舒适度').fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
        if (!this.editing) {
          Button('调整偏好').fontSize(12).height(32).backgroundColor('#E6EFFF').fontColor(BLUE)
            .onClick(() => { this.editing = true; })
        } else {
          Text('预览中').fontSize(12).fontColor(BLUE)
        }
      }.width('100%')
      Text('温度 ' + this.low + '–' + this.high + ' ℃     相对湿度 ' + this.dry + '–' + this.wet + '%')
        .fontSize(14).fontColor(BLUE).fontWeight(FontWeight.Medium)
      ForEach(this.sensors, (r: ComfortReading) => {
        this.room(r)
      }, (r: ComfortReading) => [r.id, r.name, String(r.at), String(r.current), String(r.temperature), String(r.humidity)].join('|'))
      if (!this.sensors.length) {
        Text('等待温湿度传感器上报').fontSize(13).fontColor(MUTED)
      }
      if (this.editing) {
        this.adjust('温度下限', () => this.low, ' ℃', () => 10, () => this.high - 1, 1, (n: number) => { this.low = n; })
        this.adjust('温度上限', () => this.high, ' ℃', () => this.low + 1, () => 40, 1, (n: number) => { this.high = n; })
        this.adjust('湿度下限', () => this.dry, '%', () => 10, () => this.wet - 5, 5, (n: number) => { this.dry = n; })
        this.adjust('湿度上限', () => this.wet, '%', () => this.dry + 5, () => 95, 5, (n: number) => { this.wet = n; })
        if (this.error) {
          Text('保存失败，请重新进入看板后重试').fontSize(12).fontColor(AMBER)
        }
        Row({ space: 8 }) {
          Button('恢复默认').fontSize(13).height(36).fontColor(MUTED).backgroundColor('#F3F7FC').layoutWeight(1)
            .onClick(() => { this.restore(true); })
          Button('取消').fontSize(13).height(36).fontColor(MUTED).backgroundColor('#F3F7FC').layoutWeight(1)
            .onClick(() => { this.restore(); this.editing = false; })
          Button('保存').fontSize(13).height(36).backgroundColor(TEAL).layoutWeight(1)
            .onClick(() => this.save())
        }.width('100%')
      }
      Text('偏好仅保存在本机当前网关和账号下，不会控制设备或修改家庭告警。')
        .fontSize(12).fontColor(MUTED).lineHeight(18)
    }.alignItems(HorizontalAlign.Start).padding(16).backgroundColor('#FFFFFF').borderRadius(18).width('100%')
  }
}
