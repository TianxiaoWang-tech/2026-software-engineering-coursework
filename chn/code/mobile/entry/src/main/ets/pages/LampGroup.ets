import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';

const BLUE: string = '#3468DF';
const INK: string = '#182E49';
const GRAY: string = '#596E88';

interface LampOutcome {
  id: string;
  name: string;
  message: string;
  confirmed: boolean;
}

@Component
export struct LampGroup {
  @Prop lights: DeviceRecord[] = [];
  @Prop states: Record<string, StateMap> = {};
  @Link busy: boolean;
  @StorageProp('gatewayConnected') connected: boolean = false;
  @State selected: string[] = [];
  @State operation: string = '开灯';
  @State level: number = 50;
  @State results: LampOutcome[] = [];
  @State progress: string = '';
  private visible: boolean = false;

  aboutToAppear(): void {
    this.visible = true;
  }

  aboutToDisappear(): void {
    this.visible = false;
  }

  private available(): boolean {
    return this.visible && this.connected && (gateway.role === 'member' || gateway.isAdmin);
  }

  private capability(): string {
    return this.operation === '调光' ? 'brightness' : 'switch';
  }

  private targetValue(): boolean | number {
    return this.operation === '调光' ? this.level : this.operation === '开灯';
  }

  private label(): string {
    return this.operation === '调光' ? `调整亮度至 ${this.level}%` : this.operation;
  }

  private reason(d: DeviceRecord): string {
    if (!this.connected || !d.online) return '离线';
    if (gateway.role === 'guest' || d.category !== 'light') return '不可操作';
    const cap = d.capabilities.find((c: CapabilityDescriptor) => c.kind === this.capability());
    if (!cap || !cap.writable || cap.role === 'setting') return '不支持';
    if (cap.allowed === false || (!gateway.isAdmin && cap.allowed !== true)) return '未授权';
    if (this.operation === '调光' && (this.level < (cap.min ?? 1) || this.level > (cap.max ?? 100))) {
      return '超出亮度范围';
    }
    return '';
  }

  private eligible(): DeviceRecord[] {
    return this.lights.filter((d: DeviceRecord) => this.reason(d) === '');
  }

  private targets(): DeviceRecord[] {
    return this.eligible().filter((d: DeviceRecord) => this.selected.indexOf(d.id) >= 0);
  }

  private stateLabel(d: DeviceRecord): string {
    const s = this.states[d.id];
    if (!s || typeof s.switch !== 'boolean') return '未上报';
    return (s.switch ? '已开' : '已关') + (typeof s.brightness === 'number' ? ` · ${s.brightness}%` : '');
  }

  private clearResults(): void {
    this.progress = '';
    this.results = [];
  }

  private toggle(d: DeviceRecord): void {
    if (this.busy || this.reason(d)) return;
    this.clearResults();
    this.selected = this.selected.indexOf(d.id) >= 0
      ? this.selected.filter((id: string) => id !== d.id) : this.selected.concat(d.id);
  }

  private allSelected(): boolean {
    const n = this.eligible().length;
    return n > 0 && this.targets().length === n;
  }

  private async current(target: DeviceRecord): Promise<DeviceListResult | undefined> {
    if (!this.available()) return undefined;
    try {
      const data = await gateway.loadDevices();
      const live = data?.devices.find((d: DeviceRecord) => d.id === target.id);
      if (live && live.name === target.name && this.reason(live) === '' && this.available()) return data;
    } catch {
      // Without a fresh snapshot, skip the command or leave the result unconfirmed.
    }
    return undefined;
  }

  private async applyOne(d: DeviceRecord): Promise<LampOutcome> {
    const result: LampOutcome = { id: d.id, name: d.name, message: '跳过 · 设备或权限无法确认', confirmed: false };
    const before = await this.current(d);
    if (!before || !this.available()) return result;
    const field = this.capability();
    const value = this.targetValue();
    if (before.states[d.id]?.[field] === value) {
      result.confirmed = true;
      result.message = '已符合，无需下发';
      return result;
    }
    try {
      const reply = await gateway.control(d.id, field, value);
      if (!reply.ok) {
        result.message = reply.message ?? '网关拒绝操作';
        return result;
      }
    } catch {
      result.message = '未收到操作回执';
      return result;
    }
    result.message = '已下发，状态待确认';
    for (let attempt = 0; attempt < 3 && this.available(); attempt++) {
      if (attempt > 0) await new Promise<void>(resolve => { setTimeout(resolve, 250); });
      const after = await this.current(d);
      if (!after) break;
      if (after.states[d.id]?.[field] === value) {
        result.confirmed = true;
        result.message = this.operation === '调光' ? `已确认 ${this.level}%` : (value ? '已确认开启' : '已确认关闭');
        break;
      }
    }
    return result;
  }

