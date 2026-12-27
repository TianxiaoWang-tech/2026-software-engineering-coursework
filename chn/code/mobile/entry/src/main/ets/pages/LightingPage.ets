/**
 * mobile/.../pages/LightingPage.ets
 * 照明中心：开关、亮度、色温（FR-2.1 ~ FR-2.3）。
 * 拖拽节流：滑动过程只更新本地值，松手才下发终值（FR-2.2）。
 */

import { LampGroup } from './LampGroup';
import { SleepTimer } from './SleepTimer';
import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceRecord, DeviceListResult, StateMap } from '../model/Types';
import { promptAction } from '@kit.ArkUI';

const ACCENT: string = '#4C7DF0';

interface MotionSettings {
  enabled: boolean;
}

@Entry
@Component
struct LightingPage {
  @State groupMode: boolean = false;
  @State groupBusy: boolean = false;
  @State lights: DeviceRecord[] = [];
  @State states: Record<string, StateMap> = {};
  @State dragging: Record<string, number> = {};
  @State pendingSwitch: string = '';
  @State motionSettings: MotionSettings | null = null;
  @State savingMotion: boolean = false;
  @StorageProp('gatewayConnected') connected: boolean = false;
  private unsubscribe: (() => void) | null = null;

  aboutToAppear(): void {
    this.unsubscribe = gateway.subscribe((event: string) => {
      if (event === 'state.batch' || event === 'state.snapshot' || event === 'state.changed' ||
        event === 'device.availability' || event === 'gateway.reconnected') {
        this.refresh();
      }
      if (event === 'gateway.reconnected') this.loadMotionSettings();
    });
    this.refresh();
    this.loadMotionSettings();
  }

  aboutToDisappear(): void {
    this.unsubscribe?.();
    this.unsubscribe = null;
  }

  async refresh(): Promise<void> {
    try {
      const data: DeviceListResult | undefined = await gateway.loadDevices();
      if (!data) return;
      this.lights = data.devices.filter((d) => d.category === 'light');
      this.states = data.states;
    } catch (e) {
      // 重连后重新读取状态。
    }
  }

  private async loadMotionSettings(): Promise<void> {
    try {
      const response = await gateway.request<MotionSettings>('lighting.motion.get');
      if (response.ok && response.data) this.motionSettings = response.data;
    } catch {
      this.motionSettings = null;
    }
  }

  private async toggleMotion(): Promise<void> {
    if (!this.motionSettings || !this.connected || this.savingMotion) return;
    this.savingMotion = true;
    try {
      const settings: MotionSettings = { enabled: !this.motionSettings.enabled };
      const response = await gateway.request<MotionSettings>('lighting.motion.set', settings);
      if (response.ok && response.data) this.motionSettings = response.data;
      else promptAction.showToast({ message: response.message ?? '联动配置更新失败' });
    } catch {
      promptAction.showToast({ message: '网关通信异常，联动配置尚未确认' });
    } finally {
      this.savingMotion = false;
    }
  }

  private allowed(d: DeviceRecord, kind: string): boolean {
    const cap: CapabilityDescriptor | undefined = d.capabilities.find(
      (c: CapabilityDescriptor): boolean => c.kind === kind);
    return cap !== undefined && cap.allowed !== false;
  }

  private capOf(d: DeviceRecord, kind: string): CapabilityDescriptor | undefined {
    return d.capabilities.find((c: CapabilityDescriptor): boolean => c.kind === kind);
  }

  private hasAnyControl(d: DeviceRecord): boolean {
    return ['switch', 'brightness', 'color_temp', 'effect', 'night_mode']
      .some((kind: string): boolean => this.allowed(d, kind));
  }

  private async commitColorTemp(id: string, value: number): Promise<void> {
    const res = await gateway.control(id, 'color_temp', Math.round(value));
    if (!res.ok) promptAction.showToast({ message: res.message ?? '色温调节失败' });
    setTimeout(() => this.refresh(), 200);
  }

  private async setEffect(id: string, value: string): Promise<void> {
    const res = await gateway.control(id, 'effect', value);
    if (!res.ok) promptAction.showToast({ message: res.message ?? '模式切换失败' });
    setTimeout(() => this.refresh(), 200);
  }

  private async toggleNight(id: string): Promise<void> {
    const next: boolean = !(this.states[id]?.night_mode === true);
    const res = await gateway.control(id, 'night_mode', next);
    if (!res.ok) promptAction.showToast({ message: res.message ?? '夜灯切换失败' });
    setTimeout(() => this.refresh(), 200);
  }

