import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceListResult, DeviceRecord } from '../model/Types';

const INK: string = '#182E49';
const GRAY: string = '#526B85';
const BLUE: string = '#3468DF';
const RED: string = '#BB4428';
const TEAL: string = '#087C72';

interface CheckItem {
  id: string;
  name: string;
  category: string;
  detail: string;
  eligible: boolean;
}

interface ShutdownResult {
  name: string;
  detail: string;
  confirmed: boolean;
}

function permitted(): boolean {
  return gateway.isAdmin || gateway.role === 'member';
}

function inspectDevice(d: DeviceRecord, data: DeviceListResult): CheckItem {
  const item: CheckItem = { id: d.id, name: d.name, category: d.category, detail: '', eligible: false };
  const state = data.states[d.id];
  const revision = data.revisions?.[d.id];
  if (!d.online || revision?.online === false) {
    item.detail = '设备离线，状态无法确认';
  } else if (revision?.stale === true || !state) {
    item.detail = '缺少最新状态，请现场核对';
  } else if (d.category === 'lock') {
    const warnings: string[] = [];
    if (state.door_state !== 'closed') {
      warnings.push(state.door_state === 'open' || state.door_state === 'ajar' ? '门未关闭' : '门状态未知');
    }
    if (state.lock_state !== 'locked') {
      warnings.push(state.lock_state === 'unlocked' ? '未上锁' : '锁态未知');
    }
    item.detail = warnings.join(' · ');
  } else if (d.category === 'light' || d.category === 'ac') {
    if (state.switch === true) {
      item.eligible = permitted() && d.capabilities.some((c: CapabilityDescriptor): boolean =>
        c.kind === 'switch' && c.writable && c.role !== 'setting' &&
          (gateway.isAdmin ? c.allowed !== false : c.allowed === true));
      item.detail = item.eligible ? '仍开启 · 可关闭' : '仍开启 · 无开关权限';
    } else if (state.switch !== false) {
      item.detail = '开关状态未知';
    }
  }
  return item;
}

@Component
export struct AwayCheck {
  @StorageProp('gatewayConnected') connected: boolean = false;
  @State items: CheckItem[] = [];
  @State results: ShutdownResult[] = [];
  @State busy: boolean = false;
  @State status: string = '';
  @State fresh: boolean = false;
  private visible: boolean = false;
  private account: string = '';

  aboutToAppear(): void {
    this.visible = true;
    this.account = gateway.currentUserName;
    this.refresh();
  }

  aboutToDisappear(): void {
    this.visible = false;
  }

  private available(): boolean {
    return this.visible && this.connected && permitted() && this.account === gateway.currentUserName;
  }

  private targets(): CheckItem[] {
    return this.items.filter((item: CheckItem): boolean => item.eligible);
  }

  private async read(): Promise<DeviceListResult | undefined> {
    if (!this.available()) return undefined;
    try {
      const data = await gateway.loadDevices();
      return this.available() ? data : undefined;
    } catch {
      return undefined;
    }
  }

  private async inspect(): Promise<void> {
    const data = await this.read();
    if (!this.visible) return;
    this.fresh = !!data;
    if (!data) {
      this.items = [];
      this.status = '无法读取最新状态，请重新检查';
      return;
    }
    const rows: CheckItem[] = [];
    for (const device of data.devices) {
      const item = inspectDevice(device, data);
      if (item.detail !== '') rows.push(item);
    }
    this.items = rows;
    const time = new Date();
    this.status = `${time.toTimeString().slice(0, 8)} · 已检查 ${data.devices.length} 台可见设备`;
  }

  private async refresh(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    this.status = '正在检查可见设备…';
    try {
      await this.inspect();
    } finally {
      if (this.visible) this.busy = false;
    }
  }

