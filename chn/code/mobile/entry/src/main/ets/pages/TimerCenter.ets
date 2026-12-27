import { gateway } from '../net/GatewayClient';
import { promptAction } from '@kit.ArkUI';

interface ShutoffItem {
  id: string;
  name: string;
  timerId: string;
  until: number;
}

interface CancelShutoff {
  deviceId: string;
  seconds: number;
  expectedTimerId: string;
}

@Component
export struct TimerCenter {
  @StorageProp('gatewayConnected') connected: boolean = false;
  @State pending: string = '';
  @State rows: ShutoffItem[] = [];
  @State now: number = Date.now();
  private ticker: number = -1;
  private nextPoll: number = 0;
  private serial: number = 0;
  private mountedHere: boolean = false;
  private unsubscribe: (() => void) | null = null;

  aboutToAppear(): void {
    if (gateway.role === 'guest') return;
    this.mountedHere = true;
    this.reload();
    this.unsubscribe = gateway.subscribe((event: string) => {
      if (event === 'state.snapshot' || event === 'gateway.reconnected') this.reload();
    });
    this.ticker = setInterval(() => {
      const instant = Date.now();
      if (this.rows.length > 0) this.now = instant;
      if (this.connected && instant >= this.nextPoll) this.reload();
    }, 1000);
  }

  aboutToDisappear(): void {
    this.mountedHere = false;
    this.serial++;
    clearInterval(this.ticker);
    this.unsubscribe?.();
  }

  private async reload(): Promise<void> {
    if (!this.mountedHere || !this.connected) return;
    const sequence = ++this.serial;
    this.nextPoll = Date.now() + 15000;
    try {
      const data = await gateway.loadDevices();
      if (this.serial !== sequence) return;
      const list: ShutoffItem[] = [];
      this.now = Date.now();
      if (data) {
        for (const d of data.devices) {
          if (d.sleepTimerId && d.sleepRemainingMs && d.sleepRemainingMs > 0) {
            const item: ShutoffItem = { id: d.id, name: d.name, timerId: d.sleepTimerId,
              until: this.now + d.sleepRemainingMs };
            list.push(item);
          }
        }
      }
      this.rows = list.sort((a: ShutoffItem, b: ShutoffItem) => a.until - b.until);
      if (list.length) this.nextPoll = Math.min(this.nextPoll, list[0].until);
    } catch {
      if (sequence === this.serial) this.rows = [];
    }
  }

  private remaining(item: ShutoffItem): string {
    if (!this.connected) return '等待重连';
    const seconds = Math.ceil((item.until - this.now) / 1000);
    if (seconds <= 0) return '正在核对';
    return `${Math.floor(seconds / 60)}:${(seconds % 60).toString().padStart(2, '0')} 后关闭`;
  }

  private async cancelOne(item: ShutoffItem): Promise<void> {
    if (!this.connected || this.pending.length > 0 || item.until <= Date.now()) return;
    this.pending = item.timerId;
    const request: CancelShutoff = { deviceId: item.id, seconds: 0, expectedTimerId: item.timerId };
    try {
      const result = await gateway.request<Object>('sleep.set', request);
      if (this.mountedHere) {
        promptAction.showToast({ message: result.ok ? `已取消${item.name}倒计时` :
          (result.message ?? '未能取消，请核对当前设置') });
      }
    } catch {
      if (this.mountedHere) promptAction.showToast({ message: '未收到网关确认，请核对当前设置' });
    } finally {
      this.pending = '';
      this.reload();
    }
  }

  build() {
    Column() {
      if (this.rows.length > 0) {
        Column({ space: 12 }) {
          Text(`定时关闭 · ${this.rows.length} 台`).fontSize(16).fontWeight(FontWeight.Bold).fontColor('#182E49')
          ForEach(this.rows, (item: ShutoffItem) => {
            Row({ space: 8 }) {
              Column({ space: 4 }) {
                Text(item.name).fontSize(14).fontColor('#182E49').maxLines(1)
                  .textOverflow({ overflow: TextOverflow.Ellipsis })
                Text(this.remaining(item)).fontSize(13).fontColor('#087C72')
              }.alignItems(HorizontalAlign.Start).layoutWeight(1)
              Button(this.pending === item.timerId ? '取消中' : '取消').fontSize(12).height(30)
                .backgroundColor('#FFF0EB').fontColor('#B43820')
                .enabled(this.connected && this.pending === '' && this.now < item.until)
                .onClick(() => this.cancelOne(item))
            }.width('100%')
          }, (item: ShutoffItem) => `${item.timerId}:${item.name}:${item.until}`)
        }.alignItems(HorizontalAlign.Start).padding(16).width('100%').backgroundColor('#FFFFFF').borderRadius(18)
      }
    }.width('100%').visibility(this.rows.length > 0 ? Visibility.Visible : Visibility.None)
  }
}
