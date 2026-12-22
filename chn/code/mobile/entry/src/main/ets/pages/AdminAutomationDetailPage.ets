/**
 * 管理员：自动化详情 / 编辑。
 * 展示触发方式、动作、启用状态和普通用户 ACL，允许直接修改后保存。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { AutomationRecord, CapabilityDescriptor, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

interface EditAction {
  deviceId: string;
  capability: string;
  value: boolean | number | string;
}

interface TriggerDraft {
  kind: string;
  at?: string;
}

interface AutomationPayload {
  id: string;
  name: string;
  trigger: TriggerDraft;
  conditions: Object[];
  actions: EditAction[];
  enabled: boolean;
  cooldownMs: number;
}

@Entry
@Component
struct AdminAutomationDetailPage {
  @State automationId: string = '';
  @State name: string = '';
  @State triggerMode: string = 'time';
  @State triggerTime: string = '22:00';
  @State automationEnabled: boolean = true;
  @State cooldownMs: number = 30000;
  @State conditions: Object[] = [];
  @State actions: EditAction[] = [];
  @State devices: DeviceRecord[] = [];
  @State states: Record<string, StateMap> = {};
  @State selectedDeviceId: string = '';
  @State selectedCapability: string = '';
  @State draftValue: string = '';
  @State aclVisible: boolean = true;
  @State aclRunnable: boolean = false;
  @State loaded: boolean = false;
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.automationId = AppStorage.get<string>('selectedAutomationId') ?? '';
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      const data: DeviceListResult | undefined = await gateway.loadDevices();
      if (data) {
        this.devices = data.devices;
        this.states = data.states;
        if (this.selectedDeviceId.length === 0 && data.devices.length > 0) {
          this.selectedDeviceId = data.devices[0].id;
          const caps: CapabilityDescriptor[] = this.controlCapabilities(data.devices[0]);
          this.selectedCapability = caps.length > 0 ? caps[0].kind : '';
        }
      }

      if (this.automationId.length === 0) return;
      const list: AutomationRecord[] = await gateway.listAutomations();
      const record: AutomationRecord | undefined = list.find(
        (a: AutomationRecord): boolean => a.id === this.automationId);
      if (!record) {
        promptAction.showToast({ message: '自动化不存在或已被删除' });
        return;
      }

      this.name = record.name;
      const trig: Record<string, Object> = record.trigger as Record<string, Object>;
      const kind: string = typeof trig['kind'] === 'string' ? trig['kind'] as string : 'time';
      this.triggerMode = kind === 'manual' ? 'manual' : 'time';
      this.triggerTime = typeof trig['at'] === 'string' ? trig['at'] as string : '22:00';
      this.automationEnabled = record.enabled;
      this.cooldownMs = record.cooldownMs ?? 30000;
      this.conditions = record.conditions ?? [];
      this.aclVisible = record.acl ? record.acl.visibleToMembers : true;
      this.aclRunnable = record.acl ? record.acl.runnableByMembers : false;

      const nextActions: EditAction[] = [];
      for (const item of record.actions ?? []) {
        const obj: Record<string, Object> = item as Record<string, Object>;
        nextActions.push({
          deviceId: obj['deviceId'] as string,
          capability: obj['capability'] as string,
          value: obj['value'] as boolean | number | string,
        });
      }
      this.actions = nextActions;
      if (nextActions.length > 0) {
        this.selectedDeviceId = nextActions[0].deviceId;
        this.selectedCapability = nextActions[0].capability;
      }
      this.loaded = true;
    } catch (e) {
      // 断线时保留已有内容
    }
  }

  private selectedDevice(): DeviceRecord | undefined {
    return this.devices.find((d: DeviceRecord): boolean => d.id === this.selectedDeviceId);
  }

  private controlCapabilities(d: DeviceRecord | undefined): CapabilityDescriptor[] {
    if (!d) return [];
    return d.capabilities.filter((c: CapabilityDescriptor): boolean => c.writable && c.role !== 'setting');
  }

  private chooseDevice(id: string): void {
    this.selectedDeviceId = id;
    const caps: CapabilityDescriptor[] = this.controlCapabilities(this.selectedDevice());
    this.selectedCapability = caps.length > 0 ? caps[0].kind : '';
    this.draftValue = '';
  }

  private deviceName(id: string): string {
    const d: DeviceRecord | undefined = this.devices.find((item: DeviceRecord): boolean => item.id === id);
    return d ? d.name : id;
  }

  private capabilityLabel(deviceId: string, kind: string): string {
    const d: DeviceRecord | undefined = this.devices.find((item: DeviceRecord): boolean => item.id === deviceId);
    const cap: CapabilityDescriptor | undefined = d
      ? d.capabilities.find((c: CapabilityDescriptor): boolean => c.kind === kind)
      : undefined;
    return cap ? (cap.label ?? cap.kind) : kind;
  }

  private actionText(a: EditAction): string {
    return `${this.deviceName(a.deviceId)} · ${this.capabilityLabel(a.deviceId, a.capability)} = ${a.value}`;
  }

  private appendAction(): void {
    if (this.selectedDeviceId.length === 0 || this.selectedCapability.length === 0) {
      promptAction.showToast({ message: '请选择设备和能力' });
      return;
    }
    const cap: CapabilityDescriptor | undefined = this.controlCapabilities(this.selectedDevice())
      .find((c: CapabilityDescriptor): boolean => c.kind === this.selectedCapability);
    if (!cap) return;
    let value: boolean | number | string = this.draftValue;
    if (cap.valueType === 'boolean') {
      value = this.draftValue === 'true' || this.draftValue === 'on' || this.draftValue === '1';
    } else if (cap.valueType === 'number') {
      const n: number = Number(this.draftValue);
      if (Number.isNaN(n)) {
        promptAction.showToast({ message: '请输入数字' });
        return;
      }
      value = n;
    }
    this.actions = this.actions.concat([{
      deviceId: this.selectedDeviceId,
      capability: this.selectedCapability,
      value: value,
    }]);
    this.draftValue = '';
  }

  private removeAction(index: number): void {
    const next: EditAction[] = this.actions.slice();
    next.splice(index, 1);
    this.actions = next;
  }

  async save(): Promise<void> {
    if (this.name.trim().length === 0) {
      promptAction.showToast({ message: '请输入自动化名称' });
      return;
    }
    if (this.actions.length === 0) {
      promptAction.showToast({ message: '至少保留一个动作' });
      return;
    }
    if (this.busy) return;
    this.busy = true;
    try {
      const trigger: TriggerDraft = this.triggerMode === 'time'
        ? { kind: 'time', at: this.triggerTime.trim() }
        : { kind: 'manual' };
      const payload: AutomationPayload = {
        id: this.automationId,
        name: this.name.trim(),
        trigger: trigger,
        conditions: this.conditions,
        actions: this.actions,
        enabled: this.automationEnabled,
        cooldownMs: this.cooldownMs,
      };
      const id: string | undefined = await gateway.saveAutomation(payload);
      if (!id) {
        promptAction.showToast({ message: '保存失败' });
        return;
      }
      await gateway.setAutomationAcl(id, this.aclVisible, this.aclRunnable);
      promptAction.showToast({ message: '自动化已更新' });
      router.back();
    } finally {
      this.busy = false;
    }
  }

  async runNow(): Promise<void> {
    const ok: boolean = await gateway.runAutomation(this.automationId);
    promptAction.showToast({ message: ok ? '已执行' : '执行失败' });
  }

  async remove(): Promise<void> {
    const ok: boolean = await gateway.removeAutomation(this.automationId);
    if (ok) {
      promptAction.showToast({ message: '自动化已删除' });
      router.back();
    } else {
      promptAction.showToast({ message: '删除失败' });
    }
  }

  @Builder
  deviceChip(d: DeviceRecord) {
    Text(d.name)
      .fontSize(12)
      .fontColor(this.selectedDeviceId === d.id ? '#FFFFFF' : ACCENT)
      .backgroundColor(this.selectedDeviceId === d.id ? ACCENT : '#EEF3FF')
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .borderRadius(12)
      .onClick(() => this.chooseDevice(d.id))
  }

  @Builder
  capabilityChip(cap: CapabilityDescriptor) {
    Text(cap.label ?? cap.kind)
      .fontSize(12)
      .fontColor(this.selectedCapability === cap.kind ? '#FFFFFF' : ACCENT)
      .backgroundColor(this.selectedCapability === cap.kind ? ACCENT : '#EEF3FF')
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .borderRadius(12)
      .onClick(() => (this.selectedCapability = cap.kind))
  }

  @Builder
  actionRow(a: EditAction, index: number) {
    Row({ space: 8 }) {
      Text(this.actionText(a)).fontSize(12).fontColor('#4B5565').layoutWeight(1)
      Text('移除').fontSize(12).fontColor('#B42318')
        .padding({ left: 8, right: 8, top: 4, bottom: 4 })
        .backgroundColor('#FEE4E2').borderRadius(8)
        .onClick(() => this.removeAction(index))
    }
    .width('100%')
    .padding({ top: 6, bottom: 6 })
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Button('←').fontSize(16).width(38).height(38).padding(0)
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => router.back())
        Column({ space: 1 }) {
          Text('自动化详情').fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text('修改触发、动作与普通用户权限').fontSize(10).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('立即执行').fontSize(12).height(34).padding({ left: 12, right: 12 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => this.runNow())
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 8 }) {
            TextInput({ text: this.name, placeholder: '自动化名称' })
              .width('100%').height(44)
              .onChange((v: string) => (this.name = v))
            Row() {
              Text('启用').fontSize(13).fontColor('#5A6476').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.automationEnabled })
                .onChange((on: boolean) => (this.automationEnabled = on))
            }
            .width('100%')
            Text(`触发：${this.triggerMode === 'time' ? `每天 ${this.triggerTime}` : '手动执行'}`)
              .fontSize(11).fontColor('#8A94A6').width('100%')
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Text('触发方式').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
            Row({ space: 8 }) {
              Button('定时执行').fontSize(12).height(32)
                .backgroundColor(this.triggerMode === 'time' ? ACCENT : '#E8EEFC')
                .fontColor(this.triggerMode === 'time' ? '#FFFFFF' : ACCENT)
                .onClick(() => (this.triggerMode = 'time'))
              Button('手动执行').fontSize(12).height(32)
                .backgroundColor(this.triggerMode === 'manual' ? ACCENT : '#E8EEFC')
                .fontColor(this.triggerMode === 'manual' ? '#FFFFFF' : ACCENT)
                .onClick(() => (this.triggerMode = 'manual'))
            }
            .width('100%')
            if (this.triggerMode === 'time') {
              Row({ space: 8 }) {
                Text('每天').fontSize(13).fontColor('#5A6476')
                TextInput({ text: this.triggerTime, placeholder: 'HH:mm' })
                  .layoutWeight(1)
                  .onChange((v: string) => (this.triggerTime = v))
                Text('执行').fontSize(13).fontColor('#5A6476')
              }
              .width('100%')
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Text('动作列表').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
            ForEach(this.actions, (a: EditAction, index: number) => {
              this.actionRow(a, index)
            }, (a: EditAction, index: number) => `${index}:${a.deviceId}:${a.capability}:${a.value}`)
            if (this.actions.length === 0) {
              Text('还没有动作，请在下方添加').fontSize(11).fontColor('#8A94A6').width('100%')
            }
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Text('添加动作').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
            Text('设备').fontSize(11).fontColor('#8A94A6').width('100%')
            Scroll() {
              Row({ space: 6 }) {
                ForEach(this.devices, (d: DeviceRecord) => {
                  this.deviceChip(d)
                }, (d: DeviceRecord) => d.id)
              }
            }
            .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')

            Text('能力').fontSize(11).fontColor('#8A94A6').width('100%')
            Scroll() {
              Row({ space: 6 }) {
                ForEach(this.controlCapabilities(this.selectedDevice()), (cap: CapabilityDescriptor) => {
                  this.capabilityChip(cap)
                }, (cap: CapabilityDescriptor) => cap.kind)
              }
            }
            .scrollable(ScrollDirection.Horizontal).scrollBar(BarState.Off).width('100%')

            Row({ space: 8 }) {
              TextInput({ text: this.draftValue, placeholder: '值，例如 true / 30 / cool' })
                .layoutWeight(1).height(42)
                .onChange((v: string) => (this.draftValue = v))
              Button('添加').fontSize(12).height(42).padding({ left: 16, right: 16 }).backgroundColor(ACCENT)
                .onClick(() => this.appendAction())
            }
            .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Text('普通用户权限').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
            Row() {
              Text('普通用户可见').fontSize(13).fontColor('#5A6476').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.aclVisible })
                .onChange((on: boolean) => (this.aclVisible = on))
            }
            .width('100%')
            Row() {
              Text('普通用户可运行').fontSize(13).fontColor('#5A6476').layoutWeight(1)
              Toggle({ type: ToggleType.Switch, isOn: this.aclRunnable })
                .onChange((on: boolean) => (this.aclRunnable = on))
            }
            .width('100%')
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Row({ space: 8 }) {
            Button(this.busy ? '保存中…' : '保存修改')
              .layoutWeight(1).height(44).backgroundColor(ACCENT)
              .enabled(!this.busy)
              .onClick(() => this.save())
            Button('删除').layoutWeight(1).height(44).backgroundColor('#FEE4E2').fontColor('#B42318')
              .onClick(() => this.remove())
          }
          .width('100%')
          .padding({ bottom: 24 })
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 24 })
      }
      .layoutWeight(1).width('100%').scrollBar(BarState.Off)
    }
    .width('100%').height('100%').backgroundColor(BG)
  }
}