  // Never enlarge the confirmed list. A new device, changed permissions or
  // missing state must not become a shutdown command.
  private async closeOne(target: CheckItem): Promise<ShutdownResult> {
    const result: ShutdownResult = { name: target.name, detail: '未下发，无法核对设备', confirmed: false };
    const snapshot = await this.read();
    if (!snapshot) return result;
    const d = snapshot.devices.find((item: DeviceRecord): boolean => item.id === target.id);
    if (!d || d.name !== target.name || d.category !== target.category) return result;
    const current = inspectDevice(d, snapshot);
    if (!current.eligible) {
      result.detail = '已跳过 · ' + (current.detail || '设备已关闭');
      return result;
    }
    if (!this.available()) return result;
    try {
      const response = await gateway.control(d.id, 'switch', false);
      if (!response.ok) {
        result.detail = '关闭失败 · ' + (response.message ?? '网关未确认');
        return result;
      }
    } catch {
      result.detail = '通信异常，关闭结果未确认';
      return result;
    }
    result.detail = '已下发，未确认关闭';
    for (let i = 0; i < 3 && this.available(); i++) {
      if (i > 0) await new Promise<void>(resolve => { setTimeout(resolve, 300); });
      const after = await this.read();
      if (!after) break;
      const device = after.devices.find((other: DeviceRecord): boolean => other.id === target.id);
      if (!device || device.category !== target.category || device.name !== target.name) break;
      if (inspectDevice(device, after).detail === '' && after.states[target.id]?.switch === false) {
        result.confirmed = true;
        result.detail = '已回读关闭状态';
        break;
      }
    }
    return result;
  }

  private async confirmShutdown(): Promise<void> {
    if (this.busy || !this.available() || !this.fresh) return;
    const selected = this.targets();
    if (!selected.length) return;
    this.busy = true;
    try {
      const names = selected.map((item: CheckItem): string => item.name).join('、');
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: `确认关闭 ${selected.length} 台设备？`,
        message: names + '。仅关闭以上灯光和空调，不操作门锁。',
        buttons: [{ text: '取消', color: GRAY }, { text: '确认关闭', color: BLUE }]
      });
      if (choice.index !== 1 || !this.available()) return;
      this.results = [];
      this.fresh = false;
      for (const target of selected) {
        if (!this.visible) return;
        this.status = '正在核对 · ' + target.name;
        const result = await this.closeOne(target);
        if (!this.visible) return;
        this.results = this.results.concat(result);
      }
      await this.inspect();
    } catch {
      if (this.visible) await this.inspect();
    } finally {
      if (this.visible) this.busy = false;
    }
  }

  @Builder
  itemRow(name: string, detail: string, color: string) {
    Row({ space: 12 }) {
      Text(name).fontSize(14).fontColor(INK).fontWeight(FontWeight.Medium).layoutWeight(1)
      Text(detail).fontSize(13).fontColor(color).textAlign(TextAlign.End).constraintSize({ maxWidth: '60%' })
    }.width('100%')
  }

  build() {
    Scroll() {
      Column({ space: 14 }) {
        Row({ space: 8 }) {
          Text(this.connected ? this.status : '网关已断开，当前状态无法确认')
            .fontSize(12).fontColor(this.connected && (this.busy || this.fresh) ? GRAY : RED).layoutWeight(1)
          Button('重新检查').fontSize(12).height(32).backgroundColor('#E5EEFF').fontColor(BLUE)
            .enabled(!this.busy && this.connected).onClick(() => this.refresh())
        }.width('100%')
        if (this.connected && this.fresh) {
          Column({ space: 16 }) {
            Text(`待关注 · ${this.items.length} 台`).fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
            if (this.items.length === 0) {
              Text('当前可见设备未报告待处理项').fontSize(14).fontColor(GRAY)
            }
            ForEach(this.items, (item: CheckItem) => {
              this.itemRow(item.name, item.detail, item.eligible ? BLUE : RED)
            }, (item: CheckItem) => JSON.stringify(item))
            if (this.targets().length > 0) {
              Button(`一键关闭灯光和空调（${this.targets().length} 台）`)
                .width('100%').height(42).fontSize(15).backgroundColor(BLUE)
                .enabled(!this.busy).onClick(() => this.confirmShutdown())
            }
          }.alignItems(HorizontalAlign.Start).padding(16).width('100%').backgroundColor('#FFFFFF').borderRadius(18)
        }
        if (this.results.length > 0) {
          Column({ space: 14 }) {
            Text('上次关闭结果').fontSize(16).fontWeight(FontWeight.Bold).fontColor(INK)
            ForEach(this.results, (result: ShutdownResult) => {
              this.itemRow(result.name, result.detail, result.confirmed ? TEAL : RED)
            }, (result: ShutdownResult, i: number) => i.toString() + JSON.stringify(result))
          }.alignItems(HorizontalAlign.Start).padding(16).width('100%').backgroundColor('#FFFFFF').borderRadius(18)
        }
        Text('仅检查当前账号可见的设备。门锁只显示状态，离线设备不会下发指令。离家前请现场确认门已关好并上锁。')
          .fontSize(12).lineHeight(19).fontColor(GRAY).width('100%')
      }.width('100%').padding({ bottom: 18 })
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
  }
}
