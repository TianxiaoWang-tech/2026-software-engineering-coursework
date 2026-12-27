import { gateway } from '../net/GatewayClient';
import { CapabilityDescriptor, DeviceRecord, SceneAcl, SceneRunParams } from '../model/Types';
import { promptAction } from '@kit.ArkUI';

export interface SceneAction {
  deviceId: string;
  capability: string;
  value: string | number | boolean;
  delayMs?: number;
}

export interface SceneDefinition {
  custom?: boolean;
  acl?: SceneAcl;
  id: string;
  name: string;
  actions?: SceneAction[];
  enabled: boolean;
  allowedToRun?: boolean;
}

export interface SceneList {
  scenes: SceneDefinition[];
}

export const ACTION_NAMES: Map<string, string> = new Map<string, string>([
  ['switch', '开关'], ['brightness', '亮度'], ['color_temp', '色温'], ['target_temp', '目标温度'],
  ['hvac_mode', '运行模式'], ['fan_speed', '风速'], ['swing', '摆风'], ['night_mode', '夜灯'],
  ['effect', '灯光模式'], ['eco_mode', '节能'], ['sleep_mode', '睡眠模式'], ['lock', '门锁']
]);

const MODES: Map<string, string> = new Map<string, string>([
  ['cool', '制冷'], ['heat', '制热'], ['dry', '除湿'], ['fan', '送风'], ['auto', '自动'],
  ['low', '低'], ['medium', '中'], ['high', '高'], ['medium_low', '中低'], ['medium_high', '中高'],
  ['none', '普通'], ['movie', '观影'], ['reading', '阅读'], ['night', '夜间']
]);

export function operation(action: SceneAction): string {
  const value = action.value;
  const key = action.capability;
  const prefix = action.delayMs && action.delayMs > 0 ? `等待 ${action.delayMs} ms 后` : '';
  if (key === 'switch') return prefix + (value === true ? '开启' : '关闭');
  if (key === 'lock') return prefix + (value === true ? '开锁' : '上锁');
  const label = ACTION_NAMES.get(key) ?? '设备动作';
  const unit = key === 'brightness' ? '%' : (key === 'target_temp' ? ' ℃' : (key === 'color_temp' ? ' K' : ''));
  const setting = typeof value === 'boolean' ? (value ? '开启' : '关闭') : (MODES.get(String(value)) ?? String(value));
  return `${prefix}${label}设为 ${setting}${unit}`;
}

interface ScenePayload {
  id?: string;
  name: string;
  actions: SceneAction[];
  enabled: boolean;
}

interface SaveScene {
  scene: ScenePayload;
  visibleToMembers: boolean;
  runnableByMembers: boolean;
}

interface SavedScene {
  id: string;
}

const BLUE: string = '#3468DF';
const INK: string = '#182E49';
const GRAY: string = '#526B85';
const RED: string = '#B42318';

function controls(device?: DeviceRecord): CapabilityDescriptor[] {
  if (!device || (device.category !== 'light' && device.category !== 'ac')) return [];
  return device.capabilities.filter((c: CapabilityDescriptor): boolean =>
    c.writable && c.allowed !== false && c.role !== 'setting' && c.kind !== 'lock' &&
    (c.valueType === 'boolean' || c.valueType === 'number' ||
      (c.valueType === 'enum' && (c.enumValues?.length ?? 0) > 0)));
}

function validValue(c: CapabilityDescriptor, value: boolean | number | string): boolean {
  if (c.valueType === 'boolean') return typeof value === 'boolean';
  if (c.valueType === 'enum') return typeof value === 'string' && c.enumValues?.includes(value) === true;
  if (typeof value !== 'number' || !Number.isFinite(value)) return false;
  if ((c.min !== undefined && value < c.min) || (c.max !== undefined && value > c.max)) return false;
  if (c.step && c.step > 0) {
    const steps = (value - (c.min ?? 0)) / c.step;
    return Math.abs(steps - Math.round(steps)) <= 1e-8;
  }
  return true;
}

