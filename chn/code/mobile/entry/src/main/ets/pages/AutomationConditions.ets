import { promptAction } from '@kit.ArkUI';
import { DeviceRecord, CapabilityDescriptor } from '../model/Types';
import { humanName } from './AutomationRules';

interface ConditionField {
  entity: string;
  label: string;
  cap: CapabilityDescriptor;
}

interface Condition {
  entity: string;
  op: string;
  value: boolean | number | string;
  value2?: number;
  timeRange?: string;
}

@Component
export struct AutomationConditions {
  @Prop devices: DeviceRecord[] = [];
  @Link conditions: Object[];
  @Link adding: boolean;
  @State selected: string = '';
  @State op: string = 'gt';
  @State expected: boolean = true;
  @State lower: string = '';
  @State upper: string = '';
  @State startTime: string = '';
  @State endTime: string = '';

  private fields(): ConditionField[] {
    const options: ConditionField[] = [];
    for (const device of this.devices) {
      for (const cap of device.capabilities) {
        if (!cap.readable || cap.role === 'setting' || cap.valueType === 'enum') continue;
        let name = cap.label ?? humanName(cap.kind);
        if (cap.kind === 'temperature') name = '温度';
        if (cap.kind === 'humidity') name = '湿度';
        if (cap.kind === 'illuminance') name = '照度';
        if (cap.kind === 'motion') name = '人体感应';
        const option: ConditionField = {
          entity: device.id + '#' + cap.kind, label: device.name + ' · ' + name, cap: cap
        };
        options.push(option);
      }
    }
    return options;
  }

  private field(key: string): ConditionField | undefined {
    return this.fields().find((f: ConditionField) => f.entity === key);
  }

  private boolLabel(key: string, value: boolean): string {
    return key.endsWith('#motion') ? (value ? '有人' : '无人') : (value ? '开启' : '关闭');
  }

  private describe(c: Condition): string {
    const f = this.field(c.entity);
    const unit = f?.cap.unit ?? '';
    let relation = c.op;
    if (c.op === 'gt') relation = '高于';
    if (c.op === 'lt') relation = '低于';
    if (c.op === 'eq') relation = '为';
    if (c.op === 'ne') relation = '不为';
    if (c.op === 'between') relation = '介于';
    let value = typeof c.value === 'boolean' ? this.boolLabel(c.entity, c.value) : humanName(String(c.value)) + unit;
    if (c.op === 'between') value += ' 至 ' + c.value2 + unit + '（含边界）';
    return (f?.label ?? c.entity) + ' ' + relation + ' ' + value + (c.timeRange ? ' · ' + c.timeRange : '');
  }

  private selectField(f: ConditionField): void {
    this.selected = f.entity;
    this.op = f.cap.valueType === 'boolean' ? 'eq' : 'gt';
    this.expected = true;
    this.lower = '';
    this.upper = '';
  }

  private begin(): void {
    const available = this.fields();
    if (!available.length) {
      promptAction.showToast({ message: '没有可用的数值或开关状态' });
      return;
    }
    this.selectField(available[0]);
    this.startTime = '';
    this.endTime = '';
    this.adding = true;
  }

  private removeAt(index: number): void {
    const next = this.conditions.slice();
    next.splice(index, 1);
    this.conditions = next;
  }

  private validNumber(input: string, cap: CapabilityDescriptor): boolean {
    const n = Number(input);
    return /^-?\d+(\.\d+)?$/.test(input.trim()) && Number.isFinite(n) &&
      (cap.min === undefined || n >= cap.min) && (cap.max === undefined || n <= cap.max);
  }

  private appendCondition(): void {
    const f = this.field(this.selected);
    if (!f) {
      promptAction.showToast({ message: '请重新选择设备状态' });
      return;
    }
    const c: Condition = { entity: f.entity, op: this.op, value: this.expected };
    if (f.cap.valueType === 'number') {
      const n = Number(this.lower);
      if (!this.validNumber(this.lower, f.cap) || (this.op === 'gt' && n === f.cap.max) ||
        (this.op === 'lt' && n === f.cap.min)) {
        promptAction.showToast({ message: '请填写有效且可达到的条件阈值' });
        return;
      }
      c.value = n;
      if (this.op === 'between') {
        if (!this.validNumber(this.upper, f.cap) || Number(this.upper) <= n) {
          promptAction.showToast({ message: '请填写有效且大于下限的上限' });
          return;
        }
        c.value2 = Number(this.upper);
      }
    }
    const start = this.startTime.trim();
    const end = this.endTime.trim();
    if (start || end) {
      const time = /^([01]\d|2[0-3]):[0-5]\d$/;
      if (!time.test(start) || !time.test(end) || start === end) {
        promptAction.showToast({ message: '起止时间须不同，格式为 08:30' });
        return;
      }
      c.timeRange = start + '-' + end;
    }
    if (this.conditions.some((raw: Object): boolean => {
      const prev = raw as Condition;
      return prev.entity === c.entity && prev.op === c.op && prev.value === c.value &&
        prev.value2 === c.value2 && prev.timeRange === c.timeRange;
    })) {
      promptAction.showToast({ message: '已添加相同条件' });
      return;
    }
    this.conditions = this.conditions.concat([c]);
    this.adding = false;
  }

