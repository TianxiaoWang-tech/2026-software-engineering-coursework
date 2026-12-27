import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';

export interface EnergyUsage {
  id: string;
  name: string;
  category: string;
  seconds: number;
}

interface PowerSetting {
  key: string;
  watts: number;
}

interface EnergyConfig {
  scope: string;
  price: number;
  powers: PowerSetting[];
}

interface Estimate {
  key: string;
  name: string;
  watts: number;
  seconds: number;
  kwh: number;
  ac: boolean;
}

const STORE: string = 'homeEnergySettingsV1';
const PRICE: string = 'price';
const BASE_PRICE: number = 0.6;
const INK: string = '#182E49';
const GRAY: string = '#526B85';
const BLUE: string = '#3468DF';
const TEAL: string = '#087C72';

function energyScope(): string {
  const address = (AppStorage.get<string>('gatewayHost') ?? '').trim().toLowerCase();
  const match = /^(?:(wss?):\/\/)?([a-z0-9._-]+|\[[0-9a-f:.]+\])(?::([0-9]+))?\/?$/.exec(address);
  const port = match?.[3] ?? AppStorage.get<string>('gatewayPort') ?? '8765';
  return JSON.stringify([match?.[1] ?? 'ws', match?.[2] ?? address, port, gateway.currentUserName]);
}

function validValue(n: number, limit: number): boolean {
  return Number.isFinite(n) && n > 0 && n <= limit;
}

function amount(n: number, precision: number): string {
  const min = Math.pow(10, -precision);
  return n > 0 && n < min ? '<' + min.toFixed(precision) : n.toFixed(precision);
}

function duration(seconds: number): string {
  if (seconds < 60) return seconds + ' 秒';
  const minutes = Math.floor(seconds / 60);
  return (minutes >= 60 ? Math.floor(minutes / 60) + '时' : '') + minutes % 60 + '分' + seconds % 60 + '秒';
}

@Component
export struct EnergyPanel {
  @Prop @Watch('refresh') usage: EnergyUsage[] = [];
  @State rows: Estimate[] = [];
  @State total: number = 0;
  @State price: number = BASE_PRICE;
  @State editing: string = '';
  @State draft: string = '';
  private scope: string = '';
  private powers: PowerSetting[] = [];

  aboutToAppear(): void {
    if (!AppStorage.has(STORE)) PersistentStorage.persistProp(STORE, '[]');
    this.refresh();
  }

  private configs(): EnergyConfig[] {
    try {
      const items = JSON.parse(AppStorage.get<string>(STORE) ?? '[]') as EnergyConfig[];
      if (Array.isArray(items)) {
        return items.filter((c: EnergyConfig) => typeof c?.scope === 'string' && Array.isArray(c.powers));
      }
    } catch {
      // Invalid local data falls back to the displayed defaults.
    }
    return [];
  }

  refresh(): void {
    const scope = energyScope();
    if (scope !== this.scope) {
      this.scope = scope;
      this.editing = '';
      const saved = this.configs().find((c: EnergyConfig) => c.scope === scope);
      this.price = saved && validValue(saved.price, 100) ? saved.price : BASE_PRICE;
      this.powers = saved?.powers.filter((p: PowerSetting) =>
        typeof p?.key === 'string' && validValue(p.watts, 100000)) ?? [];
    }
    const next: Estimate[] = [];
    let sum = 0;
    for (const item of this.usage) {
      // Legacy gateways only identify devices by name. Aggregate indistinguishable entries.
      const key = item.id ? 'id:' + item.id : 'name:' + item.name;
      const ac = item.category ? item.category === 'ac' : /空调|air conditioner/i.test(item.name);
      const power = this.powers.find((p: PowerSetting) => p.key === key);
      const watts = power?.watts ?? (ac ? 1000 : 12);
      const seconds = Number.isFinite(item.seconds) && item.seconds > 0 ? Math.floor(item.seconds) : 0;
      const kwh = seconds * watts / 3600000;
      const previous = next.find((r: Estimate) => r.key === key);
      if (previous) {
        previous.seconds += seconds;
        previous.kwh += kwh;
      } else {
        const row: Estimate = { key: key, name: item.name, watts: watts, seconds: seconds, kwh: kwh, ac: ac };
        next.push(row);
      }
      sum += kwh;
    }
    this.rows = next.sort((a: Estimate, b: Estimate) => b.kwh - a.kwh);
    this.total = sum;
    if (this.editing && this.editing !== PRICE && !next.some((r: Estimate) => r.key === this.editing)) {
      this.editing = '';
    }
  }

