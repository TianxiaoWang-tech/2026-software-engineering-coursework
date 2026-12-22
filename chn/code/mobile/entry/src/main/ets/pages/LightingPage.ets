/**
 * mobile/.../pages/LightingPage.ets
 * 照明中心：开关、亮度、色温（FR-2.1 ~ FR-2.3）。
 * 拖拽节流：滑动过程只更新本地值，松手才下发终值（FR-2.2）。
 */

import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceRecord, DeviceListResult, StateMap } from '../model/Types';
import { promptAction } from '@kit.ArkUI';

interface MotionSettings {
  enabled: boolean;
}

@Entry
@Component
struct LightingPage {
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
      if (event === 'state.changed' || event === 'device.availability' || event === 'gateway.reconnected') {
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
    Column({ space: 12 }) {
      Text('照明中心').fontSize(22).fontWeight(FontWeight.Bold).width('92%').margin({ top: 16 })
      if (!this.connected) {
        Text('网关连接已断开').fontSize(12).fontColor('#B42318').width('92%')
      }
      if (this.motionSettings && this.connected) {
        Row() {
          Text(this.motionSettings.enabled ? '人体感应联动已启用' : '人体感应联动已停用').fontSize(13)
          Blank()
          if (gateway.isAdmin) {
            Button(this.savingMotion ? '保存中…' : this.motionSettings.enabled ? '停用' : '启用')
              .enabled(!this.savingMotion).onClick(() => this.toggleMotion())
          }
        }.width('92%')
      }

      if (this.lights.length > 0 && !this.lights.some((d: DeviceRecord): boolean => this.hasAnyControl(d))) {
        Text('权限不足：管理员未授予这些灯的控制权限')
          .fontSize(12).fontColor('#B42318').width('92%')
          .padding(12).backgroundColor('#FEE4E2').borderRadius(10)
      }

      List({ space: 12 }) {
        ForEach(this.lights, (d: DeviceRecord) => {
          ListItem() {
            Column({ space: 10 }) {
              Row() {
                Column({ space: 2 }) {
                  Text(d.name).fontSize(16).fontWeight(FontWeight.Medium)
                  Text(`${d.areaId ?? '未分配'} · ${this.connected && d.online ? '在线' : '离线'}`)
                    .fontSize(11).fontColor(this.connected && d.online ? '#4CAF50' : '#999')
                  if (this.connected && d.online && this.states[d.id]?.switch !== undefined) {
                    Text(this.states[d.id]?.switch === true ? '已开启' : '已关闭').fontSize(12)
                  }
                }.alignItems(HorizontalAlign.Start)
                Blank()
                if (this.allowed(d, 'switch')) {
                  Button(this.pendingSwitch === d.id ? '执行中…' : this.states[d.id]?.switch === true ? '关灯' : '开灯')
                    .enabled(this.connected && d.online && !this.pendingSwitch && this.states[d.id]?.switch !== undefined)
                    .onClick(() => this.toggle(d.id))
                } else {
                  Text('权限不足：开关未开放').fontSize(11).fontColor('#B42318')
                }
              }.width('100%')

              if (this.allowed(d, 'brightness')) {
                Row({ space: 8 }) {
                  Text('亮度').fontSize(12).fontColor('#666').width(32)
                  Slider({
                    value: (this.dragging[d.id] ?? (this.states[d.id]?.brightness as number) ?? 100),
                    min: 1,
                    max: 100,
                    step: 1,
                  })
                    .layoutWeight(1)
                    .enabled(this.connected && d.online)
                    .onChange((v: number, mode: SliderChangeMode) => {
                      this.dragging[d.id] = v;
                      // 松手（End）才下发终值，拖动过程不刷屏（FR-2.2）
                      if (mode === SliderChangeMode.End) {
                        this.commitBrightness(d.id, v);
                      }
                    })
                  Text(`${Math.round(this.dragging[d.id] ?? (this.states[d.id]?.brightness as number) ?? 100)}%`)
                    .fontSize(12).width(40).textAlign(TextAlign.End)
                }.width('100%')
              } else {
                Text('权限不足：亮度控制未开放').fontSize(11).fontColor('#B42318')
              }

              if (this.allowed(d, 'color_temp')) {
                Row({ space: 8 }) {
                  Text('色温').fontSize(12).fontColor('#666').width(32)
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
                    .fontSize(11).width(52).textAlign(TextAlign.End)
                }.width('100%')
              }

              if (this.allowed(d, 'effect')) {
                Row({ space: 6 }) {
                  Text('模式').fontSize(12).fontColor('#666').width(32)
                  ForEach(this.capOf(d, 'effect')?.enumValues ?? [], (v: string) => {
                    Text(v)
                      .fontSize(11)
                      .padding({ left: 9, right: 9, top: 4, bottom: 4 })
                      .borderRadius(10)
                      .backgroundColor(this.states[d.id]?.effect === v ? '#4C7DF0' : '#E8EEFC')
                      .fontColor(this.states[d.id]?.effect === v ? '#FFFFFF' : '#4C7DF0')
                      .enabled(this.connected && d.online)
                      .onClick(() => this.setEffect(d.id, v))
                  }, (v: string) => v)
                }.width('100%')
              }

              if (this.allowed(d, 'night_mode')) {
                Row() {
                  Text('夜灯模式').fontSize(12).fontColor('#666').layoutWeight(1)
                  Toggle({ type: ToggleType.Switch, isOn: this.states[d.id]?.night_mode === true })
                    .enabled(this.connected && d.online)
                    .onChange(() => this.toggleNight(d.id))
                }.width('100%')
              }
            }
            .padding(14)
            .backgroundColor(Color.White)
            .borderRadius(12)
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