  @Builder
  choice(label: string, active: () => boolean, click: () => void) {
    Button(label).fontSize(12).height(32).padding({ left: 10, right: 10 })
      .backgroundColor(active() ? '#4C7DF0' : '#E8EEFC').fontColor(active() ? '#FFFFFF' : '#4C7DF0')
      .onClick(click)
  }

  @Builder
  editor() {
    Text('选择设备状态（左右滑动）').fontSize(12).fontColor('#64748B')
    Scroll() {
      Row({ space: 6 }) {
        ForEach(this.fields(), (f: ConditionField) => {
          this.choice(f.label, () => this.selected === f.entity, () => this.selectField(f))
        }, (f: ConditionField) => f.entity)
      }
    }.scrollable(ScrollDirection.Horizontal).width('100%').align(Alignment.Start)
    if (this.field(this.selected)?.cap.valueType === 'boolean') {
      Row({ space: 6 }) {
        this.choice(this.boolLabel(this.selected, true), () => this.expected, () => { this.expected = true; })
        this.choice(this.boolLabel(this.selected, false), () => !this.expected, () => { this.expected = false; })
      }
    } else {
      Row({ space: 6 }) {
        this.choice('高于', () => this.op === 'gt', () => { this.op = 'gt'; })
        this.choice('低于', () => this.op === 'lt', () => { this.op = 'lt'; })
        this.choice('等于', () => this.op === 'eq', () => { this.op = 'eq'; })
        this.choice('区间内', () => this.op === 'between', () => { this.op = 'between'; })
      }
      Row({ space: 6 }) {
        TextInput({ text: this.lower, placeholder: this.op === 'between' ? '下限' : '阈值' })
          .fontSize(14).layoutWeight(1).onChange((v: string) => { this.lower = v; })
        if (this.op === 'between') {
          TextInput({ text: this.upper, placeholder: '上限' }).fontSize(14).layoutWeight(1)
            .onChange((v: string) => { this.upper = v; })
        }
        Text(this.field(this.selected)?.cap.unit ?? '').fontSize(13)
      }
    }
    Text('生效时段（选填，支持跨午夜）').fontSize(12).fontColor('#64748B')
    Row({ space: 6 }) {
      TextInput({ text: this.startTime, placeholder: '22:00' }).fontSize(14).layoutWeight(1)
        .onChange((v: string) => { this.startTime = v; })
      Text('至').fontSize(12)
      TextInput({ text: this.endTime, placeholder: '06:00' }).fontSize(14).layoutWeight(1)
        .onChange((v: string) => { this.endTime = v; })
    }
    Row({ space: 8 }) {
      this.choice('取消', () => false, () => { this.adding = false; })
      this.choice('添加此条件', () => true, () => this.appendCondition())
    }
  }

  build() {
    Column({ space: 10 }) {
      Row() {
        Text('附加条件 · ' + this.conditions.length).fontSize(15).fontWeight(FontWeight.Medium)
          .fontColor('#1F2937').layoutWeight(1)
        if (!this.adding) {
          this.choice('＋ 添加', () => false, () => this.begin())
        }
      }.width('100%')
      Text('触发时须同时满足全部条件，留空则直接执行。').fontSize(12).fontColor('#64748B')
      ForEach(this.conditions, (raw: Object, index: number) => {
        Row({ space: 8 }) {
          Text(this.describe(raw as Condition)).fontSize(13).fontColor('#4B5565').layoutWeight(1)
          Button('移除').height(30).fontSize(12).fontColor('#B42318').backgroundColor('#FEE4E2')
            .onClick(() => this.removeAt(index))
        }.width('100%')
      }, (raw: Object, index: number) => String(index) + ':' + JSON.stringify(raw))
      if (this.adding) {
        this.editor()
      }
    }.alignItems(HorizontalAlign.Start).width('100%').padding(16).backgroundColor('#FFFFFF').borderRadius(16)
  }
}