  private edit(key: string, current: number): void {
    this.draft = String(current);
    this.editing = key;
  }

  private save(): void {
    if (!this.editing || !gateway.currentUserName || this.scope !== energyScope()) {
      this.refresh();
      return;
    }
    const tariff = this.editing === PRICE;
    const value = Number(this.draft);
    if (!/^\d+(\.\d{1,4})?$/.test(this.draft.trim()) || !validValue(value, tariff ? 100 : 100000)) {
      promptAction.showToast({ message: tariff ? '电价须大于 0 且不超过 100，最多四位小数' :
        '功率须大于 0 且不超过 100000 W，最多四位小数' });
      return;
    }
    const powers = this.powers.filter((p: PowerSetting) => p.key !== this.editing);
    if (!tariff) {
      const entry: PowerSetting = { key: this.editing, watts: value };
      powers.push(entry);
    }
    const config: EnergyConfig = { scope: this.scope, price: tariff ? value : this.price, powers: powers };
    const others = this.configs().filter((item: EnergyConfig) => item.scope !== this.scope);
    others.push(config);
    AppStorage.setOrCreate<string>(STORE, JSON.stringify(others));
    this.powers = powers;
    this.price = config.price;
    this.editing = '';
    this.refresh();
    promptAction.showToast({ message: '已保存到本机并重新估算' });
  }

  private advice(): string {
    const first = this.rows[0];
    if (!first || this.total <= 0) return '今日暂无开机用时。可给灯光和空调设置定时关闭，避免忘关。';
    const minutes = Math.min(30, Math.floor(first.seconds / 60));
    const action = first.ac ? '离家前可提前关闭空调' : '可为照明设置定时关闭';
    if (minutes < 1) return first.name + ' 用时不足 1 分钟，' + action + '。';
    const saved = first.watts * minutes / 60000;
    return first.name + ' 的估算用电量最高。' + action + '，每天少开 ' + minutes +
      ' 分钟，按 30 天估算可少用 ' + amount(saved * 30, 2) + ' 度电，节省 ' +
      amount(saved * 30 * this.price, 2) + ' 元。';
  }

  @Builder
  editField(unit: string) {
    Row({ space: 6 }) {
      TextInput({ text: this.draft }).fontSize(14).height(36).layoutWeight(1)
        .onChange((v: string) => { this.draft = v; })
      Text(unit).fontSize(12).fontColor(GRAY)
      Button('取消').fontSize(12).fontColor(GRAY).backgroundColor('#EEF3FF').height(32)
        .onClick(() => { this.editing = ''; })
      Button('保存').fontSize(12).backgroundColor(BLUE).height(32).onClick(() => this.save())
    }.width('100%')
  }

  private percent(row: Estimate): number {
    return this.total > 0 ? 100 * row.kwh / this.total : 0;
  }

  private editingName(): string {
    if (this.editing === PRICE) return '每度电价格';
    return (this.rows.find((r: Estimate) => r.key === this.editing)?.name ?? '') + ' · 平均功率';
  }