  private async toggle(id: string): Promise<void> {
    if (this.pendingSwitch || !this.connected) return;
    this.pendingSwitch = id;
    const next = this.states[id]?.switch !== true;
    try {
      const res = await gateway.control(id, 'switch', next);
      if (!res.ok) {
        promptAction.showToast({ message: res.message ?? '控制失败' });
        return;
      }
      await this.refresh();
      if (this.states[id]?.switch !== next) {
        promptAction.showToast({ message: '已收到回执，等待灯具状态上报' });
      }
    } catch (e) {
      promptAction.showToast({ message: '控制结果未确认，请查看恢复后的灯具状态' });
    } finally {
      this.pendingSwitch = '';
    }
  }

  private async commitBrightness(id: string, value: number): Promise<void> {
    const res = await gateway.control(id, 'brightness', Math.round(value));
    if (!res.ok) promptAction.showToast({ message: res.message ?? '调节失败' });
    setTimeout(() => this.refresh(), 200);
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('照明中心').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.lights.length} 盏灯 · ${this.lights.filter((d: DeviceRecord): boolean => d.online).length} 盏在线`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (gateway.role !== 'guest' && (this.lights.length > 0 || this.groupMode)) {
          Button(this.groupMode ? '返回单灯' : '批量控制')
            .fontSize(13).height(34).backgroundColor('#E6EEFF').fontColor(ACCENT)
            .enabled(!this.groupBusy && !this.pendingSwitch)
            .onClick(() => {
              this.groupMode = !this.groupMode;
              this.dragging = {};
              this.refresh();
            })
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      if (!this.connected) {
        Text('网关连接已断开，正在尝试恢复')
          .fontSize(12).fontColor('#B42318').width('100%').textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 }).backgroundColor('#FEE4E2')
      }

      if (this.groupMode && gateway.role !== 'guest') {
        Column() {
          LampGroup({ lights: this.lights, states: this.states, busy: $groupBusy })
        }.layoutWeight(1).width('100%')
      } else {
        this.singleLights()
      }
    }
    .width('100%')
    .height('100%')
    .backgroundColor('#F4F6FB')
  }

  @Builder
  singleLights() {
      Scroll() {
        Column({ space: 12 }) {
          if (this.motionSettings && this.connected) {
            Row() {
              Column({ space: 2 }) {
                Text('人体感应联动').fontSize(14).fontWeight(FontWeight.Medium).fontColor('#1F2937')
                Text(this.motionSettings.enabled ? '已启用 · 有人且光线暗时自动亮灯' : '已停用')
                  .fontSize(11).fontColor('#7B8494')
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              if (gateway.isAdmin) {
                Button(this.savingMotion ? '保存中…' : this.motionSettings.enabled ? '停用' : '启用')
                  .fontSize(12).height(32).padding({ left: 12, right: 12 })
                  .backgroundColor(this.motionSettings.enabled ? '#FEE4E2' : '#EEF3FF')
                  .fontColor(this.motionSettings.enabled ? '#B42318' : ACCENT)
                  .enabled(!this.savingMotion)
                  .onClick(() => this.toggleMotion())
              }
            }
            .width('100%')
            .padding(14)
            .backgroundColor(Color.White)
            .borderRadius(14)
          }

          if (this.lights.length > 0 && !this.lights.some((d: DeviceRecord): boolean => this.hasAnyControl(d))) {
            Text('权限不足：管理员未授予这些灯的控制权限')
              .fontSize(12).fontColor('#B42318').width('100%')
              .padding(12).backgroundColor('#FEE4E2').borderRadius(12)
          }

          if (this.lights.length === 0) {
            Text('管理员尚未开放灯具')
              .fontSize(13).fontColor('#8A94A6').width('100%')
              .textAlign(TextAlign.Center).margin({ top: 40 })
          }

          ForEach(this.lights, (d: DeviceRecord) => {
            Column({ space: 10 }) {
              Row() {
                Column({ space: 3 }) {
                  Row({ space: 6 }) {
                    Text('●').fontSize(8).fontColor(this.connected && d.online ? '#1D9A6C' : '#C3C9D4')
                    Text(d.name).fontSize(16).fontWeight(FontWeight.Bold).fontColor('#1F2937')
                  }
                  Text(`${d.areaId ?? '未分配'} · ${this.connected && d.online ? '在线' : '离线'}${this.connected && d.online && this.states[d.id]?.switch !== undefined
                    ? (this.states[d.id]?.switch === true ? ' · 已开启' : ' · 已关闭') : ''}`)
                    .fontSize(11).fontColor('#7B8494')
                }.alignItems(HorizontalAlign.Start)
                .layoutWeight(1)
                if (this.allowed(d, 'switch')) {
                  Button(this.pendingSwitch === d.id ? '执行中…' : this.states[d.id]?.switch === true ? '关灯' : '开灯')
                    .fontSize(12).height(34).padding({ left: 14, right: 14 })
                    .backgroundColor(this.states[d.id]?.switch === true ? '#EEF3FF' : ACCENT)
                    .fontColor(this.states[d.id]?.switch === true ? ACCENT : '#FFFFFF')
                    .enabled(this.connected && d.online && !this.pendingSwitch && this.states[d.id]?.switch !== undefined)
                    .onClick(() => this.toggle(d.id))
                } else {
                  Text('开关未开放').fontSize(10).fontColor('#B42318')
                    .padding({ left: 8, right: 8, top: 4, bottom: 4 })
                    .backgroundColor('#FEE4E2').borderRadius(8)
                }
              }.width('100%')

              if (gateway.role !== 'guest' && d.online && this.allowed(d, 'switch') && this.states[d.id]?.switch === true) {
                SleepTimer({ deviceId: d.id, timerId: d.sleepTimerId ?? '', remainingMs: d.sleepRemainingMs ?? 0 })
              }
              if (this.allowed(d, 'brightness')) {
                Row({ space: 8 }) {
                  Text('亮度').fontSize(12).fontColor('#7B8494').width(32)
                  Slider({
                    value: (this.dragging[d.id] ?? (this.states[d.id]?.brightness as number) ?? 100),
                    min: 1,
                    max: 100,
                    step: 1,
                  })
                    .layoutWeight(1)
                    .enabled(this.connected && d.online)
                    .onChange((v: number, mode: SliderChangeMode) => {
                      const next: Record<string, number> = {};
                      for (const key of Object.keys(this.dragging)) next[key] = this.dragging[key];
                      next[d.id] = v;
                      this.dragging = next;
                      if (mode === SliderChangeMode.End) {
                        this.commitBrightness(d.id, v);
                      }
                    })
                  Text(`${Math.round(this.dragging[d.id] ?? (this.states[d.id]?.brightness as number) ?? 100)}%`)
                    .fontSize(12).width(40).textAlign(TextAlign.End).fontColor('#1F2937')
                }.width('100%')
              } else {
                Text('权限不足：亮度控制未开放').fontSize(11).fontColor('#B42318')
              }

              if (this.allowed(d, 'color_temp')) {
                Row({ space: 8 }) {
                  Text('色温').fontSize(12).fontColor('#7B8494').width(32)
                  Slider({
                    value: (this.states[d.id]?.color_temp as number) ?? 4000,
                    min: 2700,
                    max: 6500,
                    step: 100,
                  })
                    .layoutWeight(1)
                    .enabled(this.connected && d.online)
                    .onChange((v: number, mode: SliderChangeMode) => {
                      if (mode === SliderChangeMode.End) this.commitColorTemp(d.id, v);
                    })
                  Text(`${Math.round((this.states[d.id]?.color_temp as number) ?? 4000)}K`)
                    .fontSize(11).width(52).textAlign(TextAlign.End).fontColor('#1F2937')
                }.width('100%')
              }

              if (this.allowed(d, 'effect')) {
                Column({ space: 2 }) {
                  Text('模式').fontSize(12).fontColor('#7B8494').width('100%')
                  Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
                    ForEach(this.capOf(d, 'effect')?.enumValues ?? [], (v: string) => {
                      Text(v)
                        .fontSize(11)
                        .padding({ left: 10, right: 10, top: 5, bottom: 5 })
                        .borderRadius(10)
                        .backgroundColor(this.states[d.id]?.effect === v ? ACCENT : '#EEF3FF')
                        .fontColor(this.states[d.id]?.effect === v ? '#FFFFFF' : ACCENT)
                        .margin({ right: 6, bottom: 6 })
                        .enabled(this.connected && d.online)
                        .onClick(() => this.setEffect(d.id, v))
                    }, (v: string) => v)
                  }.width('100%')
                }.width('100%')
              }

              if (this.allowed(d, 'night_mode')) {
                Row() {
                  Text('夜灯模式').fontSize(12).fontColor('#7B8494').layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.states[d.id]?.night_mode === true })
                    .enabled(this.connected && d.online)
                    .onChange(() => this.toggleNight(d.id))
                }.width('100%')
              }
            }
            .width('100%')
            .padding(16)
            .backgroundColor(Color.White)
            .borderRadius(16)
          }, (d: DeviceRecord) => `${d.id}:${d.sleepTimerId ?? ''}:${d.sleepDueAt ?? 0}:${this.allowed(d, 'switch')}:${this.allowed(d, 'brightness')}:${d.online ? 1 : 0}:${this.states[d.id]?.switch === true ? 1 : 0}:${this.states[d.id]?.brightness ?? ''}:${this.states[d.id]?.effect ?? ''}`)
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
  }
}
