/**
 * mobile/.../pages/AccessPage.ets
 * 智能门禁：门状态、远程开门（二次确认）、开锁记录（FR-4.1 ~ FR-4.4）。
 */

import { gateway } from '../net/GatewayClient';
import { AccessLog, AccessLogsParams, AccessOpenParams, AccessOpenReply, CapabilityDescriptor, DeviceIdParams, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';
import { promptAction, router } from '@kit.ArkUI';

const ACCENT: string = '#4C7DF0';

@Entry
@Component
struct AccessPage {
  @State locks: DeviceRecord[] = [];
  @State lock: DeviceRecord | null = null;
  @State state: StateMap = {};
  @State pin: string = '';
  @State logs: AccessLog[] = [];
  @State busy: boolean = false;
  @StorageProp('gatewayConnected') connected: boolean = false;
  private selectedLockId: string = '';
  private refreshing: boolean = false;
  private pollTimer: number = -1;
  private accessEventHandler: (event: string, data: Object) => void =
    (event: string, data: Object): void => {
      this.refresh();
    };

  aboutToAppear(): void {
    const params = router.getParams() as DeviceIdParams | undefined;
    this.selectedLockId = params?.deviceId ?? '';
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
      this.locks = data.devices.filter((d) => d.category === 'lock');
      if (this.selectedLockId === '') this.selectedLockId = this.locks[0]?.id ?? '';
      this.lock = this.locks.find((device: DeviceRecord): boolean => device.id === this.selectedLockId) ?? null;
      this.state = this.lock ? data.states[this.lock.id] ?? {} : {};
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
    if (!this.connected || !this.lock?.online) return false;
    const cap: CapabilityDescriptor | undefined = this.lock.capabilities.find(
      (c: CapabilityDescriptor): boolean => c.kind === 'lock');
    return cap !== undefined && cap.writable && cap.allowed !== false;
  }

  private async changeLock(open: boolean): Promise<void> {
    if (!this.lock || !this.canOpen() || this.busy) return;
    this.busy = true;
    const id = this.lock.id;
    const action = open ? '开锁' : '上锁';
    const openParams: AccessOpenParams = { deviceId: id, confirm: this.pin };
    const lockParams: DeviceIdParams = { deviceId: id };
    this.pin = '';
    try {
      const res = open
        ? await gateway.request<AccessOpenReply>('access.open', openParams)
        : await gateway.request<AccessOpenReply>('access.lock', lockParams);
      if (!res.ok || res.data?.ok === false) {
        promptAction.showToast({ message: res.message ?? res.data?.message ?? action + '失败' });
        return;
      }
      const confirmed = await this.confirmLockState(id, open ? 'unlocked' : 'locked');
      promptAction.showToast({ message: confirmed ? '已确认' + action : '已收到回执，锁态尚未确认' });
    } catch (e) {
      promptAction.showToast({ message: '网关通信异常，' + action + '结果尚未确认' });
    } finally {
      this.busy = false;
      setTimeout(() => this.refresh(), 300);
    }
  }

  private async confirmLockState(id: string, expected: string): Promise<boolean> {
    for (let i = 0; i < 5; i += 1) {
      if (i > 0) await new Promise<void>(resolve => { setTimeout(resolve, 200); });
      const data = await gateway.loadDevices();
      const device = data?.devices.find((item: DeviceRecord) => item.id === id);
      const state = data?.states[id];
      if (device?.online && state && state.lock_state === expected) {
        if (this.lock?.id === id) this.state = state;
        return true;
      }
    }
    return false;
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('智能门禁').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(this.lock?.name ?? (this.selectedLockId ? '所选门禁不可用' : '未配置门禁'))
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      if (!this.connected) {
        Text('网关连接已断开，正在尝试恢复')
          .fontSize(12).fontColor('#B42318').width('100%').textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 }).backgroundColor('#FEE4E2')
      }

      Scroll() {
        Column({ space: 12 }) {
          if (this.locks.length > 1 || (this.locks.length === 1 && !this.lock)) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.locks, (device: DeviceRecord) => {
                  Text(device.name)
                    .fontSize(12)
                    .padding({ left: 12, right: 12, top: 8, bottom: 8 })
                    .borderRadius(14)
                    .backgroundColor(this.lock?.id === device.id ? ACCENT : '#EEF3FF')
                    .fontColor(this.lock?.id === device.id ? '#FFFFFF' : ACCENT)
                    .onClick(() => {
                      if (this.busy || this.lock?.id === device.id) return;
                      this.selectedLockId = device.id;
                      this.lock = device;
                      this.state = {};
                      this.pin = '';
                      this.refresh();
                    })
                }, (device: DeviceRecord): string => device.id)
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          Row({ space: 14 }) {
            Text(this.state.lock_state === 'unlocked' ? '🔓' : '🔒')
              .fontSize(28)
              .width(56).height(56).textAlign(TextAlign.Center)
              .backgroundColor('#EEF3FF').borderRadius(16)
            Column({ space: 5 }) {
              Text(!this.connected || !this.lock?.online || this.state.door_state === undefined ? '门状态未知'
                : (this.state.door_state === 'closed' ? '门已关闭' : '门未关闭'))
                .fontSize(22).fontWeight(FontWeight.Bold)
                .fontColor(this.state.door_state === 'open' ? '#D14343' : '#1F2937')
              Row({ space: 8 }) {
                Text(!this.connected || !this.lock?.online || this.state.lock_state === undefined ? '锁状态未知'
                  : (this.state.lock_state === 'unlocked' ? '门锁已打开' : '门锁已上锁'))
                  .fontSize(11)
                  .fontColor(this.state.lock_state === 'unlocked' ? '#B45309' : '#1D9A6C')
                  .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                  .backgroundColor(this.state.lock_state === 'unlocked' ? '#FFF4E5' : '#EAF7F1')
                  .borderRadius(10)
                Text(this.connected && this.lock?.online ? '设备在线' : '设备离线')
                  .fontSize(11).fontColor(this.connected && this.lock?.online ? '#1D9A6C' : '#9AA3B2')
              }
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
          }
          .width('100%')
          .padding(18)
          .backgroundColor(Color.White)
          .borderRadius(16)

          // 二次确认（FR-4.1）：必须输入 PIN 才能下发
          if (this.canOpen()) {
            Column({ space: 12 }) {
              Column({ space: 2 }) {
                Text('远程开门').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                Text('请输入 4–8 位开门口令进行二次确认').fontSize(11).fontColor('#7B8494')
              }
              .alignItems(HorizontalAlign.Start)
              .width('100%')
              TextInput({ text: this.pin, placeholder: '请输入 4–8 位开门口令' })
                .width('100%').height(44)
                .type(InputType.Number)
                .maxLength(8)
                .onChange((v: string) => (this.pin = v))
              Button(this.busy ? '下发中…' : '确认开门')
                .width('100%')
                .height(44)
                .enabled(!this.busy && this.pin.length >= 4)
                .backgroundColor('#D14343')
                .onClick(() => this.changeLock(true))
              Button('上锁')
                .width('100%').height(42).enabled(!this.busy)
                .backgroundColor('#EEF3FF').fontColor(ACCENT)
                .onClick(() => this.changeLock(false))
            }
            .width('100%')
            .padding(16)
            .backgroundColor(Color.White)
            .borderRadius(16)
          } else {
            Text(!this.connected ? '网关连接已断开' : this.lock && !this.lock.online ? '门禁离线' : '当前账号没有远程门禁控制权限')
              .fontSize(12).fontColor('#B42318')
              .width('100%').padding(16).backgroundColor(Color.White).borderRadius(16)
          }

          Text('开锁记录').fontSize(14).fontWeight(FontWeight.Bold).fontColor('#1F2937').width('100%')
            .margin({ top: 4 })

          if (this.logs.length === 0) {
            Text('暂无开锁记录').fontSize(12).fontColor('#8A94A6')
              .width('100%').textAlign(TextAlign.Center).padding({ top: 18, bottom: 18 })
              .backgroundColor(Color.White).borderRadius(14)
          }
          ForEach(this.logs, (l: AccessLog) => {
            Row({ space: 10 }) {
              Text(l.result === 'success' ? '✓' : '!')
                .fontSize(12).fontWeight(FontWeight.Bold)
                .width(28).height(28).textAlign(TextAlign.Center)
                .fontColor(l.result === 'success' ? '#1D9A6C' : '#B42318')
                .backgroundColor(l.result === 'success' ? '#EAF7F1' : '#FEE4E2')
                .borderRadius(9)
              Column({ space: 2 }) {
                Text(l.note ?? l.method).fontSize(13).fontColor('#1F2937')
                Text(new Date(l.at).toLocaleString()).fontSize(10).fontColor('#9AA3B2')
              }.alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Text(l.result === 'success' ? '成功' : '失败')
                .fontSize(11)
                .fontColor(l.result === 'success' ? '#1D9A6C' : '#B42318')
            }
            .width('100%')
            .padding(12)
            .backgroundColor(Color.White)
            .borderRadius(12)
          }, (l: AccessLog) => `${l.id}:${l.result}`)
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F4F6FB')
  }
}