  @Builder
  device(row: Estimate) {
    Column({ space: 7 }) {
      Row({ space: 8 }) {
        Text(row.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor(INK).layoutWeight(1)
        Text(amount(this.percent(row), 1) + '%').fontSize(14).fontWeight(FontWeight.Bold).fontColor(TEAL)
      }.width('100%')
      Progress({ value: this.percent(row), total: 100, type: ProgressType.Linear })
        .width('100%').color(TEAL).backgroundColor('#E3F2EE').style({ strokeWidth: 6 })
      Row({ space: 6 }) {
        Column({ space: 3 }) {
          Text(duration(row.seconds)).fontSize(12).fontColor(GRAY)
          Text(amount(row.kwh, 3) + ' 度 · ' + amount(row.kwh * this.price, 2) + ' 元')
            .fontSize(13).fontColor(INK)
        }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        Button(row.watts + ' W · 修改').fontSize(12).height(32).fontColor(BLUE)
          .backgroundColor('#EEF3FF').enabled(!this.editing)
          .onClick(() => this.edit(row.key, row.watts))
      }.width('100%')
    }.width('100%')
  }

  build() {
    Column({ space: 12 }) {
      Column({ space: 12 }) {
        Text('今日能耗估算 · 非电表实测').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#FFFFFF')
        Row() {
          Column({ space: 4 }) {
            Text(amount(this.total, 3)).fontSize(25).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            Text('用电量（度）').fontSize(12).fontColor('#D7F4EF')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
          Column({ space: 4 }) {
            Text(amount(this.total * this.price, 2)).fontSize(25).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
            Text('电费（元）').fontSize(12).fontColor('#D7F4EF')
          }.layoutWeight(1).alignItems(HorizontalAlign.Start)
        }.width('100%')
        Row({ space: 8 }) {
          Text('电价 ' + this.price + ' 元/度').layoutWeight(1).fontSize(13).fontColor('#FFFFFF')
          Button('修改电价').fontSize(12).fontColor(TEAL).height(30).backgroundColor('#FFFFFF')
            .enabled(!this.editing).onClick(() => this.edit(PRICE, this.price))
        }.width('100%')
      }.width('100%').alignItems(HorizontalAlign.Start).padding(16).borderRadius(16).backgroundColor(TEAL)
      if (this.editing) {
        Column({ space: 8 }) {
          Text(this.editingName()).fontSize(14).fontColor(INK)
          this.editField(this.editing === PRICE ? '元/度' : 'W')
        }.alignItems(HorizontalAlign.Start).width('100%').padding(14).borderRadius(14).backgroundColor('#FFFFFF')
      }
      Column({ space: 6 }) {
        Text('节能建议').fontSize(14).fontWeight(FontWeight.Medium).fontColor(TEAL)
        Text(this.advice()).fontSize(13).fontColor(INK).lineHeight(20)
      }.alignItems(HorizontalAlign.Start).width('100%').padding(14).borderRadius(14).backgroundColor('#E4F5F0')
      Column({ space: 14 }) {
        Text('用电量排行与占比').fontSize(16).fontWeight(FontWeight.Medium).fontColor(INK)
        if (this.rows.length === 0) {
          Text('暂无可统计的灯光和空调记录').fontSize(13).fontColor(GRAY)
        }
        ForEach(this.rows, (row: Estimate) => {
          this.device(row)
        }, (row: Estimate) => JSON.stringify(row) + ':' + this.total + ':' + this.price)
      }.alignItems(HorizontalAlign.Start).width('100%').padding(16).borderRadius(16).backgroundColor('#FFFFFF')
      if (this.usage.some((u: EnergyUsage) => !u.id || !u.category)) {
        Text('旧网关缺少设备信息，按名称推断类型，缺少编号的同名设备合并统计。请核对平均功率。')
          .fontSize(12).fontColor('#94590D').lineHeight(18)
      }
      Text('按网关记录的今日开机小时数 × 平均功率（W）÷ 1000 估算，仅含灯光和空调。默认灯光 12 W、空调 1000 W、电价 0.6 元/度。未计待机、变频和分时电价。修改仅保存在本机当前网关和账号下。')
        .fontSize(12).fontColor(GRAY).lineHeight(19)
    }.width('100%').alignItems(HorizontalAlign.Start)
  }
}
