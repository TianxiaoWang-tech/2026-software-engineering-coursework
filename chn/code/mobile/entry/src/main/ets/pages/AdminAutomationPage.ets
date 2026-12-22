/**
 * 管理员：自动化。
 * 第一版支持“每天 HH:mm 按顺序执行一组设备动作”，动作可增删。
 */

import { promptAction } from '@kit.ArkUI';
import { router } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import { AutomationRecord, CapabilityDescriptor, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

interface DraftAction {
  deviceId: string;
  capability: string;
  value: boolean | number | string;
}

interface TimeTriggerDraft {
  kind: string;
  at: string;
}

interface AutomationDraft {
  name: string;
  trigger: TimeTriggerDraft;
  conditions: Object[];
  actions: DraftAction[];
  enabled: boolean;
  cooldownMs: number;
}

@Component
export struct AdminAutomationTab {
  @Prop @Watch('onRefreshTokenChanged') refreshToken: number = 0;
  @State automations: AutomationRecord[] = [];
  @State devices: DeviceRecord[] = [];
  @State states: Record<string, StateMap> = {};
  @State showForm: boolean = false;
  @State draftName: string = '';
  @State draftTime: string = '22:00';
  @State triggerMode: string = 'time';
  @State selectedDeviceId: string = '';
  @State selectedCapability: string = '';
  @State draftValue: string = '';
  @State draftActions: DraftAction[] = [];
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.reload();
  }

  onRefreshTokenChanged(): void {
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
        }
      }
      this.automations = await gateway.listAutomations();
    } catch (e) {
      // ignore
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
    const d: DeviceRecord | undefined = this.selectedDevice();
    const caps: CapabilityDescriptor[] = this.controlCapabilities(d);
    this.selectedCapability = caps.length > 0 ? caps[0].kind : '';
    this.draftValue = '';
  }

  private appendAction(): void {
    if (this.selectedDeviceId.length === 0 || this.selectedCapability.length === 0) {
      promptAction.showToast({ message: '请选择设备和能力' });
      return;
    }
    const d: DeviceRecord | undefined = this.selectedDevice();
    const cap: CapabilityDescriptor | undefined = this.controlCapabilities(d)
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
    this.draftActions = this.draftActions.concat([{
      deviceId: this.selectedDeviceId,
      capability: this.selectedCapability,
      value: value,
    }]);
    this.draftValue = '';
  }

  private removeAction(index: number): void {
    const next: DraftAction[] = this.draftActions.slice();
    next.splice(index, 1);
    this.draftActions = next;
  }

  async save(): Promise<void> {
    if (this.draftName.trim().length === 0) {
      promptAction.showToast({ message: '请输入自动化名称' });
      return;
    }
    if (this.draftActions.length === 0) {
      promptAction.showToast({ message: '至少添加一个动作' });
      return;
    }
    if (this.busy) return;
    this.busy = true;
    try {
      const draft: AutomationDraft = {
        name: this.draftName.trim(),
        trigger: { kind: this.triggerMode === 'time' ? 'time' : 'manual', at: this.draftTime },
        conditions: [],
        actions: this.draftActions,
        enabled: true,
        cooldownMs: 30000,
      };
      const id: string | undefined = await gateway.saveAutomation(draft);
      if (id) {
        if (this.triggerMode === 'now') {
          await gateway.runAutomation(id);
        }
        promptAction.showToast({ message: this.triggerMode === 'now' ? '已创建并立即执行' : '自动化已保存' });
        this.showForm = false;
        this.draftName = '';
        this.draftActions = [];
        this.reload();
      } else {
        promptAction.showToast({ message: '保存失败' });
      }
    } finally {
      this.busy = false;
    }
  }

  async toggle(a: AutomationRecord, enabled: boolean): Promise<void> {
    const ok: boolean = await gateway.toggleAutomation(a.id, enabled);
    if (ok) this.reload();
    else promptAction.showToast({ message: '启用状态保存失败' });
  }

  async remove(a: AutomationRecord): Promise<void> {
    const ok: boolean = await gateway.removeAutomation(a.id);
    if (ok) this.reload();
  }

  async runNow(a: AutomationRecord): Promise<void> {
    const ok: boolean = await gateway.runAutomation(a.id);
    promptAction.showToast({ message: ok ? '已执行' : '执行失败' });
    this.reload();
  }

  private openDetail(a: AutomationRecord): void {
    AppStorage.setOrCreate<string>('selectedAutomationId', a.id);
    router.pushUrl({ url: 'pages/AdminAutomationDetailPage' });
  }

  private aclVisible(a: AutomationRecord): boolean {
    return a.acl ? a.acl.visibleToMembers : true;
  }

  private aclRunnable(a: AutomationRecord): boolean {
    return a.acl ? a.acl.runnableByMembers : false;
  }

  async setAcl(a: AutomationRecord, visible: boolean, runnable: boolean): Promise<void> {
    const ok: boolean = await gateway.setAutomationAcl(a.id, visible, runnable);
    if (ok) this.reload();
    else promptAction.showToast({ message: '权限保存失败' });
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

  private actionText(a: DraftAction): string {
    return `${this.deviceName(a.deviceId)} · ${this.capabilityLabel(a.deviceId, a.capability)} = ${a.value}`;
  }

  @Builder
  automationCard(a: AutomationRecord) {
    Column({ space: 10 }) {
      Row({ space: 10 }) {
        Text('⚡')
          .fontSize(16).width(38).height(38).textAlign(TextAlign.Center)
          .backgroundColor('#EEF3FF').borderRadius(12)
        Column({ space: 2 }) {
          Text(a.name).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.triggerText(a)} · ${(a.actions ?? []).length} 个动作`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: a.enabled })
          .onChange((on: boolean) => this.toggle(a, on))
      }
      .width('100%')
      Column({ space: 6 }) {
        Row() {
          Text('普通用户可见').fontSize(12).fontColor('#5A6476').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.aclVisible(a) })
            .onChange((on: boolean) => this.setAcl(a, on, this.aclRunnable(a)))
        }
        .width('100%')
        Row() {
          Text('普通用户可运行').fontSize(12).fontColor('#5A6476').layoutWeight(1)
          Toggle({ type: ToggleType.Switch, isOn: this.aclRunnable(a) })
            .onChange((on: boolean) => this.setAcl(a, this.aclVisible(a), on))
        }
        .width('100%')
      }
      .width('100%').padding({ left: 12, right: 12, top: 8, bottom: 8 })
      .backgroundColor('#F7F9FD').borderRadius(12)
      Flex({ wrap: FlexWrap.Wrap, justifyContent: FlexAlign.Start }) {
        Button('详情 / 编辑').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.openDetail(a))
        Button('立即执行').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.runNow(a))
        Button('删除').fontSize(11).height(30).padding({ left: 10, right: 10 })
          .backgroundColor('#FEE4E2').fontColor('#B42318')
          .margin({ right: 8, bottom: 6 })
          .onClick(() => this.remove(a))
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(16)
  }

  private triggerText(a: AutomationRecord): string {
    const trig: Record<string, Object> = a.trigger as Record<string, Object>;
    if (trig['kind'] === 'time') return `每天 ${trig['at']} 执行`;
    if (trig['kind'] === 'manual') return '立即执行 / 手动触发';
    return '状态触发';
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
  formPanel() {
    Column({ space: 10 }) {
      Text('新建自动化').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').width('100%')
      TextInput({ text: this.draftName, placeholder: '名称，例如：晚安模式' })
        .width('100%').height(42)
        .onChange((v: string) => (this.draftName = v))
      Row({ space: 8 }) {
        Button('定时执行').fontSize(12).height(32)
          .backgroundColor(this.triggerMode === 'time' ? ACCENT : '#E8EEFC')
          .fontColor(this.triggerMode === 'time' ? '#FFFFFF' : ACCENT)
          .onClick(() => (this.triggerMode = 'time'))
        Button('立即执行').fontSize(12).height(32)
          .backgroundColor(this.triggerMode === 'now' ? ACCENT : '#E8EEFC')
          .fontColor(this.triggerMode === 'now' ? '#FFFFFF' : ACCENT)
          .onClick(() => (this.triggerMode = 'now'))
      }
      .width('100%')
      if (this.triggerMode === 'time') {
        Row({ space: 8 }) {
          Text('每天').fontSize(13).fontColor('#5A6476')
          TextInput({ text: this.draftTime, placeholder: 'HH:mm' })
            .layoutWeight(1).height(42)
            .onChange((v: string) => (this.draftTime = v))
          Text('执行').fontSize(13).fontColor('#5A6476')
        }
        .width('100%')
      }

      Text('动作：选择设备').fontSize(12).fontColor('#8A94A6').width('100%')
      Scroll() {
        Row({ space: 6 }) {
          ForEach(this.devices, (d: DeviceRecord) => {
            this.deviceChip(d)
          }, (d: DeviceRecord) => d.id)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      Text('动作：选择能力').fontSize(12).fontColor('#8A94A6').width('100%')
      Scroll() {
        Row({ space: 6 }) {
          ForEach(this.controlCapabilities(this.selectedDevice()), (cap: CapabilityDescriptor) => {
            this.capabilityChip(cap)
          }, (cap: CapabilityDescriptor) => cap.kind)
        }
      }
      .scrollable(ScrollDirection.Horizontal)
      .scrollBar(BarState.Off)
      .width('100%')

      Row({ space: 8 }) {
        TextInput({ text: this.draftValue, placeholder: '值（开关填 true/false）' })
          .layoutWeight(1).height(42)
          .onChange((v: string) => (this.draftValue = v))
        Button('添加动作').fontSize(12).height(42).padding({ left: 12, right: 12 }).backgroundColor(ACCENT)
          .onClick(() => this.appendAction())
      }
      .width('100%')

      ForEach(this.draftActions, (a: DraftAction, index: number) => {
        Row({ space: 8 }) {
          Text(this.actionText(a)).fontSize(12).fontColor('#4B5565').layoutWeight(1)
          Text('移除').fontSize(12).fontColor('#B42318')
            .padding({ left: 8, right: 8, top: 4, bottom: 4 })
            .backgroundColor('#FEE4E2').borderRadius(8)
            .onClick(() => this.removeAction(index))
        }
        .width('100%')
      }, (a: DraftAction, index: number) => `${index}:${a.deviceId}:${a.capability}:${a.value}`)

      Row({ space: 8 }) {
        Button('保存自动化').layoutWeight(1).height(40).backgroundColor(ACCENT)
          .enabled(!this.busy)
          .onClick(() => this.save())
        Button('取消').layoutWeight(1).height(40).backgroundColor('#E8EEFC').fontColor(ACCENT)
          .onClick(() => (this.showForm = false))
      }
      .width('100%')
    }
    .width('100%')
    .padding(16)
    .backgroundColor(CARD)
    .borderRadius(16)
  }

  build() {
    Column() {
      Row() {
        Column({ space: 2 }) {
          Text('自动化').fontSize(22).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.automations.length} 条规则 · 定时 / 手动触发`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('+ 新建').fontSize(12).height(36).padding({ left: 14, right: 14 }).backgroundColor(ACCENT)
          .onClick(() => (this.showForm = !this.showForm))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 16, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          if (this.showForm) this.formPanel()
          ForEach(this.automations, (a: AutomationRecord) => {
            this.automationCard(a)
          }, (a: AutomationRecord) => a.id + ':' + (a.enabled ? '1' : '0') + ':' + a.name
            + ':' + (this.aclVisible(a) ? '1' : '0') + ':' + (this.aclRunnable(a) ? '1' : '0')
            + ':' + ((a.actions ?? []).length))
          if (this.automations.length === 0 && !this.showForm) {
            Text('还没有自动化，点击右上角“+ 新建”').fontSize(13).fontColor('#8A94A6')
              .width('100%').textAlign(TextAlign.Center).margin({ top: 40 })
          }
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
