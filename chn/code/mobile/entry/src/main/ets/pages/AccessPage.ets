/**
 * mobile/.../pages/AccessPage.ets
 * 智能门禁：门状态、远程开门（二次确认）、开锁记录（FR-4.1 ~ FR-4.4）。
 */

import { gateway } from '../net/GatewayClient';
import { AccessLog, AccessLogsParams, AccessOpenParams, AccessOpenReply, CapabilityDescriptor, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';
import { promptAction } from '@kit.ArkUI';

@Entry
@Component
struct AccessPage {
  @State lock: DeviceRecord | null = null;
  @State state: StateMap = {};
  @State pin: string = '';
  @State logs: AccessLog[] = [];
  @State busy: boolean = false;
  @State confirmShow: boolean = false;
  private refreshing: boolean = false;
  private pollTimer: number = -1;
  private accessEventHandler: (event: string, data: Object) => void =
    (event: string, data: Object): void => {
      this.refresh();
    };

  aboutToAppear(): void {
    gateway.addEventListener(this.accessEventHandler);
    this.refresh();
    // 自动上锁/门磁变化既走网关事件，也保留 2 秒轮询兜底。
    this.pollTimer = setInterval(() => this.refresh(), 2000);
  }

  aboutToDisappear(): void {
    gateway.removeEventListener(this.accessEventHandler);
    if (this.pollTimer >= 0) {
      clearInterval(this.pollTimer);
      this.pollTimer = -1;
    }
  }

  onPageShow(): void {
    this.refresh();
  }

  async refresh(): Promise<void> {
    if (this.refreshing) return;
    this.refreshing = true;
    try {
      const data = (await gateway.loadDevices()) as DeviceListResult;
      if (!data) return;
      const locks = data.devices.filter((d) => d.category === 'lock');
      if (locks.length > 0) {
        this.lock = locks[0];
        this.state = data.states[locks[0].id] ?? {};
      } else {
        this.lock = null;
        this.state = {};
      }
      const logParams: AccessLogsParams = { limit: 10 };
      const res = await gateway.request<Record<string, Object>>('access.logs', logParams);
      if (res.ok && res.data) this.logs = res.data['logs'] as AccessLog[];
    } catch (e) {
      // 断线时保留旧状态，轮询会继续重试
    } finally {
      this.refreshing = false;
    }
  }

  private canOpen(): boolean {
    if (!this.lock?.online) return false;
    const cap: CapabilityDescriptor | undefined = this.lock.capabilities.find(
      (c: CapabilityDescriptor): boolean => c.kind === 'lock');
    return cap !== undefined && cap.allowed !== false;
  }

  private async doOpen(): Promise<void> {
    if (!this.lock || !this.canOpen() || this.busy) return;
    this.busy = true;
    const id = this.lock.id;
    const openParams: AccessOpenParams = { deviceId: id, confirm: this.pin };
    this.pin = '';
    try {
      const res = await gateway.request<AccessOpenReply>('access.open', openParams);
      if (!res.ok || res.data?.ok === false) {
        promptAction.showToast({ message: res.message ?? res.data?.message ?? '开锁失败' });
        return;
      }
      const confirmed = await this.confirmUnlocked(id);
      promptAction.showToast({ message: confirmed ? '已确认开锁' : '已收到回执，锁态尚未确认' });
    } catch (e) {
      promptAction.showToast({ message: '连接中断，开锁结果尚未确认' });
    } finally {
      this.busy = false;
      setTimeout(() => this.refresh(), 300);
    }
  }

  private async confirmUnlocked(id: string): Promise<boolean> {
    for (let i = 0; i < 5; i += 1) {
      if (i > 0) await new Promise<void>(resolve => { setTimeout(resolve, 200); });
      const data = await gateway.loadDevices();
      const device = data?.devices.find((item: DeviceRecord) => item.id === id);
      const state = data?.states[id];
      if (device?.online && state?.lock_state === 'unlocked') {
        if (this.lock?.id === id) this.state = state;
        return true;
      }
    }
    return false;
  }

  build() {
    Column({ space: 14 }) {
      Text('智能门禁').fontSize(22).fontWeight(FontWeight.Bold).width('92%').margin({ top: 16 })

      Column({ space: 8 }) {
        Text(this.lock?.name ?? '未配置门禁').fontSize(14).fontColor('#666')
        Text(!this.lock?.online || this.state.door_state === undefined ? '门状态未知'
          : (this.state.door_state === 'closed' ? '门已关闭' : '门未关闭'))
          .fontSize(26).fontWeight(FontWeight.Bold)
          .fontColor(this.state.door_state === 'open' ? '#E57373' : '#4CAF50')
        Text(!this.lock?.online || this.state.lock_state === undefined ? '锁状态未知'
          : (this.state.lock_state === 'unlocked' ? '锁：已开' : '锁：已上锁')).fontSize(12).fontColor('#888')
      }
      .width('92%')
      .padding(18)
      .backgroundColor(Color.White)
      .borderRadius(14)

      // 二次确认（FR-4.1）：必须输入 PIN 才能下发
      if (this.canOpen()) {
        Column({ space: 10 }) {
          Text('远程开门需要二次确认').fontSize(12).fontColor('#888')
          TextInput({ text: this.pin, placeholder: '请输入 4–8 位开门口令' })
            .type(InputType.Number)
            .maxLength(8)
            .onChange((v: string) => (this.pin = v))
          Button(this.busy ? '下发中…' : '确认开门')
            .width('100%')
            .height(44)
            .enabled(!this.busy && this.pin.length >= 4)
            .backgroundColor('#E57373')
            .onClick(() => this.doOpen())
        }
        .width('92%')
        .padding(16)
        .backgroundColor(Color.White)
        .borderRadius(14)
      } else {
        Text(this.lock && !this.lock.online ? '门禁离线' : '当前账号没有可用的远程开门权限')
          .fontSize(12).fontColor('#B42318')
          .width('92%').padding(16).backgroundColor(Color.White).borderRadius(14)
      }

      Text('开锁记录').fontSize(15).fontWeight(FontWeight.Medium).width('92%')

      List({ space: 6 }) {
        ForEach(this.logs, (l: AccessLog) => {
          ListItem() {
            Row() {
              Column({ space: 2 }) {
                Text(l.note ?? l.method).fontSize(13)
                Text(new Date(l.at).toLocaleString()).fontSize(10).fontColor('#999')
              }.alignItems(HorizontalAlign.Start)
              Blank()
              Text(l.result === 'success' ? '成功' : '失败')
                .fontSize(12)
                .fontColor(l.result === 'success' ? '#4CAF50' : '#E57373')
            }
            .padding(12)
            .backgroundColor(Color.White)
            .borderRadius(10)
          }
        })
      }
      .layoutWeight(1)
      .width('92%')
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}