  private async confirmGroup(): Promise<void> {
    if (this.busy || !this.available()) return;
    const plan = this.targets();
    if (plan.length === 0) return;
    this.busy = true;
    try {
      const names = plan.map((d: DeviceRecord) => d.name).join('、');
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: `${this.label()} · ${plan.length} 盏灯`,
        message: names + '。执行前逐盏核对在线状态与权限。',
        buttons: [{ text: '取消', color: GRAY }, { text: '确认执行', color: BLUE }]
      });
      if (choice.index !== 1 || !this.available()) return;
      this.clearResults();
      for (const lamp of plan) {
        if (!this.visible) return;
        this.progress = '正在核对 · ' + lamp.name;
        const outcome = await this.applyOne(lamp);
        if (!this.visible) return;
        this.results = this.results.concat(outcome);
      }
      const confirmed = this.results.filter((r: LampOutcome) => r.confirmed).length;
      this.progress = `${this.label()} · ${confirmed}/${plan.length} 盏符合目标`;
    } catch {
      if (this.visible) this.progress = '批量操作已停止，请核对灯具状态';
    } finally {
      this.busy = false;
    }
  }

  build() {
    Scroll() {
      Column({ space: 12 }) {
        Row({ space: 6 }) {
          ForEach(['开灯', '关灯', '调光'], (mode: string) => {
            Button(mode).fontSize(14).layoutWeight(1).height(36)
              .backgroundColor(mode === this.operation ? BLUE : '#FFFFFF')
              .fontColor(mode === this.operation ? '#FFFFFF' : GRAY)
              .enabled(!this.busy)
              .onClick(() => {
                this.operation = mode;
                this.selected = this.targets().map((d: DeviceRecord) => d.id);
                this.clearResults();
              })
          }, (mode: string) => mode)
        }.width('100%')
        if (this.operation === '调光') {
          Row() {
            Text('亮度').fontSize(13).fontColor(GRAY)
            Slider({ min: 1, max: 100, value: this.level, step: 1 }).layoutWeight(1)
              .enabled(!this.busy)
              .onChange((v: number) => {
                this.level = Math.round(v);
                this.clearResults();
              })
            Text(`${this.level}%`).fontSize(15).width(46).fontColor(BLUE).textAlign(TextAlign.End)
          }.width('100%')
        }
        Row() {
          Text(`已选 ${this.targets().length} 盏 · 可选 ${this.eligible().length} 盏`)
            .fontSize(14).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
          Button(this.allSelected() ? '取消全选' : '全选可用灯')
            .fontSize(12).height(32).fontColor(BLUE).backgroundColor('#E5EEFF')
            .enabled(!this.busy && this.eligible().length > 0)
            .onClick(() => {
              this.clearResults();
              this.selected = this.allSelected() ? [] : this.eligible().map((d: DeviceRecord) => d.id);
            })
        }.width('100%')
        ForEach(this.lights, (d: DeviceRecord) => {
          Row({ space: 10 }) {
            Text(this.reason(d) === '' && this.selected.indexOf(d.id) >= 0 ? '☑' : '☐')
              .fontSize(22).fontColor(this.reason(d) === '' ? BLUE : '#B3C1CC')
            Text(d.name).fontSize(15).fontColor(INK).layoutWeight(1)
            Text(this.reason(d) || this.stateLabel(d)).fontSize(12).fontColor(this.reason(d) ? '#AE482A' : GRAY)
          }.width('100%').padding(14).backgroundColor('#FFFFFF').borderRadius(14)
            .enabled(!this.busy && this.reason(d) === '').onClick(() => this.toggle(d))
        }, (d: DeviceRecord) => JSON.stringify([d.id, d.name, this.reason(d), this.stateLabel(d)]))
        Button(this.busy ? '处理中…' : '核对并' + this.label()).width('100%').height(42)
          .backgroundColor(BLUE).fontSize(15).enabled(!this.busy && this.targets().length > 0)
          .onClick(() => this.confirmGroup())
        if (this.progress.length > 0) {
          Text(this.progress).fontSize(15).fontWeight(FontWeight.Bold).fontColor(INK).width('100%')
        }
        ForEach(this.results, (r: LampOutcome) => {
          Row({ space: 8 }) {
            Text(r.name).fontSize(14).fontColor(INK).layoutWeight(1)
            Text(r.message).fontSize(13).fontColor(r.confirmed ? '#087C72' : '#B14424')
              .textAlign(TextAlign.End).constraintSize({ maxWidth: '62%' })
          }.width('100%').padding(12).backgroundColor('#FFFFFF').borderRadius(12)
        })
      }.width('100%').padding({ left: 16, right: 16, bottom: 24 })
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
  }
}
