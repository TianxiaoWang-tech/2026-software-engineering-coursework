import { gateway } from '../net/GatewayClient';
import { promptAction } from '@kit.ArkUI';

interface SleepRequest {
  deviceId: string;
  seconds: number;
  expectedTimerId?: string;
}

interface SleepResult {
  deviceId: string;
  remainingMs: number;
  timerId?: string;
}

@Component
export struct SleepTimer {
  @Prop @Watch('reset') deviceId: string;
  @Prop @Watch('sync') remainingMs: number = 0;
  @Prop @Watch('sync') timerId: string = '';
  @State left: number = 0;
  @State minutes: string = '';
  @State choosing: boolean = false;
  @State busy: boolean = false;
  @StorageProp('gatewayConnected') connected: boolean = false;
  private timer: number = -1;
  private deadline: number = 0;
  private activeId: string = '';
  private isMounted: boolean = false;

  aboutToAppear(): void {
    this.isMounted = true;
    this.sync();
  }

  aboutToDisappear(): void {
    this.isMounted = false;
    clearInterval(this.timer);
    this.timer = -1;
  }

  reset(): void {
    this.choosing = false;
    this.minutes = '';
    this.sync();
  }

  sync(): void {
    this.activeId = this.timerId;
    this.start(this.remainingMs);
  }

  private start(ms: number): void {
    clearInterval(this.timer);
    this.timer = -1;
    this.left = Math.ceil(ms / 1000);
    this.deadline = Date.now() + ms;
    if (ms > 0) {
      this.timer = setInterval(() => {
        this.left = Math.max(0, Math.ceil((this.deadline - Date.now()) / 1000));
        if (this.left === 0) {
          clearInterval(this.timer);
          this.timer = -1;
        }
      }, 1000);
    }
  }

  private label(): string {
    if (this.left === 0) return '倒计时关闭';
    return `${Math.floor(this.left / 60)}:${(this.left % 60).toString().padStart(2, '0')} 后关闭`;
  }

  private validMinutes(): boolean {
    return /^[0-9]{1,3}$/.test(this.minutes) && Number(this.minutes) >= 1 && Number(this.minutes) <= 180;
  }

  private async change(seconds: number): Promise<void> {
    if (this.busy || !this.connected) return;
    if (!seconds && !this.activeId) {
      promptAction.showToast({ message: '请刷新设备后再取消' });
      return;
    }
    this.busy = true;
    const params: SleepRequest = { deviceId: this.deviceId, seconds: seconds };
    if ((seconds === 0 || this.left > 0) && this.activeId) params.expectedTimerId = this.activeId;
    try {
      const response = await gateway.request<SleepResult>('sleep.set', params);
      if (!this.isMounted || params.deviceId !== this.deviceId) return;
      if (response.ok && response.data) {
        this.activeId = response.data.timerId ?? '';
        this.start(response.data.remainingMs);
        this.choosing = false;
        this.minutes = '';
        promptAction.showToast({ message: seconds ? '倒计时已开始，退出页面后继续' : '已取消倒计时' });
      } else {
        promptAction.showToast({ message: response.message ?? '未能设置倒计时' });
      }
    } catch {
      promptAction.showToast({ message: '未收到网关确认，请刷新核对' });
    } finally {
      this.busy = false;
    }
  }

  @Builder
  option(label: string, seconds: number) {
    Button(label).fontSize(11).height(31).layoutWeight(1).padding(0)
      .fontColor('#2455AC').backgroundColor('#EAF1FF')
      .onClick(() => this.change(seconds))
  }

  build() {
    Column({ space: 8 }) {
      Row({space: 12}) {
        Text(this.label()).fontSize(13).fontColor(this.left > 0 ? '#087C72' : '#405570')
          .fontWeight(FontWeight.Medium).layoutWeight(1)
        if (this.left > 0) {
          Button('取消').height(29).fontSize(12).backgroundColor('#FFF0EB').fontColor('#B43820')
            .onClick(() => this.change(0))
        }
        Button(this.choosing ? '收起' : (this.left > 0 ? '修改' : '设置'))
          .height(29).fontSize(12).backgroundColor('#EDF3FF').fontColor('#2455AC')
          .onClick(() => { this.choosing = !this.choosing; })
      }.width('100%')
      if (this.choosing) {
        Row({ space: 5 }) {
          this.option('10 秒', 10)
          this.option('15 分钟', 900)
          this.option('30 分钟', 1800)
          this.option('1 小时', 3600)
        }.width('100%')
        Row({ space: 6 }) {
          TextInput({ text: this.minutes, placeholder: '自定义 1–180' })
            .type(InputType.Number).fontSize(13).height(35).layoutWeight(1)
            .onChange((v: string) => { this.minutes = v; })
          Text('分钟').fontSize(12).fontColor('#526B85')
          Button('确定').fontSize(12).height(33).backgroundColor('#3468DF')
            .enabled(this.validMinutes())
            .onClick(() => { if (this.validMinutes()) this.change(Number(this.minutes) * 60); })
        }.width('100%')
        if (this.minutes.length > 0 && !this.validMinutes()) {
          Text('请输入 1 至 180 的整数').fontSize(11).fontColor('#B43820').width('100%')
        }
        Text('手动关闭、设备离线或网关重启后取消').fontSize(11).fontColor('#65748A').width('100%')
      }
    }.width('100%').enabled(this.connected && !this.busy)
  }
}
