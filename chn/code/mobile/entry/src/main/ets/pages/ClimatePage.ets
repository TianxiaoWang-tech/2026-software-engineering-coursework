/**
 * mobile/.../pages/ClimatePage.ets
 * 温湿度控制中心：温湿度展示 + 多品牌空调控制（FR-3.1 ~ FR-3.5）。
 *
 * 关键交互：品牌能力子集不同 → 不支持的模式/风速置灰而非隐藏（FR-3.3），
 *          让用户知道"这台空调没有这个功能"，而不是以为 App 坏了。
 */

import { ClimatePreset } from './ClimatePreset';
import { SleepTimer } from './SleepTimer';
import { gateway } from '../net/GatewayClient';
import { AcCapabilityProfile, BRAND_LABEL, CapabilityDescriptor, DeviceIdParams, DeviceRecord, EnvironmentReading, StateMap } from '../model/Types';
import { promptAction } from '@kit.ArkUI';

const MODE_LABEL: Map<string, string> = new Map<string, string>([
  ['cool', '制冷'], ['heat', '制热'], ['dry', '除湿'], ['fan', '送风'], ['auto', '自动'],
]);
const FAN_LABEL: Map<string, string> = new Map<string, string>([
  ['auto', '自动'], ['low', '低'], ['medium_low', '中低'], ['medium', '中'],
  ['medium_high', '中高'], ['high', '高'],
]);

@Entry
@Component
struct ClimatePage {
  @State devices: DeviceRecord[] = [];
  @State environment: Record<string, EnvironmentReading> = {};
  @State states: Record<string, StateMap> = {};
  @State profiles: Record<string, AcCapabilityProfile> = {};
  @State selected: string = '';
  @State loadingFailed: boolean = false;
  @State pending: boolean = false;
  @StorageProp('gatewayConnected') connected: boolean = false;
  private refreshing: boolean = false;
  private pollTimer: number = -1;

  aboutToAppear(): void {
    this.refresh();
    this.pollTimer = setInterval(() => this.refresh(), 1500);
  }

  aboutToDisappear(): void {
    clearInterval(this.pollTimer);
  }

  async refresh(): Promise<void> {
    if (this.refreshing || !this.connected) return;
    this.refreshing = true;
    try {
      const data = await gateway.loadDevices();
      this.loadingFailed = !data;
      if (!data) return;
      this.devices = data.devices;
      this.states = data.states;
      this.environment = data.environment ?? {};
      const acs = this.acs();
      if (!this.selectedDevice()) this.selected = acs[0]?.id ?? '';
      for (const ac of acs) {
        if (!this.profiles[ac.id]) {
          const params: DeviceIdParams = { deviceId: ac.id };
          const res = await gateway.request<AcCapabilityProfile>('climate.profile', params);
          if (res.ok && res.data) this.profiles[ac.id] = res.data;
        }
      }
    } catch {
      this.loadingFailed = true;
    } finally {
      this.refreshing = false;
    }
  }

  private acs(): DeviceRecord[] {
    return this.devices.filter((d) => d.category === 'ac');
  }

  private sensors(): DeviceRecord[] {
    return this.devices.filter((d: DeviceRecord): boolean => d.category === 'sensor'
      && d.capabilities.some((cap: CapabilityDescriptor): boolean => cap.kind === 'temperature')
      && d.capabilities.some((cap: CapabilityDescriptor): boolean => cap.kind === 'humidity'));
  }

  private selectedDevice(): DeviceRecord | undefined {
    return this.devices.find((d: DeviceRecord): boolean => d.id === this.selected);
  }

  private allowed(kind: string): boolean {
    const d: DeviceRecord | undefined = this.selectedDevice();
    if (!d) return false;
    const cap: CapabilityDescriptor | undefined = d.capabilities.find(
      (c: CapabilityDescriptor): boolean => c.kind === kind);
    return cap !== undefined && cap.writable && cap.allowed !== false;
  }

  private hasAnyControl(): boolean {
    return ['switch', 'hvac_mode', 'target_temp', 'fan_speed', 'swing', 'eco_mode', 'sleep_mode']
      .some((kind: string): boolean => this.allowed(kind));
  }

