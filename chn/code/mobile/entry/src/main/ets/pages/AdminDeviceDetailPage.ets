/**
 * 管理员：设备详情。
 * - 名称/房间编辑
 * - 动态信息（设备声明什么就显示什么）
 * - 动态设置（role=setting，设备声明什么就显示什么）
 * - 普通用户可见性 / 可控制能力
 * - 删除设备
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceAcl, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

@Entry
@Component
struct AdminDeviceDetailPage {
  @State deviceId: string = '';
  @State device: DeviceRecord = {
    id: '',
    name: '',
    category: '',
    protocol: '',
    driver: '',
    online: false,
    capabilities: [],
  };
  @State stateMap: StateMap = {};
  @State editName: string = '';
  @State aclVisible: boolean = true;
  @State aclControls: string[] = [];
  @State aclLoaded: boolean = false;
  @State showSettings: boolean = false;
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.deviceId = AppStorage.get<string>('selectedDeviceId') ?? '';
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      const data: DeviceListResult | undefined = await gateway.loadDevices();
      if (!data) return;
      const d: DeviceRecord | undefined = data.devices.find((x: DeviceRecord): boolean => x.id === this.deviceId);
      if (!d) return;
      this.device = d;
      this.editName = d.name;
      this.stateMap = data.states[d.id] ?? {};
      const acl: DeviceAcl | undefined = d.acl;
      if (acl) {
        this.aclVisible = acl.visibleToMembers;
        this.aclControls = acl.memberControls.slice();
      } else {
        this.aclVisible = true;
        this.aclControls = this.controlCapabilities().map((c: CapabilityDescriptor): string => c.kind);
      }
      this.aclLoaded = true;
    } catch (e) {
      // 保留旧数据
    }
  }

  private infoCapabilities(): CapabilityDescriptor[] {
    return this.device.capabilities.filter((c: CapabilityDescriptor): boolean =>
      c.role === 'info' || !c.writable);
  }

  private controlCapabilities(): CapabilityDescriptor[] {
    return this.device.capabilities.filter((c: CapabilityDescriptor): boolean =>
      c.writable && c.role !== 'setting');
  }

  private settingCapabilities(): CapabilityDescriptor[] {
    return this.device.capabilities.filter((c: CapabilityDescriptor): boolean =>
      c.role === 'setting');
  }

  private stateValueOf(cap: CapabilityDescriptor): boolean | number | string | undefined {
    return this.stateMap[cap.kind];
  }

  private textValue(cap: CapabilityDescriptor): string {
    const v: boolean | number | string | undefined = this.stateValueOf(cap);
    if (v === undefined || v === null) return '—';
    if (cap.valueType === 'boolean') return v ? '是' : '否';
    if (cap.valueType === 'number') {
      const n: number = Number(v);
      const text: string = n % 1 === 0 ? n.toString() : n.toFixed(1);
      return cap.unit ? `${text} ${cap.unit}` : text;
    }
    return cap.unit ? `${v} ${cap.unit}` : `${v}`;
  }

  private isControlAllowed(kind: string): boolean {
    return this.aclControls.indexOf(kind) >= 0;
  }

  async saveName(): Promise<void> {
    if (this.editName.trim().length === 0) {
      promptAction.showToast({ message: '名称不能为空' });
      return;
    }
    const ok: boolean = await gateway.renameDevice(this.deviceId, this.editName.trim());
    promptAction.showToast({ message: ok ? '名称已保存' : '保存失败' });
    if (ok) this.reload();
  }

  async saveAcl(visible: boolean, controls: string[]): Promise<void> {
    if (!this.aclLoaded) {
      promptAction.showToast({ message: '权限信息加载中，请稍后' });
      return;
    }
    const acl: DeviceAcl | undefined = await gateway.setDeviceAcl(this.deviceId, visible, controls);
    if (acl) {
      this.aclVisible = acl.visibleToMembers;
      this.aclControls = acl.memberControls.slice();
    } else {
      promptAction.showToast({ message: '权限保存失败' });
    }
  }

  async resetAcl(): Promise<void> {
    const acl: DeviceAcl | undefined = await gateway.resetDeviceAcl(this.deviceId);
    if (acl) {
      this.aclVisible = acl.visibleToMembers;
      this.aclControls = acl.memberControls.slice();
      promptAction.showToast({ message: '已恢复默认权限' });
    } else {
      promptAction.showToast({ message: '恢复失败' });
    }
  }

  async toggleControl(kind: string, on: boolean): Promise<void> {
    const next: string[] = this.aclControls.slice();
    const index: number = next.indexOf(kind);
    if (on && index < 0) next.push(kind);
    if (!on && index >= 0) next.splice(index, 1);
    await this.saveAcl(this.aclVisible, next);
  }

  async applySetting(cap: CapabilityDescriptor, value: boolean | number | string): Promise<void> {
    const res = await gateway.control(this.deviceId, cap.kind, value);
    if (!res.ok) {
      promptAction.showToast({ message: res.message ?? '设置失败' });
      return;
    }
    promptAction.showToast({ message: '设置已下发' });
    this.reload();
  }

  async removeDevice(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const ok: boolean = await gateway.removeDevice(this.deviceId);
      if (ok) {
        promptAction.showToast({ message: '设备已删除' });
        router.back();
      } else {
        promptAction.showToast({ message: '删除失败' });
      }
    } finally {
      this.busy = false;
    }
  }

  @Builder
  infoRow(cap: CapabilityDescriptor) {
    Row() {
      Text(cap.label ?? cap.kind).fontSize(14).fontColor('#5A6476').layoutWeight(1)
      Text(this.textValue(cap)).fontSize(14).fontColor('#1F2937')
    }
    .width('100%')
    .padding({ top: 8, bottom: 8 })
  }

  @Builder
  settingRow(cap: CapabilityDescriptor) {
    Column({ space: 8 }) {
      Row() {
        Text(cap.label ?? cap.kind).fontSize(14).fontColor('#1F2937').layoutWeight(1)
        Text(this.textValue(cap)).fontSize(12).fontColor('#8A94A6')
      }
      .width('100%')

      if (cap.valueType === 'boolean') {
        Toggle({ type: ToggleType.Switch, isOn: Boolean(this.stateValueOf(cap)) })
          .onChange((isOn: boolean) => this.applySetting(cap, isOn))
      } else if (cap.valueType === 'enum') {
        Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
          ForEach(cap.enumValues ?? [], (v: string) => {
            Text(v)
              .fontSize(12)
              .fontColor(this.stateValueOf(cap) === v ? '#FFFFFF' : ACCENT)
              .backgroundColor(this.stateValueOf(cap) === v ? ACCENT : '#EEF3FF')
              .padding({ left: 11, right: 11, top: 7, bottom: 7 })
              .borderRadius(11)
              .margin({ right: 8, bottom: 8 })
              .onClick(() => this.applySetting(cap, v))
          }, (v: string) => v)
        }
        .width('100%')
      } else {
        Slider({
          value: Number(this.stateValueOf(cap) ?? cap.min ?? 0),
          min: cap.min ?? 0,
          max: cap.max ?? 100,
          step: cap.step ?? 1,
        })
          .width('100%')
          .trackThickness(5)
          .onChange((value: number, mode: SliderChangeMode) => {
            if (mode === SliderChangeMode.End) this.applySetting(cap, value);
          })
      }
    }
    .width('100%')
    .padding({ top: 10, bottom: 10 })
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  controlAclRow(cap: CapabilityDescriptor) {
    Row() {
      Text(cap.label ?? cap.kind).fontSize(14).fontColor('#1F2937').layoutWeight(1)
      Toggle({ type: ToggleType.Switch, isOn: this.isControlAllowed(cap.kind) })
        .enabled(this.aclLoaded)
        .onChange((isOn: boolean) => this.toggleControl(cap.kind, isOn))
    }
    .width('100%')
    .padding({ top: 5, bottom: 5 })
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Button('←').fontSize(16).width(38).height(38).padding(0)
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => router.back())
        Column({ space: 1 }) {
          Text(this.device.name.length > 0 ? this.device.name : '设备详情')
            .fontSize(18).fontWeight(FontWeight.Bold).fontColor('#1F2937')
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.device.online ? '设备在线' : '设备离线')
            .fontSize(10).fontColor(this.device.online ? '#1D9A6C' : '#9AA3B2')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 8 }) {
            Text('设备名称').fontSize(12).fontColor('#7B8494').width('100%')
            Row({ space: 8 }) {
              TextInput({ text: this.editName, placeholder: '设备名称' })
                .layoutWeight(1).height(42)
                .onChange((v: string) => (this.editName = v))
              Button('保存').fontSize(13).height(42).padding({ left: 16, right: 16 }).backgroundColor(ACCENT)
                .onClick(() => this.saveName())
            }
            .width('100%')
            Text(`${this.device.brand ?? ''} ${this.device.model ?? ''} · ${this.device.protocol}`)
              .fontSize(11).fontColor('#9AA3B2').width('100%')
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column() {
            Text('设备信息').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
              .width('100%').margin({ bottom: 4 })
            ForEach(this.infoCapabilities(), (cap: CapabilityDescriptor) => {
              this.infoRow(cap)
              Divider().color('#EEF1F6')
            }, (cap: CapabilityDescriptor) => cap.kind)
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          if (this.settingCapabilities().length > 0) {
            Column() {
              Row() {
                Text('设备设置').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
                Button(this.showSettings ? '收起' : '展开')
                  .fontSize(12).height(32).backgroundColor('#EEF3FF').fontColor(ACCENT)
                  .onClick(() => (this.showSettings = !this.showSettings))
              }
              .width('100%')
              if (this.showSettings) {
                ForEach(this.settingCapabilities(), (cap: CapabilityDescriptor) => {
                  this.settingRow(cap)
                  Divider().color('#EEF1F6')
                }, (cap: CapabilityDescriptor) => cap.kind)
              }
            }
            .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)
          }

          Column() {
            Row() {
              Text('普通用户可见').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.aclVisible })
                .enabled(this.aclLoaded)
                .onChange((isOn: boolean) => this.saveAcl(isOn, this.aclControls))
            }
            .width('100%')
            Text('关闭后普通用户看不到这台设备').fontSize(11).fontColor('#9AA3B2').width('100%')
              .margin({ top: 4, bottom: 10 })

            if (this.aclVisible) {
              Text('普通用户可控制的能力').fontSize(12).fontColor('#7B8494').width('100%')
                .margin({ bottom: 4 })
              ForEach(this.controlCapabilities(), (cap: CapabilityDescriptor) => {
                this.controlAclRow(cap)
              }, (cap: CapabilityDescriptor) => cap.kind)
            }
            Button('恢复默认权限')
              .width('100%').height(40).margin({ top: 10 })
              .backgroundColor('#EEF3FF').fontColor(ACCENT).fontSize(13)
              .enabled(this.aclLoaded)
              .onClick(() => this.resetAcl())
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Button(this.busy ? '删除中…' : '删除设备')
            .width('100%').height(44).backgroundColor('#FEE4E2').fontColor('#B42318')
            .enabled(!this.busy)
            .onClick(() => this.removeDevice())
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1)
      .width('100%')
      .scrollBar(BarState.Off)
    }
    .width('100%').height('100%').backgroundColor(BG)
  }
}
