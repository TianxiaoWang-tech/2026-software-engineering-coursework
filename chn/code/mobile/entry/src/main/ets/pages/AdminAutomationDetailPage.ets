/**
 * 管理员：自动化详情 / 编辑。
 * 展示触发方式、动作、启用状态和普通用户 ACL，允许直接修改后保存。
 */

import { AutomationConditions } from './AutomationConditions';
import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { EditAction, TriggerDraft, WEEK, scheduleText, runReport, humanName } from './AutomationRules';
import { gateway } from '../net/GatewayClient';
import { AutomationRecord, CapabilityDescriptor, DeviceListResult, DeviceRecord, StateMap } from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

interface AutomationPayload {
  id?: string;
  lastFiredAt?: number;
  name: string;
  trigger: TriggerDraft;
  conditions: Object[];
  actions: EditAction[];
  enabled: boolean;
  cooldownMs: number;
}

interface ConflictRequest {
  automation: AutomationPayload;
}

interface RuleConflict {
  name: string;
  deviceName: string;
  capability: string;
  at: string;
}

interface ConflictReply {
  conflicts: RuleConflict[];
}

@Entry
@Component
struct AdminAutomationDetailPage {
  @State automationId: string = '';
  @State templateId: string = '';
  @State name: string = '';
  @State triggerMode: string = 'time';
  @State triggerTime: string = '22:00';
  @State automationEnabled: boolean = true;
  @State cooling: string = '30';
  @State days: number[] = [];
  @State sensorId: string = '';
  @State metric: string = 'humidity';
  @State compare: string = 'above';
  @State threshold: string = '70';
  @State original: TriggerDraft = { kind: 'manual' };
  private firedAt?: number;
  private savedVisible: boolean = true;
  private savedRunnable: boolean = false;
  @State addingCondition: boolean = false;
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
    this.templateId = AppStorage.get<string>('automationTemplateId') ?? '';
    this.reload();
  }

  async reload(): Promise<void> {
    try {
      const data: DeviceListResult | undefined = await gateway.loadDevices();
      if (data) {
        this.devices = data.devices;
        this.states = data.states;
        const targets = this.targets();
        if (targets.length > 0) this.chooseDevice(targets[0].id);
        const sensors = this.sensors();
        if (sensors.length > 0) this.chooseSensor(sensors[0]);
      }
      const sourceId = this.templateId || this.automationId;
      if (sourceId.length === 0) {
        this.loaded = true;
        return;
      }
      const list: AutomationRecord[] = await gateway.listAutomations();
      const record: AutomationRecord | undefined = list.find(
        (a: AutomationRecord): boolean => a.id === sourceId);
      if (!record) {
        promptAction.showToast({ message: '自动化不存在或已被删除' });
        return;
      }

      const copying = this.templateId.length > 0;
      this.name = copying ? record.name + '（副本）' : record.name;
      const trig = record.trigger as TriggerDraft;
      this.original = trig;
      this.triggerMode = 'keep';
      if (trig.kind === 'time') {
        this.triggerMode = 'time';
        this.triggerTime = trig.at ?? '';
        this.days = trig.weekdays ?? [];
      } else if (trig.kind === 'manual') {
        this.triggerMode = 'manual';
      } else if (trig.kind === 'state' && trig.entity && (trig.on === 'above' || trig.on === 'below')) {
        const pos = trig.entity.lastIndexOf('#');
        const metric = trig.entity.substring(pos + 1);
        if (pos > 0 && (metric === 'temperature' || metric === 'humidity')) {
          this.triggerMode = 'state';
          this.sensorId = trig.entity.substring(0, pos);
          this.metric = metric;
          this.compare = trig.on;
          this.threshold = String(trig.value ?? '');
        }
      }
      this.automationEnabled = copying ? false : record.enabled;
      this.cooling = String((record.cooldownMs ?? 0) / 1000);
      this.firedAt = copying ? undefined : record.lastFiredAt;
      this.conditions = record.conditions ?? [];
      this.aclVisible = record.acl ? record.acl.visibleToMembers : true;
      this.aclRunnable = record.acl ? record.acl.runnableByMembers : false;

      if (copying) {
        // A new ID starts with the gateway defaults. Keep hidden sources hidden
        // and let the administrator explicitly grant the copy's run permission.
        this.aclRunnable = false;
      } else {
        this.savedVisible = this.aclVisible;
        this.savedRunnable = this.aclRunnable;
      }
      // Reuse complete action records, including delays returned by the gateway.
      this.actions = (record.actions ?? []) as EditAction[];
      if (this.actions.length > 0) {
        this.selectedDeviceId = this.actions[0].deviceId;
        this.selectedCapability = this.actions[0].capability;
      }
      this.loaded = true;
    } catch (e) {
      promptAction.showToast({ message: '读取规则失败，请返回后重试' });
    }
  }

  private sensors(): DeviceRecord[] {
    return this.devices.filter((d: DeviceRecord) => d.category === 'sensor' &&
      d.capabilities.some((c: CapabilityDescriptor) => c.readable && (c.kind === 'temperature' || c.kind === 'humidity')));
  }

  private targets(): DeviceRecord[] {
    return this.devices.filter((d: DeviceRecord) => this.controlCapabilities(d).length > 0);
  }

  private sensorCap(kind: string): CapabilityDescriptor | undefined {
    const d = this.sensors().find((s: DeviceRecord) => s.id === this.sensorId);
    return d?.capabilities.find((c: CapabilityDescriptor) => c.kind === kind && c.readable);
  }

  private chooseSensor(d: DeviceRecord): void {
    this.sensorId = d.id;
    if (!this.sensorCap(this.metric)) this.changeMetric(this.sensorCap('humidity') ? 'humidity' : 'temperature');
  }

  private changeMetric(kind: string): void {
    if (this.metric !== kind) {
      this.metric = kind;
      this.threshold = kind === 'humidity' ? '70' : '28';
    }
  }

  private toggleDay(n: number): void {
    this.days = this.days.includes(n) ? this.days.filter((day: number) => day !== n)
      : this.days.concat([n]).sort((a: number, b: number) => a - b);
  }

  private triggerDraft(): TriggerDraft | undefined {
    if (this.triggerMode === 'keep') return this.original;
    if (this.triggerMode === 'manual') return { kind: 'manual' };
    if (this.triggerMode === 'time') {
      const at = this.triggerTime.trim();
      if (!/^([01][0-9]|2[0-3]):[0-5][0-9]$/.test(at)) {
        promptAction.showToast({ message: '时间格式应为 00:00 至 23:59' });
        return undefined;
      }
      return { kind: 'time', at: at, weekdays: this.days, once: this.original.once };
    }
    const cap = this.sensorCap(this.metric);
    if (!cap) {
      promptAction.showToast({ message: '请选择支持该指标的温湿度传感器' });
      return undefined;
    }
    const min = cap.min ?? (this.metric === 'humidity' ? 0 : -20);
    const max = cap.max ?? (this.metric === 'humidity' ? 100 : 60);
    const n = Number(this.threshold);
    if (!/^-?[0-9]+(\.[0-9]+)?$/.test(this.threshold.trim()) || !Number.isFinite(n) ||
        n < min || n > max || (this.compare === 'above' ? n === max : n === min)) {
      promptAction.showToast({ message: `请设置 ${min} 至 ${max} 之间可触发的阈值` });
      return undefined;
    }
    return { kind: 'state', entity: this.sensorId + '#' + this.metric, on: this.compare, value: n };
  }

  private selectedCap(): CapabilityDescriptor | undefined {
    return this.controlCapabilities(this.selectedDevice()).find((c: CapabilityDescriptor) => c.kind === this.selectedCapability);
  }

  private selectedDevice(): DeviceRecord | undefined {
    return this.devices.find((d: DeviceRecord): boolean => d.id === this.selectedDeviceId);
  }

  private controlCapabilities(d: DeviceRecord | undefined): CapabilityDescriptor[] {
    if (!d || d.category === 'lock') return [];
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
    return cap ? (cap.label ?? humanName(cap.kind)) : humanName(kind);
  }

  private actionText(a: EditAction): string {
    return `${this.deviceName(a.deviceId)} · ${this.capabilityLabel(a.deviceId, a.capability)} · ${humanName(String(a.value))}${a.delayMs ? '（延时 ' + a.delayMs / 1000 + ' 秒）' : ''}`;
  }

  private appendAction(): void {
    if (this.selectedDeviceId.length === 0 || this.selectedCapability.length === 0) {
      promptAction.showToast({ message: '请选择设备和能力' });
      return;
    }
    const cap = this.selectedCap();
    const raw = this.draftValue.trim();
    if (!cap || !raw) {
      promptAction.showToast({ message: '请指定动作值' });
      return;
    }
    let value: boolean | number | string = raw;
    if (cap.valueType === 'boolean') {
      if (raw !== 'true' && raw !== 'false') return;
      value = raw === 'true';
    } else if (cap.valueType === 'number') {
      const n = Number(raw);
      if (!/^-?[0-9]+(\.[0-9]+)?$/.test(raw) || !Number.isFinite(n) ||
          (cap.min !== undefined && n < cap.min) || (cap.max !== undefined && n > cap.max)) {
        promptAction.showToast({ message: '数值超出设备支持范围或格式错误' });
        return;
      }
      value = n;
    } else if (!cap.enumValues?.includes(raw)) {
      promptAction.showToast({ message: '请选择设备支持的模式' });
      return;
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

  private async confirmConflicts(payload: AutomationPayload): Promise<boolean> {
    const params: ConflictRequest = { automation: payload };
    let title = '未能检查规则冲突';
    let message = '暂时无法检查新配置是否与其他规则冲突，仍要继续保存吗？';
    try {
      const res = await gateway.request<ConflictReply>('automation.conflicts', params);
      if (res.ok && res.data && Array.isArray(res.data.conflicts)) {
        if (res.data.conflicts.length === 0) return true;
        title = '发现 ' + res.data.conflicts.length + ' 项规则冲突';
        message = res.data.conflicts.map((item: RuleConflict): string =>
          item.at + ' · ' + item.deviceName + ' · ' + humanName(item.capability) + ' 与「' + item.name + '」冲突'
        ).join('\n') + '\n继续保存可能导致设备收到相反指令。';
      }
    } catch {
      // 兼容未提供预检的网关，继续保存仍需管理员确认。
    }
    try {
      const choice = await this.getUIContext().getPromptAction().showDialog({
        title: title, message: message,
        buttons: [{ text: '返回修改', color: '#64748B' }, { text: '继续保存', color: '#BC4C13' }]
      });
      return choice.index === 1;
    } catch {
      return false;
    }
  }

  async save(): Promise<void> {
    if (this.addingCondition) {
      promptAction.showToast({ message: '请先添加或取消正在填写的附加条件' });
      return;
    }
    if (this.name.trim().length === 0) {
      promptAction.showToast({ message: '请输入自动化名称' });
      return;
    }
    if (this.actions.length === 0) {
      promptAction.showToast({ message: '至少保留一个动作' });
      return;
    }
    if (this.busy || !this.loaded) return;
    const trigger = this.triggerDraft();
    if (!trigger) return;
    const ms = Math.round(Number(this.cooling) * 1000);
    if (!/^[0-9]+(\.[0-9]{1,3})?$/.test(this.cooling.trim()) || !Number.isSafeInteger(ms)) {
      promptAction.showToast({ message: '冷却时间必须是非负秒数，最多 3 位小数' });
      return;
    }
    this.busy = true;
    try {
      const payload: AutomationPayload = {
        id: this.automationId || undefined,
        lastFiredAt: this.firedAt,
        name: this.name.trim(),
        trigger: trigger,
        conditions: this.conditions,
        actions: this.actions,
        enabled: this.automationEnabled,
        cooldownMs: ms,
      };
      if (!await this.confirmConflicts(payload)) return;
      const id: string | undefined = await gateway.saveAutomation(payload);
      if (!id) {
        promptAction.showToast({ message: '保存失败' });
        return;
      }
      const copied = this.templateId.length > 0;
      this.automationId = id;
      this.templateId = '';
      if (this.savedVisible !== this.aclVisible || this.savedRunnable !== this.aclRunnable) {
        const ok = await gateway.setAutomationAcl(id, this.aclVisible, this.aclRunnable);
        if (!ok) {
          promptAction.showToast({ message: '规则已保存，权限更新失败，请重试' });
          return;
        }
      }
      promptAction.showToast({ message: copied ? '副本已保存，可在列表中启用' : '自动化已保存' });
      router.back();
    } catch {
      promptAction.showToast({ message: '网关未确认保存，请核对规则列表' });
    } finally {
      this.busy = false;
    }
  }

  async runNow(): Promise<void> {
    promptAction.showToast({ message: await runReport(this.automationId) });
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
    Text(cap.label ?? humanName(cap.kind))
      .fontSize(12)
      .fontColor(this.selectedCapability === cap.kind ? '#FFFFFF' : ACCENT)
      .backgroundColor(this.selectedCapability === cap.kind ? ACCENT : '#EEF3FF')
      .padding({ left: 12, right: 12, top: 7, bottom: 7 })
      .borderRadius(12)
      .onClick(() => { this.selectedCapability = cap.kind; this.draftValue = ''; })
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

  @Builder
  choice(label: string, active: () => boolean, click: () => void) {
    Button(label).fontSize(12).height(32).padding({left:10,right:10})
      .backgroundColor(active() ? ACCENT : '#E8EEFC').fontColor(active() ? '#FFFFFF' : ACCENT)
      .onClick(click)
  }

  @Builder
  triggerControls() {
    Row({ space: 6 }) {
      this.choice('定时', () => this.triggerMode === 'time', () => { this.triggerMode = 'time'; })
      this.choice('温湿度', () => this.triggerMode === 'state', () => { this.triggerMode = 'state'; })
      this.choice('手动', () => this.triggerMode === 'manual', () => { this.triggerMode = 'manual'; })
    }.width('100%')
    if (this.triggerMode === 'time') {
      Row({ space: 8 }) {
        Text(scheduleText(this.days)).fontSize(13).fontColor('#5A6476')
        TextInput({ text: this.triggerTime, placeholder: 'HH:mm' }).layoutWeight(1).height(40)
          .onChange((v: string) => (this.triggerTime = v))
      }.width('100%')
      Row({ space: 4 }) {
        ForEach(WEEK, (day: string, i: number) => {
          Button(day).layoutWeight(1).fontSize(12).height(32).padding(0)
            .backgroundColor(this.days.includes(i + 1) ? ACCENT : '#E8EEFC')
            .fontColor(this.days.includes(i + 1) ? '#FFFFFF' : ACCENT)
            .onClick(() => this.toggleDay(i + 1))
        }, (day: string) => day)
      }.width('100%')
      Row({ space: 6 }) {
        this.choice('每天', () => this.days.length === 0 || this.days.length === 7, () => { this.days = []; })
        this.choice('周一至周五', () => this.days.join(',') === '1,2,3,4,5', () => { this.days = [1, 2, 3, 4, 5]; })
        this.choice('周末', () => this.days.join(',') === '6,7', () => { this.days = [6, 7]; })
      }.width('100%')
      Text('按网关本地时间执行，不选日期表示每天。').fontSize(11).fontColor('#64748B')
    } else if (this.triggerMode === 'state') {
      Scroll() {
        Row({ space: 6 }) {
          ForEach(this.sensors(), (d: DeviceRecord) => {
            this.choice(d.name, () => this.sensorId === d.id, () => this.chooseSensor(d))
          }, (d: DeviceRecord) => d.id)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
      if (this.sensorCap('humidity') || this.sensorCap('temperature')) {
        Row({ space: 5 }) {
          if (this.sensorCap('temperature')) {
            this.choice('温度', () => this.metric === 'temperature', () => this.changeMetric('temperature'))
          }
          if (this.sensorCap('humidity')) {
            this.choice('湿度', () => this.metric === 'humidity', () => this.changeMetric('humidity'))
          }
          Blank()
          this.choice('高于', () => this.compare === 'above', () => { this.compare = 'above'; })
          this.choice('低于', () => this.compare === 'below', () => { this.compare = 'below'; })
        }.width('100%')
        Row({ space: 8 }) {
          Text('触发阈值').fontSize(13).fontColor('#5A6476')
          TextInput({ text: this.threshold, placeholder: '数值' }).layoutWeight(1).height(40)
            .onChange((v: string) => (this.threshold = v))
          Text(this.metric === 'humidity' ? '%' : '℃').fontSize(13).fontColor('#5A6476')
        }.width('100%')
        Text('读数变化且满足阈值时触发，冷却期间不会重复执行。').fontSize(11).fontColor('#64748B')
      } else {
        Text('请先接入或选择温湿度传感器。').fontSize(12).fontColor('#B42318')
      }
    } else if (this.triggerMode === 'keep') {
      Text('保留原有状态触发条件。仅在需要替换时选择其他方式。').fontSize(12).fontColor('#64748B')
    } else {
      Text('保存后从规则列表点“立即执行”。').fontSize(12).fontColor('#64748B')
    }
    Row({ space: 8 }) {
      Text('冷却时间').fontSize(13).fontColor('#5A6476')
      TextInput({ text: this.cooling, placeholder: '0 表示不限制' }).layoutWeight(1).height(40)
        .onChange((v: string) => (this.cooling = v))
      Text('秒').fontSize(13).fontColor('#5A6476')
    }.width('100%')
  }

  @Builder
  actionValue() {
    if (this.selectedCap()?.valueType === 'boolean') {
      Row({space: 6}) {
        this.choice('开启', () => this.draftValue === 'true', () => { this.draftValue = 'true'; })
        this.choice('关闭', () => this.draftValue === 'false', () => { this.draftValue = 'false'; })
      }
    } else if (this.selectedCap()?.valueType === 'enum') {
      Flex({wrap: FlexWrap.Wrap}) {
        ForEach(this.selectedCap()?.enumValues ?? [], (v: string) => {
          this.choice(humanName(v), () => this.draftValue === v, () => { this.draftValue = v; })
        }, (v: string) => v)
      }
    } else if (this.selectedCap()) {
      TextInput({ text: this.draftValue, placeholder: `数值 ${this.selectedCap()?.min ?? ''} ～ ${this.selectedCap()?.max ?? ''}` })
        .height(42).onChange((v: string) => (this.draftValue = v))
    }
    Button('添加动作').width('100%').fontSize(13).height(38).backgroundColor(ACCENT)
      .enabled(this.draftValue.trim().length > 0 && !this.busy)
      .onClick(() => this.appendAction())
  }

  build() {
    Column() {
      Row({ space: 10 }) {
        Button('←').fontSize(16).width(38).height(38).padding(0)
          .backgroundColor('#EEF3FF').fontColor(ACCENT)
          .onClick(() => router.back())
        Column({ space: 1 }) {
          Text(this.templateId.length > 0 ? '复制自动化' : (this.automationId.length > 0 ? '自动化详情' : '新建自动化')).fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text('修改触发、动作与普通用户权限').fontSize(10).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        if (this.automationId.length > 0) {
          Button('执行已保存规则').fontSize(11).height(34).padding({ left: 10, right: 10 })
            .backgroundColor('#EEF3FF').fontColor(ACCENT).enabled(this.loaded && !this.busy)
            .onClick(() => this.runNow())
        }
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 14, bottom: 10 })

      Scroll() {
        Column({ space: 12 }) {
          Column({ space: 8 }) {
            TextInput({ text: this.name, placeholder: '自动化名称' })
              .width('100%').height(44)
              .onChange((v: string) => (this.name = v))
            if (this.templateId.length > 0) {
              Text('副本保存后保持停用，确认时间与权限后可在列表中启用。原规则不变。')
                .fontSize(12).fontColor('#087C72').width('100%')
            } else {
              Row() {
                Text('启用').fontSize(13).fontColor('#5A6476').layoutWeight(1)
                Toggle({ type: ToggleType.Switch, isOn: this.automationEnabled })
                  .onChange((on: boolean) => (this.automationEnabled = on))
              }
              .width('100%')
            }
          }
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          Column({ space: 8 }) {
            Text('触发方式').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937').width('100%')
            this.triggerControls()
          }
          .alignItems(HorizontalAlign.Start)
          .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

          AutomationConditions({
            devices: this.devices, conditions: $conditions, adding: $addingCondition
          }).enabled(this.loaded && !this.busy)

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
                ForEach(this.targets(), (d: DeviceRecord) => {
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

            this.actionValue()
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
            Button(this.busy ? '保存中…' : (this.templateId.length > 0 ? '保存副本' : (this.automationId.length > 0 ? '保存修改' : '保存自动化')))
              .layoutWeight(1).height(44).backgroundColor(ACCENT)
              .enabled(this.loaded && !this.busy)
              .onClick(() => this.save())
            if (this.automationId.length > 0) {
              Button('删除').layoutWeight(1).height(44).backgroundColor('#FEE4E2').fontColor('#B42318')
                .enabled(this.loaded && !this.busy).onClick(() => this.remove())
            } else {
              Button('取消').layoutWeight(1).height(44).backgroundColor('#E8EEFC').fontColor(ACCENT)
                .enabled(!this.busy).onClick(() => router.back())
            }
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