  private async toggleCapability(capability: string): Promise<void> {
    const current: boolean = this.states[this.selected]?.[capability] === true;
    await this.apply(capability, !current);
  }

  private async apply(capability: string, value: boolean | number | string): Promise<void> {
    if (!this.connected || !this.selectedDevice()?.online || this.pending || !this.allowed(capability)) return;
    const id = this.selected;
    this.pending = true;
    try {
      const res = await gateway.control(id, capability, value);
      if (!res.ok) {
        promptAction.showToast({ message: res.message ?? '控制失败' });
        return;
      }
      for (let attempt = 0; attempt < 5; attempt += 1) {
        if (attempt > 0) await new Promise<void>(resolve => { setTimeout(resolve, 200); });
        const data = await gateway.loadDevices();
        if (data?.devices.some((device: DeviceRecord): boolean => device.id === id && device.online)
          && data.states[id]?.[capability] === value) {
          this.devices = data.devices;
          this.states = data.states;
          this.environment = data.environment ?? {};
          return;
        }
      }
      promptAction.showToast({ message: '已收到回执，空调状态尚未确认' });
    } catch {
      promptAction.showToast({ message: '网关通信异常，空调结果尚未确认' });
    } finally {
      this.pending = false;
    }
  }

  @Builder
  modeChip(mode: string, enabled: boolean) {
    Text(MODE_LABEL.get(mode) ?? mode)
      .fontSize(12)
      .fontWeight(this.states[this.selected]?.hvac_mode === mode ? FontWeight.Medium : FontWeight.Normal)
      .padding({ left: 14, right: 14, top: 8, bottom: 8 })
      .borderRadius(14)
      .backgroundColor(enabled && this.states[this.selected]?.hvac_mode === mode ? '#4C7DF0' : '#EEF3FF')
      .fontColor(enabled ? (this.states[this.selected]?.hvac_mode === mode ? '#FFFFFF' : '#4C7DF0') : '#B7BECA')
      .margin({ right: 8, bottom: 8 })
      .onClick(() => {
        if (enabled) this.apply('hvac_mode', mode);
      })
  }

