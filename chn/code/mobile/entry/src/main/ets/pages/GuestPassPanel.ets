import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceRecord } from '../model/Types';

interface GuestGrant {
  userId: string;
  deviceId: string;
  until: number;
}

interface GuestList {
  now: number;
  passes: GuestGrant[];
}

interface GuestChange {
  userId: string;
  deviceId: string;
  seconds: number;
}

const BLUE: string = '#4C7DF0';
const GREEN: string = '#087960';

@Component
export struct GuestPassPanel {
  @Prop userId: string = '';
  @Prop userName: string = '';
  onClose: () => void = () => {};
  @StorageProp('gatewayConnected') connected: boolean = false;
  @State duration: number = 30;
  @State devices: DeviceRecord[] = [];
  @State grants: GuestGrant[] = [];
  @State now: number = 0;
  @State loading: boolean = true;
  @State saving: string = '';
  @State problem: string = '';
  private timer: number = -1;
  private clockOffset: number = 0;
  private lastSync: number = 0;
  private reading: boolean = false;
  private serial: number = 0;

  aboutToAppear(): void {
    this.reload();
    this.timer = setInterval(() => {
      this.now = Date.now() + this.clockOffset;
      if (this.connected && Date.now() - this.lastSync >= 5000) this.reload();
    }, 1000);
  }

  aboutToDisappear(): void {
    clearInterval(this.timer);
    this.serial++;
  }

  private canShare(d: DeviceRecord): boolean {
    if (d.category !== 'light' && d.category !== 'ac') return false;
    if (!d.acl || !d.acl.visibleToMembers || d.acl.memberControls.indexOf('switch') < 0) return false;
    return d.capabilities.some((c: CapabilityDescriptor): boolean =>
      c.kind === 'switch' && c.writable && c.role !== 'setting');
  }

  private sync(data: GuestList): void {
    // Anchor the display to the server clock; the gateway itself enforces expiry.
    this.lastSync = Date.now();
    this.clockOffset = data.now - this.lastSync;
    this.now = data.now;
    this.grants = data.passes.filter((g: GuestGrant): boolean => g.userId === this.userId);
    this.problem = '';
  }

  private async reload(): Promise<void> {
    if (this.reading || this.saving.length > 0) return;
    this.reading = true;
    this.lastSync = Date.now();
    const revision = ++this.serial;
    try {
      const list = await gateway.loadDevices();
      if (revision !== this.serial) return;
      const res = await gateway.request<GuestList>('guest.list');
      if (revision !== this.serial) return;
      if (!list || !res.ok || !res.data) {
        this.problem = res.message ?? '无法获取设备和权限，请重试。';
        return;
      }
      this.devices = list.devices.filter((d: DeviceRecord): boolean => this.canShare(d));
      this.sync(res.data);
    } catch {
      if (revision === this.serial) this.problem = '无法确认授权状态，请刷新。';
    } finally {
      this.reading = false;
      if (revision === this.serial) this.loading = false;
    }
  }

  private async change(d: DeviceRecord, seconds: number): Promise<void> {
    if (this.saving.length > 0 || !this.connected) return;
    const revision = ++this.serial;
    this.saving = d.id;
    const params: GuestChange = { userId: this.userId, deviceId: d.id, seconds: seconds };
    try {
      const res = await gateway.request<GuestList>('guest.change', params);
      if (revision !== this.serial) return;
      if (res.ok && res.data) {
        this.sync(res.data);
        promptAction.showToast({ message: seconds > 0 ? '已开放开关权限' : '已撤销开关权限' });
      } else {
        this.problem = res.message ?? '修改失败，请刷新。';
      }
    } catch {
      if (revision === this.serial) this.problem = '未收到网关确认，请刷新后核对授权。';
    } finally {
      if (revision === this.serial) this.saving = '';
    }
  }

