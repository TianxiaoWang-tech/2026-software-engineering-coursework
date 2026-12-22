/**
 * mobile/.../pages/ClimatePage.ets
 * 温湿度控制中心：温湿度展示 + 多品牌空调控制（FR-3.1 ~ FR-3.5）。
 *
 * 关键交互：品牌能力子集不同 → 不支持的模式/风速置灰而非隐藏（FR-3.3），
 *          让用户知道"这台空调没有这个功能"，而不是以为 App 坏了。
 */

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
          promptAction.showToast({ message: '已确认空调状态' });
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
      .padding({ left: 12, right: 12, top: 6, bottom: 6 })
      .borderRadius(14)
      .backgroundColor(enabled && this.states[this.selected]?.hvac_mode === mode ? '#4FC3F7' : '#ECEFF1')
      .fontColor(enabled ? '#263238' : '#B0BEC5')
      .onClick(() => {
        if (enabled) this.apply('hvac_mode', mode);
      })
  }

  build() {
    Column({ space: 12 }) {
      Text('温湿度 / 空调').fontSize(22).fontWeight(FontWeight.Bold).width('92%').margin({ top: 16 })
      if (!this.connected || this.loadingFailed) {
        Text(!this.connected ? '网关连接已断开' : '设备状态读取失败')
          .fontSize(12).fontColor('#B42318').width('92%')
      }

      // 温湿度卡片（FR-3.1）
      Row({ space: 10 }) {
        ForEach(this.sensors(), (s: DeviceRecord) => {
          Column({ space: 2 }) {
            Text(s.name).fontSize(11).fontColor('#888')
            if (this.environment[s.id]) {
              Text(`${this.environment[s.id].temperature}℃ / ${this.environment[s.id].humidity}%`)
                .fontSize(15).fontWeight(FontWeight.Medium)
              Text(this.connected && !this.loadingFailed && this.environment[s.id].current
                ? '当前读数'
                : '历史读数 · ' + new Date(this.environment[s.id].at).toLocaleTimeString())
                .fontSize(11).fontColor('#666')
            } else {
              Text('数据不可用').fontSize(12).fontColor('#666')
            }
          }
          .padding(10).layoutWeight(1).backgroundColor(Color.White).borderRadius(10)
        }, (s: DeviceRecord): string => s.id + (s.online ? ':online' : ':offline'))
      }.width('92%')

      // 空调选择（多品牌并列，FR-3.4）
      Scroll() {
        Row({ space: 8 }) {
          ForEach(this.acs(), (ac: DeviceRecord) => {
            Text(`${BRAND_LABEL.get(ac.brand ?? '') ?? ac.brand} · ${ac.name}`)
              .fontSize(12)
              .padding({ left: 12, right: 12, top: 8, bottom: 8 })
              .borderRadius(16)
              .backgroundColor(this.selected === ac.id ? '#263238' : '#ECEFF1')
              .fontColor(this.selected === ac.id ? Color.White : '#455A64')
              .onClick(() => (this.selected = ac.id))
          })
        }
      }.scrollable(ScrollDirection.Horizontal).width('92%')

      if (this.selected !== '' && !this.hasAnyControl()) {
        Text('权限不足：管理员未授予该空调的控制权限')
          .fontSize(12).fontColor('#B42318').width('92%')
          .padding(12).backgroundColor('#FEE4E2').borderRadius(10)
      }

      if (this.selected !== '') {
        if (this.pending || !this.connected || !this.selectedDevice()?.online) {
          Text(this.pending ? '执行中…' : '空调当前不可用').fontSize(12).width('92%')
        }
        Column({ space: 14 }) {
          Row() {
            Text(this.devices.find((d) => d.id === this.selected)?.name ?? '')
              .fontSize(15).fontWeight(FontWeight.Medium)
            Blank()
            if (this.allowed('switch')) {
              Toggle({ type: ToggleType.Switch, isOn: this.states[this.selected]?.switch === true })
                .enabled(this.connected && this.selectedDevice()?.online === true && !this.pending)
                .onChange((on: boolean) => this.apply('switch', on))
            } else {
              Text('权限不足：开关未开放').fontSize(11).fontColor('#B42318')
            }
          }.width('100%')

          if (this.allowed('hvac_mode')) {
            // 模式：按品牌能力子集置灰
            Row({ space: 8 }) {
              ForEach(this.profiles[this.selected]?.modes ?? [], (m: string) => {
                this.modeChip(m, true)
              })
              ForEach(this.profiles[this.selected]?.modes ? [] : ['cool'], (m: string) => {
                this.modeChip(m, false)
              })
            }.width('100%')
          } else {
            Text('权限不足：模式控制未开放').fontSize(11).fontColor('#B42318')
          }

          if (this.allowed('target_temp')) {
            // 温度步进
            Row({ space: 12 }) {
              Button('−').width(44).height(36).onClick(() => {
                const cur = (this.states[this.selected]?.target_temp as number) ?? 26;
                const minTemp = this.profiles[this.selected]?.minTemp ?? 16;
                this.apply('target_temp', Math.max(minTemp, cur - 1));
              })
              Text(`${this.states[this.selected]?.target_temp ?? '--'}℃`).fontSize(26).fontWeight(FontWeight.Bold)
              Button('+').width(44).height(36).onClick(() => {
                const cur = (this.states[this.selected]?.target_temp as number) ?? 26;
                const maxTemp = this.profiles[this.selected]?.maxTemp ?? 30;
                this.apply('target_temp', Math.min(maxTemp, cur + 1));
              })
              Blank()
              Text(`范围 ${this.profiles[this.selected]?.minTemp ?? 16}–${this.profiles[this.selected]?.maxTemp ?? 30}℃`)
                .fontSize(11).fontColor('#999')
            }.width('100%')
          } else {
            Text('权限不足：温度控制未开放').fontSize(11).fontColor('#B42318')
          }

          // 风速
          if (this.allowed('fan_speed')) {
            Row({ space: 8 }) {
              Text('风速').fontSize(12).fontColor('#666')
              ForEach(this.profiles[this.selected]?.fanSpeeds ?? [], (f: string) => {
                Text(FAN_LABEL.get(f) ?? f)
                  .fontSize(12)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .borderRadius(12)
                  .backgroundColor(this.states[this.selected]?.fan_speed === f ? '#4FC3F7' : '#ECEFF1')
                  .onClick(() => this.apply('fan_speed', f))
              })
              if (this.profiles[this.selected]?.swing === true && this.allowed('swing')) {
                Text('摆风')
                  .fontSize(12)
                  .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                  .borderRadius(12)
                  .backgroundColor(this.states[this.selected]?.swing === true ? '#4FC3F7' : '#ECEFF1')
                  .onClick(() => this.apply('swing', !(this.states[this.selected]?.swing === true)))
              }
            }.width('100%')
          }

          Row({ space: 8 }) {
            if (this.allowed('eco_mode')) {
              Text('节能模式')
                .fontSize(12)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(12)
                .backgroundColor(this.states[this.selected]?.eco_mode === true ? '#4FC3F7' : '#ECEFF1')
                .onClick(() => this.toggleCapability('eco_mode'))
            }
            if (this.allowed('sleep_mode')) {
              Text('睡眠模式')
                .fontSize(12)
                .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                .borderRadius(12)
                .backgroundColor(this.states[this.selected]?.sleep_mode === true ? '#4FC3F7' : '#ECEFF1')
                .onClick(() => this.toggleCapability('sleep_mode'))
            }
          }.width('100%')
        }
        .enabled(this.connected && this.selectedDevice()?.online === true && !this.pending)
        .padding(16)
        .width('92%')
        .backgroundColor(Color.White)
        .borderRadius(14)
      }

      Blank()
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F5F6F8')
  }
}