  @Builder
  optionChip(label: string, active: () => boolean, onTap: () => void) {
    Text(label)
      .fontSize(12)
      .padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .borderRadius(14)
      .backgroundColor(active() ? '#4C7DF0' : '#EEF3FF')
      .fontColor(active() ? '#FFFFFF' : '#4C7DF0')
      .margin({ right: 8, bottom: 8 })
      .onClick(onTap)
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('温湿度 / 空调').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.acs().length} 台空调 · ${this.sensors().length} 个温湿度传感器`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      if (!this.connected || this.loadingFailed) {
        Text(!this.connected ? '网关连接已断开，正在尝试恢复' : '设备状态读取失败')
          .fontSize(12).fontColor('#B42318')
          .width('100%').textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 })
          .backgroundColor('#FEE4E2')
      }

      Scroll() {
        Column({ space: 12 }) {
          // 温湿度卡片（FR-3.1）
          if (this.sensors().length > 0) {
            Scroll() {
              Row({ space: 10 }) {
                ForEach(this.sensors(), (s: DeviceRecord) => {
                  Column({ space: 4 }) {
                    Text(s.name).fontSize(11).fontColor('#7B8494')
                      .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
                    if (this.environment[s.id]) {
                      Row({ space: 4 }) {
                        Text(`${this.environment[s.id].temperature}℃`)
                          .fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                        Text(`/ ${this.environment[s.id].humidity}%`)
                          .fontSize(14).fontColor('#4C7DF0')
                      }
                      Text(this.connected && !this.loadingFailed && this.environment[s.id].current
                        ? '当前读数'
                        : '历史 · ' + new Date(this.environment[s.id].at).toLocaleTimeString())
                        .fontSize(10).fontColor('#9AA3B2')
                    } else {
                      Text('数据不可用').fontSize(12).fontColor('#9AA3B2')
                    }
                  }
                  .alignItems(HorizontalAlign.Start)
                  .padding(14)
                  .width(180)
                  .backgroundColor(Color.White)
                  .borderRadius(14)
                }, (s: DeviceRecord): string => s.id + (s.online ? ':online' : ':offline') + (this.environment[s.id]?.at ?? ''))
              }
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          }

          // 空调选择（多品牌并列，FR-3.4）
          if (this.acs().length > 0) {
            Scroll() {
              Row({ space: 8 }) {
                ForEach(this.acs(), (ac: DeviceRecord) => {
                  Row({ space: 6 }) {
                    Text('●')
                      .fontSize(7)
                      .fontColor(this.selected === ac.id ? '#FFFFFF' : (ac.online ? '#1D9A6C' : '#C3C9D4'))
                    Text(`${BRAND_LABEL.get(ac.brand ?? '') ?? ac.brand} · ${ac.name}`)
                      .fontSize(12)
                      .fontColor(this.selected === ac.id ? '#FFFFFF' : '#4C7DF0')
                  }
                  .padding({ left: 12, right: 12, top: 9, bottom: 9 })
                  .borderRadius(14)
                  .backgroundColor(this.selected === ac.id ? '#4C7DF0' : '#EEF3FF')
                  .enabled(!this.pending)
                  .onClick(() => (this.selected = ac.id))
                })
              }
              .padding({ top: 4, bottom: 10 })
            }
            .scrollable(ScrollDirection.Horizontal)
            .scrollBar(BarState.Off)
            .width('100%')
          } else {
            Text('管理员尚未开放空调设备').fontSize(13).fontColor('#8A94A6')
              .width('100%').textAlign(TextAlign.Center).margin({ top: 30 })
          }

          if (this.selected !== '' && !this.hasAnyControl()) {
            Text('权限不足：管理员未授予该空调的控制权限')
              .fontSize(12).fontColor('#B42318').width('100%')
              .padding(12).backgroundColor('#FEE4E2').borderRadius(12)
          }

          if (this.selected !== '') {
            if (!this.connected || !this.selectedDevice()?.online) {
              Text('空调当前不可用')
                .fontSize(12).fontColor('#B45309')
                .width('100%').padding(10).backgroundColor('#FFF4E5').borderRadius(10)
            }
            Column({ space: 12 }) {
              Row() {
                Column({ space: 4 }) {
                  Text(this.devices.find((d) => d.id === this.selected)?.name ?? '')
                    .fontSize(16).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                  Row({ space: 6 }) {
                    Text(this.selectedDevice()?.online ? '在线' : '离线')
                      .fontSize(10)
                      .fontColor(this.selectedDevice()?.online ? '#1D9A6C' : '#9AA3B2')
                    if (this.states[this.selected]?.temperature !== undefined) {
                      Text(`当前室温 ${this.states[this.selected]?.temperature}℃`)
                        .fontSize(10).fontColor('#7B8494')
                    }
                  }
                }
                .alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                if (this.allowed('switch')) {
                  Toggle({ type: ToggleType.Switch, isOn: this.states[this.selected]?.switch === true })
                    .enabled(this.connected && this.selectedDevice()?.online === true)
                    .onChange((on: boolean) => this.apply('switch', on))
                } else {
                  Text('开关未开放').fontSize(10).fontColor('#B42318')
                    .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                    .backgroundColor('#FEE4E2').borderRadius(8)
                }
              }
              .width('100%')

              if (gateway.role !== 'guest' && this.allowed('switch') && this.states[this.selected]?.switch === true) {
                SleepTimer({ deviceId: this.selected, timerId: this.selectedDevice()?.sleepTimerId ?? '', remainingMs: this.selectedDevice()?.sleepRemainingMs ?? 0 })
              }
              if (this.allowed('hvac_mode')) {
                Column({ space: 2 }) {
                  Text('模式').fontSize(12).fontColor('#7B8494').width('100%')
                  Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                    ForEach(this.profiles[this.selected]?.modes ?? [], (m: string) => {
                      this.modeChip(m, true)
                    })
                    ForEach(this.profiles[this.selected]?.modes ? [] : ['cool'], (m: string) => {
                      this.modeChip(m, false)
                    })
                  }
                  .width('100%')
                }
                .width('100%')
              } else {
                Text('权限不足：模式控制未开放').fontSize(11).fontColor('#B42318')
              }

              if (this.allowed('target_temp')) {
                Column({ space: 8 }) {
                  Row() {
                    Text('目标温度').fontSize(12).fontColor('#7B8494').layoutWeight(1)
                    Text(`范围 ${this.profiles[this.selected]?.minTemp ?? 16}–${this.profiles[this.selected]?.maxTemp ?? 30}℃`)
                      .fontSize(10).fontColor('#9AA3B2')
                  }
                  .width('100%')
                  Row({ space: 14 }) {
                    Button('−')
                      .width(42).height(42).fontSize(20)
                      .backgroundColor('#EEF3FF').fontColor('#4C7DF0')
                      .onClick(() => {
                        const cur = (this.states[this.selected]?.target_temp as number) ?? 26;
                        const minTemp = this.profiles[this.selected]?.minTemp ?? 16;
                        this.apply('target_temp', Math.max(minTemp, cur - 1));
                      })
                    Text(`${this.states[this.selected]?.target_temp ?? '--'}℃`)
                      .fontSize(32).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                    Button('+')
                      .width(42).height(42).fontSize(20)
                      .backgroundColor('#EEF3FF').fontColor('#4C7DF0')
                      .onClick(() => {
                        const cur = (this.states[this.selected]?.target_temp as number) ?? 26;
                        const maxTemp = this.profiles[this.selected]?.maxTemp ?? 30;
                        this.apply('target_temp', Math.min(maxTemp, cur + 1));
                      })
                    Blank()
                    Text(this.states[this.selected]?.switch ? '运行中' : '已关机')
                      .fontSize(11)
                      .fontColor(this.states[this.selected]?.switch ? '#1D9A6C' : '#9AA3B2')
                      .padding({ left: 9, right: 9, top: 5, bottom: 5 })
                      .backgroundColor(this.states[this.selected]?.switch ? '#EAF7F1' : '#F1F3F7')
                      .borderRadius(10)
                  }
                  .width('100%')
                }
                .width('100%')
              } else {
                Text('权限不足：温度控制未开放').fontSize(11).fontColor('#B42318')
              }

              // 风速 + 摆风
              if (this.allowed('fan_speed')) {
                Column({ space: 2 }) {
                  Text('风速 / 摆风').fontSize(12).fontColor('#7B8494').width('100%')
                  Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                    ForEach(this.profiles[this.selected]?.fanSpeeds ?? [], (f: string) => {
                      this.optionChip(FAN_LABEL.get(f) ?? f,
                        () => this.states[this.selected]?.fan_speed === f,
                        () => { this.apply('fan_speed', f); })
                    })
                    if (this.profiles[this.selected]?.swing === true && this.allowed('swing')) {
                      this.optionChip('摆风', () => this.states[this.selected]?.swing === true,
                        () => { this.apply('swing', !(this.states[this.selected]?.swing === true)); })
                    }
                  }
                  .width('100%')
                }
                .width('100%')
              }

              if (this.allowed('eco_mode') || this.allowed('sleep_mode')) {
                Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                  if (this.allowed('eco_mode')) {
                    this.optionChip('节能模式', () => this.states[this.selected]?.eco_mode === true,
                      () => { this.toggleCapability('eco_mode'); })
                  }
                  if (this.allowed('sleep_mode')) {
                    this.optionChip('睡眠模式', () => this.states[this.selected]?.sleep_mode === true,
                      () => { this.toggleCapability('sleep_mode'); })
                  }
                }
                .width('100%')
              }
            }
            .enabled(!this.pending && this.connected && this.selectedDevice()?.online === true)
            .padding(16)
            .width('100%')
            .backgroundColor(Color.White)
            .borderRadius(16)

            if (gateway.role !== 'guest' && (this.allowed('hvac_mode') || this.allowed('target_temp') ||
              this.allowed('fan_speed') || this.allowed('swing'))) {
              ClimatePreset({
                deviceId: this.selected,
                available: this.connected && !this.loadingFailed && this.selectedDevice()?.online === true &&
                  this.states[this.selected]?.switch === true,
                pending: $pending
              })
            }
          }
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