  private remaining(id: string): number {
    const g = this.grants.find((item: GuestGrant): boolean => item.deviceId === id);
    return g ? Math.max(0, Math.ceil((g.until - this.now) / 1000)) : 0;
  }

  private countdown(seconds: number): string {
    const m = Math.floor(seconds / 60);
    const s = seconds % 60;
    return `剩余 ${m < 10 ? '0' : ''}${m}:${s < 10 ? '0' : ''}${s}`;
  }

  @Builder
  durationChoice(label: string, seconds: number) {
    Button(label).fontSize(13).height(36).layoutWeight(1)
      .backgroundColor(this.duration === seconds ? BLUE : '#EEF3FF')
      .fontColor(this.duration === seconds ? '#FFFFFF' : BLUE)
      .onClick(() => (this.duration = seconds))
  }

  @Builder
  deviceRow(d: DeviceRecord) {
    Row({ space: 10 }) {
      Column({ space: 5 }) {
        Text(d.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937')
          .maxLines(2).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text((d.online ? '在线  ·  ' : '离线  ·  ') +
          (this.remaining(d.id) > 0 ? this.countdown(this.remaining(d.id)) : '只读'))
          .fontSize(12).fontColor(this.remaining(d.id) > 0 ? GREEN : '#68758A')
      }.alignItems(HorizontalAlign.Start).layoutWeight(1)
      if (this.remaining(d.id) > 0) {
        Button(this.saving === d.id ? '处理中' : '撤销')
          .width(86).height(36).fontSize(13).fontColor('#B42318').backgroundColor('#FEE4E2')
          .enabled(this.connected && this.saving.length === 0)
          .onClick(() => this.change(d, 0))
      } else {
        Button(this.saving === d.id ? '处理中' : '授权')
          .width(86).height(36).fontSize(13).fontColor(BLUE).backgroundColor('#EEF3FF')
          .enabled(this.connected && this.saving.length === 0)
          .onClick(() => this.change(d, this.duration))
      }
    }.width('100%').padding(14).borderRadius(14).backgroundColor('#FFFFFF')
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Button('←').width(38).height(38).padding(0).fontSize(16)
          .backgroundColor('#E8EEFC').fontColor(BLUE).onClick(() => this.onClose())
        Text('访客限时授权').fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
        Button('刷新').fontSize(12).height(34).backgroundColor('#E8EEFC').fontColor(BLUE)
          .enabled(this.connected && this.saving.length === 0).onClick(() => this.reload())
      }.width('100%')
      Column({ space: 10 }) {
        Text(`授权给 ${this.userName}`).fontSize(16).fontWeight(FontWeight.Bold).fontColor('#1F2937')
        Text('选择时长，再为指定灯或空调开放开关。到期、撤销或网关重启后恢复只读。')
          .fontSize(12).fontColor('#53637A').lineHeight(18)
        Row({ space: 8 }) {
          this.durationChoice('30 秒', 30)
          this.durationChoice('30 分钟', 1800)
          this.durationChoice('1 小时', 3600)
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16).backgroundColor('#FFFFFF').borderRadius(16)
      if (this.problem.length > 0 || !this.connected) {
        Text(!this.connected ? '网关已断开，授权状态待确认。' : this.problem).fontSize(13).fontColor('#B42318')
      } else if (this.loading) {
        Text('正在读取设备权限…').fontSize(13).fontColor('#68758A')
      } else if (this.devices.length === 0) {
        Text('暂无可授权设备。请先为普通用户开放灯或空调的开关权限。').fontSize(13).fontColor('#68758A')
      } else {
        Scroll() {
          Column({ space: 8 }) {
            ForEach(this.devices, (d: DeviceRecord) => {
              this.deviceRow(d)
            }, (d: DeviceRecord) => `${d.id}:${d.online}:${d.name}`)
          }.width('100%')
        }.width('100%').layoutWeight(1).align(Alignment.Top)
      }
    }.width('100%').height('100%').padding(16).backgroundColor('#F3F5F9')
  }
}