@Component
export struct SceneEditor {
  @Prop sceneId: string = '';
  onClose: (changed: boolean) => void = () => {};
  @State title: string = '';
  @State sceneEnabled: boolean = true;
  @State share: boolean = false;
  @State runnable: boolean = false;
  @State actions: SceneAction[] = [];
  @State devices: DeviceRecord[] = [];
  @State deviceId: string = '';
  @State kind: string = '';
  @State valueText: string = '';
  @State ready: boolean = false;
  @State busy: boolean = false;
  @State message: string = '读取设备中…';
  @StorageProp('gatewayConnected') connected: boolean = false;

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    if (!gateway.isAdmin || this.busy) return;
    this.busy = true;
    try {
      const snapshot = await gateway.loadDevices();
      if (!snapshot) {
        this.message = '设备读取失败，请重试';
        return;
      }
      this.devices = snapshot.devices.filter((d: DeviceRecord) => controls(d).length > 0);
      if (this.sceneId) {
        const res = await gateway.request<SceneList>('scene.list');
        const scene = res.data?.scenes.find((s: SceneDefinition) => s.id === this.sceneId);
        if (!res.ok || !scene || scene.custom !== true) {
          this.message = '未找到可编辑的自定义场景';
          return;
        }
        this.title = scene.name;
        this.actions = scene.actions ?? [];
        this.sceneEnabled = scene.enabled;
        this.share = scene.acl?.visibleToMembers === true;
        this.runnable = this.share && scene.acl?.runnableByMembers === true;
      }
      if (this.devices.length > 0) this.selectDevice(this.devices[0]);
      this.ready = true;
    } catch {
      this.message = '读取失败，请检查网关连接';
    } finally {
      this.busy = false;
    }
  }

  private device(id: string): DeviceRecord | undefined {
    return this.devices.find((d: DeviceRecord) => d.id === id);
  }

  private selected(): CapabilityDescriptor | undefined {
    return controls(this.device(this.deviceId)).find((c: CapabilityDescriptor) => c.kind === this.kind);
  }

  private matched(): number {
    return this.actions.findIndex((a: SceneAction) => a.deviceId === this.deviceId && a.capability === this.kind);
  }

  private selectDevice(d: DeviceRecord): void {
    this.deviceId = d.id;
    this.selectControl(controls(d)[0]);
  }

  private selectControl(cap: CapabilityDescriptor): void {
    this.kind = cap.kind;
    const i = this.matched();
    if (i >= 0) this.valueText = String(this.actions[i].value);
    else if (cap.valueType === 'boolean') this.valueText = 'true';
    else if (cap.valueType === 'enum') this.valueText = cap.enumValues?.[0] ?? '';
    else this.valueText = '';
  }

  private range(cap: CapabilityDescriptor): string {
    return `${cap.min ?? '不限'} 至 ${cap.max ?? '不限'} ${cap.unit ?? ''}` +
      (cap.step ? ' · 步长 ' + cap.step : '');
  }

  private append(): void {
    const cap = this.selected();
    if (!cap) return;
    const text = this.valueText.trim();
    let value: boolean | string | number = text;
    if (cap.valueType === 'boolean') {
      if (text !== 'true' && text !== 'false') return;
      value = text === 'true';
    } else if (cap.valueType === 'number') {
      if (!/^-?[0-9]+(\.[0-9]+)?$/.test(text)) {
        promptAction.showToast({ message: '请输入数值' });
        return;
      }
      value = Number(text);
    }
    if (!validValue(cap, value)) {
      promptAction.showToast({ message: cap.valueType === 'number' ? this.range(cap) : '请选择有效值' });
      return;
    }
    const action: SceneAction = { deviceId: this.deviceId, capability: this.kind, value: value };
    const i = this.matched();
    if (i >= 0) {
      this.actions = this.actions.map((a: SceneAction, index: number) => index === i ? action : a);
    } else if (this.actions.length < 12) {
      this.actions = this.actions.concat([action]);
    } else {
      promptAction.showToast({ message: '每个场景最多 12 项动作' });
      return;
    }
    promptAction.showToast({ message: i >= 0 ? '已更新动作' : '已添加动作' });
  }

  private async save(): Promise<void> {
    if (this.busy || !gateway.isAdmin || !this.ready) return;
    const name = this.title.trim();
    if (!name || this.actions.length < 1 || this.actions.length > 12) {
      promptAction.showToast({ message: '请填写场景名称并添加 1 至 12 项动作' });
      return;
    }
    const seen = new Set<string>();
    for (const a of this.actions) {
      const key = JSON.stringify([a.deviceId, a.capability]);
      const c = controls(this.device(a.deviceId)).find((cap: CapabilityDescriptor) => cap.kind === a.capability);
      if (seen.has(key) || !c || !validValue(c, a.value)) {
        promptAction.showToast({ message: '请移除重复、失效或不受支持的动作' });
        return;
      }
      seen.add(key);
    }
    const payload: ScenePayload = { name: name, actions: this.actions, enabled: this.sceneEnabled };
    if (this.sceneId) payload.id = this.sceneId;
    const params: SaveScene = { scene: payload, visibleToMembers: this.share,
      runnableByMembers: this.share && this.runnable };
    this.busy = true;
    try {
      const res = await gateway.request<SavedScene>('scene.save', params);
      if (res.ok && res.data?.id) {
        promptAction.showToast({ message: '场景已保存' });
        this.onClose(true);
      } else {
        promptAction.showToast({ message: res.message ?? '保存失败，请刷新后重试' });
      }
    } catch {
      promptAction.showToast({ message: '未收到回执，请返回核对场景列表' });
    } finally {
      this.busy = false;
    }
  }

  private async removeScene(): Promise<void> {
    if (!this.sceneId || !this.ready || this.busy || !gateway.isAdmin) return;
    this.busy = true;
    try {
      const answer = await this.getUIContext().getPromptAction().showDialog({
        title: '删除自定义场景？', message: '删除后所有成员都无法再使用该场景，不改变设备当前状态。',
        buttons: [{ text: '取消', color: GRAY }, { text: '确认删除', color: RED }]
      });
      if (answer.index !== 1 || !gateway.isAdmin) return;
      const params: SceneRunParams = { sceneId: this.sceneId };
      const res = await gateway.request<Object>('scene.remove', params);
      if (res.ok) {
        promptAction.showToast({ message: '场景已删除' });
        this.onClose(true);
      } else {
        promptAction.showToast({ message: res.message ?? '删除失败' });
      }
    } catch {
      promptAction.showToast({ message: '未确认删除结果，请返回核对场景列表' });
    } finally {
      this.busy = false;
    }
  }

  @Builder
  choice(label: string, active: () => boolean, select: () => void) {
    Button(label).fontSize(12).height(33).padding({ left: 12, right: 12 })
      .fontColor(active() ? '#FFFFFF' : BLUE).backgroundColor(active() ? BLUE : '#EAF0FF')
      .onClick(() => select())
  }

  @Builder
  valueEditor(cap: CapabilityDescriptor) {
    if (cap.valueType === 'number') {
      TextInput({ text: this.valueText, placeholder: this.range(cap) })
        .height(40).width('100%').onChange((text: string) => { this.valueText = text; })
    } else if (cap.valueType === 'boolean') {
      Row({ space: 8 }) {
        this.choice('开启', () => this.valueText === 'true', () => { this.valueText = 'true'; })
        this.choice('关闭', () => this.valueText === 'false', () => { this.valueText = 'false'; })
      }
    } else {
      Scroll() {
        Row({ space: 6 }) {
          ForEach(cap.enumValues ?? [], (v: string) => {
            this.choice(MODES.get(v) ?? v, () => this.valueText === v, () => { this.valueText = v; })
          }, (v: string) => v)
        }
      }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
    }
  }

  @Builder
  picker() {
    Column({ space: 12 }) {
      Text('选择设备和动作').fontSize(15).fontColor(INK).fontWeight(FontWeight.Bold)
      if (this.devices.length === 0) {
        Text('没有已接入的可控灯光或空调').fontColor(GRAY).fontSize(13)
      } else {
        Scroll() {
          Row({ space: 6 }) {
            ForEach(this.devices, (d: DeviceRecord) => {
              this.choice(d.name + (d.online ? '' : ' · 离线'), () => this.deviceId === d.id, () => this.selectDevice(d))
            }, (d: DeviceRecord) => d.id)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        Scroll() {
          Row({ space: 6 }) {
            ForEach(controls(this.device(this.deviceId)), (c: CapabilityDescriptor) => {
              this.choice(c.label ?? ACTION_NAMES.get(c.kind) ?? c.kind, () => this.kind === c.kind,
                () => this.selectControl(c))
            }, (c: CapabilityDescriptor) => this.deviceId + ':' + c.kind)
          }
        }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
        ForEach(controls(this.device(this.deviceId)).filter((c: CapabilityDescriptor) => c.kind === this.kind),
          (c: CapabilityDescriptor) => {
            this.valueEditor(c)
          }, (c: CapabilityDescriptor) => this.deviceId + ':' + c.kind)
        Button(this.matched() >= 0 ? '更新此动作' : '+ 加入场景')
          .fontSize(14).height(36).width('100%').backgroundColor('#087C72')
          .onClick(() => this.append())
      }
    }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor('#FFFFFF').borderRadius(16).padding(15)
  }

  @Builder
  actionList() {
    Column({ space: 12 }) {
      Text(`动作清单  ${this.actions.length}/12`).fontSize(15).fontColor(INK).fontWeight(FontWeight.Bold)
      if (!this.actions.length) {
        Text('点击“加入场景”添加动作。保存不会执行场景。').fontSize(12).fontColor(GRAY)
      }
      ForEach(this.actions, (a: SceneAction, index: number) => {
        Row({ space: 8 }) {
          Column({ space: 3 }) {
            Text(`${index + 1}. ${this.device(a.deviceId)?.name ?? '设备不可用'}`).fontSize(14).fontColor(INK)
            Text(operation(a)).fontSize(12).fontColor(GRAY)
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Button('移除').height(30).fontSize(12).fontColor(RED).backgroundColor('#FEE4E2')
            .onClick(() => { this.actions = this.actions.filter((item: SceneAction, i: number) => i !== index); })
        }.width('100%')
      }, (a: SceneAction, i: number) => i.toString() + JSON.stringify(a))
    }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor('#FFFFFF').borderRadius(16).padding(15)
  }

  @Builder
  permissions() {
    Column({ space: 8 }) {
      Row() {
        Text('启用场景').fontSize(14).fontColor(INK).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.sceneEnabled }).onChange((v: boolean) => { this.sceneEnabled = v; })
      }.width('100%')
      Row() {
        Text('普通成员可见').fontSize(14).fontColor(INK).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.share }).onChange((v: boolean) => {
          this.share = v;
          if (!v) this.runnable = false;
        })
      }.width('100%')
      Row() {
        Text('普通成员可执行').fontSize(14).fontColor(INK).layoutWeight(1)
        Toggle({ type: ToggleType.Switch, isOn: this.runnable }).enabled(this.share)
          .onChange((v: boolean) => { this.runnable = this.share && v; })
      }.width('100%')
      Text(this.share ? '成员执行时仍需具备每项设备权限，访客不能执行。' : '仅管理员可见。')
        .fontSize(12).fontColor(GRAY)
    }.width('100%').alignItems(HorizontalAlign.Start).backgroundColor('#FFFFFF').borderRadius(16).padding(15)
  }

  build() {
    Column({ space: 12 }) {
      Row({ space: 10 }) {
        Button('取消').fontColor(GRAY).backgroundColor('#E8EDF5').height(34).fontSize(13)
          .enabled(!this.busy).onClick(() => this.onClose(false))
        Text(this.sceneId ? '编辑场景' : '新建场景').fontSize(19).fontColor(INK)
          .fontWeight(FontWeight.Bold).layoutWeight(1).textAlign(TextAlign.Center)
        Button('保存').fontColor('#FFFFFF').backgroundColor(BLUE).height(34).fontSize(13)
          .enabled(this.connected && this.ready && !this.busy).onClick(() => this.save())
      }.width('100%')
      if (!this.ready) {
        Text(this.message).fontColor(GRAY).fontSize(13)
        if (!this.busy) {
          Button('重试').fontSize(13).onClick(() => this.load())
        }
      } else {
        Scroll() {
          Column({ space: 12 }) {
            TextInput({ text: this.title, placeholder: '场景名称，例如观影模式' })
              .height(46).backgroundColor('#FFFFFF').borderRadius(14).maxLength(32)
              .onChange((v: string) => { this.title = v; })
            this.picker()
            this.actionList()
            this.permissions()
            if (this.sceneId.length > 0) {
              Button('删除场景').fontSize(14).height(40).width('100%')
                .fontColor(RED).backgroundColor('#FEE4E2').onClick(() => this.removeScene())
            }
          }.width('100%').padding({ bottom: 24 }).enabled(!this.busy)
        }.width('100%').layoutWeight(1).scrollBar(BarState.Off).align(Alignment.Top)
      }
    }.width('100%').height('100%').padding({ top: 16, left: 16, right: 16 }).backgroundColor('#F4F6FB')
  }
}
