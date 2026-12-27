import { gateway } from '../net/GatewayClient';
import { TimerCenter } from './TimerCenter';
import { EnergyPanel, EnergyUsage } from './EnergyPanel';
import { ComfortPanel } from './ComfortPanel';
import { FloorPlan } from './FloorPlan';
import { AwayCheck } from './AwayCheck';

interface HourPoint {
  time: number;
  valid: boolean;
  temp: number;
  rh: number;
}
interface AlertLimits {
  deviceId: string;
  heat: number;
  wet: number;
}
interface RoomReading {
  heat?: number;
  wet?: number;
  id: string;
  name: string;
  temperature: number;
  humidity: number;
  current: boolean;
  at: number;
  points: HourPoint[];
}
interface HomeAlert {
  deviceId: string;
  name: string;
  type: string;
  message: string;
  at: number;
  resolved: number;
}
interface Activity {
  at: number;
  name: string;
  ok: boolean;
  count: number;
  failed: number;
}
interface Availability {
  id: string;
  name: string;
  online: boolean;
  onlineSeconds: number;
  observedSeconds: number;
  outages: number;
}
interface Summary {
  at: number;
  started: number;
  online: number;
  count: number;
  todayAlerts: number;
  runs: number;
  alerts: HomeAlert[];
  events: Activity[];
  usage: EnergyUsage[];
  availability?: Availability[];
  sensors: RoomReading[];
}

const INK: string = '#182E49';
const BLUE: string = '#3468DF';
const TEAL: string = '#087C72';
const GRAY: string = '#526B85';
const RED: string = '#BB4428';

@Component
export struct HomeOverview {
  @State editing: string = '';
  @State heat: number = 35;
  @State wet: number = 70;
  @State saving: boolean = false;
  @State message: string = '';
  @State pendingOnly: boolean = false;
  @State floor: boolean = false;
  @State outagesOnly: boolean = false;
  @State away: boolean = false;
  @State data: Summary | null = null;
  @State tab: number = 0;
  @State humidity: boolean = false;
  @State failed: boolean = false;
  @State expanded: boolean = false;
  @State selected: number = 23;
  @StorageProp('gatewayConnected') connected: boolean = false;
  private polling: number = -1;
  private busy: boolean = false;
  private unsubscribe: (() => void) | null = null;

  aboutToAppear(): void {
    this.load();
    this.polling = setInterval(() => this.load(), 4000);
    this.unsubscribe = gateway.subscribe((event: string) => {
      if (event === 'alarm.push' || event === 'device.availability' || event === 'state.snapshot'
        || event === 'gateway.reconnected' || event === 'scene.executed') this.load();
    });
  }

  aboutToDisappear(): void {
    clearInterval(this.polling);
    this.unsubscribe?.();
  }

  private async load(): Promise<void> {
    if (this.busy || !this.connected) return;
    this.busy = true;
    try {
      const result = await gateway.request<Summary>('home.summary');
      this.failed = !result.ok || !result.data;
      if (result.ok && result.data) this.data = result.data;
    } catch {
      this.failed = true;
    } finally {
      this.busy = false;
    }
  }

  private clock(at: number): string {
    const date = new Date(at);
    return `${date.getHours().toString().padStart(2, '0')}:${date.getMinutes().toString().padStart(2, '0')}`;
  }

  private stamp(at: number): string {
    const date = new Date(at);
    return `${date.getMonth()+1}/${date.getDate()} ${this.clock(at)}`;
  }

  private duration(seconds: number): string {
    if (seconds < 60) return `${seconds} 秒`;
    return seconds < 3600 ? `${Math.floor(seconds / 60)} 分钟` :
      `${Math.floor(seconds / 3600)} 小时 ${Math.floor(seconds % 3600 / 60)} 分钟`;
  }

  private alerts(): HomeAlert[] {
    return this.data?.alerts.filter((a: HomeAlert) => a.resolved === 0) ?? [];
  }

  private value(p: HourPoint): number {
    return this.humidity ? p.rh : p.temp;
  }

  private average(room: RoomReading): string {
    const p = room.points[this.selected];
    return this.clock(p.time) + '  ' + (p.valid ? this.value(p).toFixed(1) + (this.humidity ? '%' : ' ℃') : '暂无数据');
  }

  @Builder
  metric(label: string, value: () => string) {
    Column({ space: 6 }) {
      Text(value()).fontSize(22).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
      Text(label).fontSize(11).fontColor('#D4E6FF')
    }.layoutWeight(1)
  }

  @Builder
  sectionButton(label: string, key: number) {
    Button(label).fontSize(13).fontWeight(FontWeight.Medium).height(36)
      .layoutWeight(1).backgroundColor(this.tab === key ? BLUE : '#FFFFFF')
      .fontColor(this.tab === key ? '#FFFFFF' : GRAY)
      .onClick(() => { this.tab = key; this.expanded = false; })
  }

  private async saveLimits(): Promise<void> {
    if (this.saving || !this.connected || !this.editing) return;
    this.saving = true;
    this.message = '';
    const params: AlertLimits = { deviceId: this.editing, heat: this.heat, wet: this.wet };
    try {
      const result = await gateway.request<AlertLimits>('home.limits', params);
      if (result.ok) {
        this.editing = '';
        await this.load();
      } else {
        this.message = '保存失败，请检查权限及网关版本';
      }
    } catch {
      this.message = '保存失败，请检查网络后重试';
    } finally {
      this.saving = false;
    }
  }

  private shownAlerts(): HomeAlert[] {
    return this.pendingOnly ? this.alerts() : (this.data?.alerts ?? []);
  }

  @Builder
  limitRow(isHeat: boolean) {
    Row({space: 10}) {
      Text(isHeat ? '温度达到' : '湿度超过').fontSize(14).fontColor(INK).layoutWeight(1)
      Button('−').height(32).width(40).fontColor(BLUE).backgroundColor('#E6EFFF')
        .onClick(() => {
          if (isHeat) this.heat = Math.max(15, this.heat - 1);
          else this.wet = Math.max(30, this.wet - 1);
        })
      Text(isHeat ? `${this.heat} ℃` : `${this.wet}%`).width(55).textAlign(TextAlign.Center)
        .fontWeight(FontWeight.Bold).fontColor(INK).fontSize(16)
      Button('+').height(32).width(40).fontColor(BLUE).backgroundColor('#E6EFFF')
        .onClick(() => {
          if (isHeat) this.heat = Math.min(45, this.heat + 1);
          else this.wet = Math.min(95, this.wet + 1);
        })
    }.width('100%')
  }

  @Builder
  limits(room: RoomReading) {
    if (this.editing === room.id && gateway.isAdmin) {
      Column({ space: 10 }) {
        this.limitRow(true)
        this.limitRow(false)
        Text('仅调整此传感器的家庭提醒，自动化规则保持不变。').fontSize(12).fontColor(GRAY)
        if (this.message) {
          Text(this.message).fontColor(RED).fontSize(12)
        }
        Row({space: 6}) {
          Button('恢复默认').fontSize(13).backgroundColor('#F3F6FA').fontColor(GRAY)
            .onClick(() => { this.heat = 35; this.wet = 70; })
          Button('取消').fontSize(13).backgroundColor('#F3F6FA').fontColor(GRAY)
            .onClick(() => { this.editing = ''; })
          Button('保存').fontSize(13).backgroundColor(TEAL).enabled(this.connected)
            .onClick(() => { this.saveLimits(); })
        }
      }.width('100%').enabled(!this.saving)
    } else {
      Row() {
        Text(`提醒  ≥ ${room.heat ?? 35} ℃  或  > ${room.wet ?? 70}%`)
          .fontSize(12).fontColor(GRAY).layoutWeight(1)
        if (gateway.isAdmin && room.heat !== undefined && room.wet !== undefined) {
          Button('调整提醒').height(32).fontSize(12).fontColor(TEAL).backgroundColor('#DCFAF2')
            .enabled(!this.editing && this.connected && !this.failed)
            .onClick(() => {
              this.heat = room.heat ?? 35;
              this.wet = room.wet ?? 70;
              this.message = '';
              this.editing = room.id;
            })
        }
      }.width('100%')
    }
  }

  @Builder
  sensor(room: RoomReading) {
    Column({ space: 10 }) {
      Row() {
        Text(room.name).fontSize(16).fontColor(INK).fontWeight(FontWeight.Bold).layoutWeight(1)
        Text((room.current && this.connected && !this.failed ? '采样 ' : '历史 ') + this.clock(room.at))
          .fontSize(11).fontColor(GRAY)
      }.width('100%')
      Row({ space: 8 }) {
        Button(`温度  ${room.temperature.toFixed(1)} ℃`).fontSize(14).layoutWeight(1)
          .backgroundColor(this.humidity ? '#F3F6FA' : '#E6EFFF').fontColor(this.humidity ? GRAY : BLUE)
          .onClick(() => { this.humidity = false; })
        Button(`湿度  ${room.humidity.toFixed(1)}%`).fontSize(14).layoutWeight(1)
          .backgroundColor(this.humidity ? '#DCFAF2' : '#F3F6FA').fontColor(this.humidity ? TEAL : GRAY)
          .onClick(() => { this.humidity = true; })
      }
      Row() {
        Text('24 小时趋势').fontSize(12).fontColor(GRAY).layoutWeight(1)
        Text(this.average(room)).fontColor(this.humidity ? TEAL : BLUE).fontSize(13).fontWeight(FontWeight.Bold)
      }
      Row({ space: 3 }) {
        ForEach(room.points, (point: HourPoint, index: number) => {
          Column() {
            Blank()
            Row().width('100%').height(point.valid ?
              Math.max(5, Math.min(77, this.humidity ? point.rh * 0.77 : (point.temp + 10) * 1.28)) : 3)
              .backgroundColor(point.valid ? (this.humidity ? TEAL : BLUE) : '#CBD6E5')
              .opacity(index === this.selected ? 1 : 0.55).borderRadius(3)
          }.height(80).layoutWeight(1).onClick(() => { this.selected = index; })
        }, (point: HourPoint) => `${point.time}:${point.valid}:${point.temp}:${point.rh}:${this.humidity}:${this.selected}`)
      }.width('100%')
      Row() {
        Text(this.clock(room.points[0].time)).fontSize(10).fontColor(GRAY)
        Text('点按查看每小时均值 · 灰色为缺测').fontSize(10).fontColor(GRAY)
        Text('当前').fontSize(10).fontColor(GRAY)
      }.width('100%').justifyContent(FlexAlign.SpaceBetween)
      this.limits(room)
    }.padding(16).backgroundColor('#FFFFFF').borderRadius(18).width('100%')
  }

  @Builder
  alertItem(a: HomeAlert) {
    Column({ space: 6 }) {
      Row() {
        Text(a.name).fontWeight(FontWeight.Bold).fontColor(INK).fontSize(15).layoutWeight(1)
        Text(a.resolved ? '已恢复' : '待关注').fontSize(12).fontColor(a.resolved ? TEAL : RED)
      }
      Text(a.message).fontSize(14).fontColor(a.resolved ? GRAY : RED)
      Text(this.stamp(a.at) + (a.resolved ? ' 至 ' + this.stamp(a.resolved) : '')).fontSize(11).fontColor(GRAY)
    }.alignItems(HorizontalAlign.Start).padding(15).width('100%').backgroundColor('#FFFFFF').borderRadius(16)
  }

  private observed(seconds: number): string {
    const total = Math.max(0, Math.floor(seconds));
    if (total < 60) return total + ' 秒';
    const h = Math.floor(total / 3600);
    const m = Math.floor(total % 3600 / 60);
    return (h > 0 ? h + '时' : '') + m + '分' + (total % 60) + '秒';
  }

  private monitored(): Availability[] {
    return (this.data?.availability ?? []).filter((a: Availability) =>
      !this.outagesOnly || a.outages > 0 || !a.online || a.onlineSeconds < a.observedSeconds)
      .sort((a: Availability, b: Availability) => {
        if (a.online !== b.online) return a.online ? 1 : -1;
        return (b.observedSeconds - b.onlineSeconds) - (a.observedSeconds - a.onlineSeconds);
      });
  }

  private ratio(a: Availability): number {
    return a.observedSeconds > 0 ? Math.min(100, 100 * a.onlineSeconds / a.observedSeconds) : 0;
  }

  @Builder
  reliability() {
    Row() {
      Text('今日设备在线率').fontSize(17).fontColor(INK).fontWeight(FontWeight.Bold).layoutWeight(1)
      Button(this.outagesOnly ? '显示全部' : '有离线记录').height(32).fontSize(12)
        .backgroundColor('#E5EEFF').fontColor(BLUE).onClick(() => { this.outagesOnly = !this.outagesOnly; })
    }.width('100%')
    Text('在线率按今天网关实际观察时间计算，停机时间不计入。次数只统计从在线变为离线的情况。')
      .fontSize(12).fontColor(GRAY).width('100%')
    if (!this.monitored().length) {
      Text(this.outagesOnly ? '暂无离线记录' : '暂无设备统计').fontColor(GRAY).fontSize(14).margin(20)
    }
    ForEach(this.monitored(), (a: Availability) => {
      Column({ space: 8 }) {
        Row({ space: 8 }) {
          Text(a.name).fontColor(INK).fontSize(15).fontWeight(FontWeight.Bold).layoutWeight(1)
          Text(a.online ? '在线' : '离线').fontSize(12).fontColor(a.online ? TEAL : RED)
          Text(a.observedSeconds ? this.ratio(a).toFixed(1) + '%' : '统计中')
            .fontSize(17).fontWeight(FontWeight.Bold).fontColor(INK)
        }.width('100%')
        Progress({ value: this.ratio(a), total: 100, type: ProgressType.Linear })
          .color(TEAL).backgroundColor('#FFDECF').width('100%')
        Text('观察 ' + this.observed(a.observedSeconds) + '   ·   离线 ' +
          this.observed(a.observedSeconds - a.onlineSeconds) + '   ·   掉线 ' + a.outages + ' 次')
          .fontSize(12).fontColor(GRAY).width('100%')
      }.width('100%').padding(14).borderRadius(16).backgroundColor('#FFFFFF')
    }, (a: Availability) => JSON.stringify(a))
  }

  @Builder
  content() {
    Column({ space: 12 }) {
      Row() {
        this.metric('设备在线', () => `${this.data!.online}/${this.data!.count}`)
        this.metric('当前告警', () => this.alerts().length.toString())
        this.metric('今日告警', () => this.data!.todayAlerts.toString())
        if (this.data!.runs >= 0) {
          this.metric('今日执行', () => this.data!.runs.toString())
        }
      }.padding({top:18,bottom:18}).width('100%').backgroundColor('#204885').borderRadius(18)
      Row({space:6}) {
        this.sectionButton('环境与用时', 0)
        this.sectionButton('告警中心', 1)
        if (this.data!.runs >= 0) {
          this.sectionButton('执行记录', 2)
        }
      }.width('100%')
      Row({space:6}) {
        this.sectionButton('用电估算', 3)
        this.sectionButton('舒适度', 4)
        this.sectionButton('在线率', 5)
      }.width('100%')
      if (this.tab === 3) {
        EnergyPanel({ usage: this.data!.usage })
      } else if (this.tab === 4) {
        if (!this.failed && this.connected) {
          ComfortPanel({ sensors: this.data!.sensors })
        } else {
          Text('恢复连接后再判断舒适度').fontSize(14).fontColor(GRAY)
        }
      } else if (this.tab === 5) {
        this.reliability()
      } else if (this.tab === 0) {
        if (this.alerts().length > 0) {
          Text('查看告警  ·  ' + this.alerts()[0].name + '  ' + this.alerts()[0].message)
            .fontSize(13).fontColor(RED).width('100%').padding(12).backgroundColor('#FFEEE8').borderRadius(12)
            .onClick(() => { this.tab = 1; })
        }
        if (gateway.role === 'member' || gateway.isAdmin) {
          TimerCenter()
        }
        ForEach(this.data!.sensors, (room: RoomReading) => {
          this.sensor(room)
        }, (room: RoomReading) => JSON.stringify(room))
        if (this.data!.sensors.length === 0) {
          Text('暂无温湿度采样').fontSize(14).fontColor(GRAY).margin(16)
        }
        Column({space:12}) {
          Text('今日在线开启时长').fontSize(16).fontColor(INK).fontWeight(FontWeight.Bold)
          ForEach(this.data!.usage, (u: EnergyUsage) => {
            Row() {
              Text(u.name).fontSize(14).fontColor(INK).layoutWeight(1)
              Text(this.duration(u.seconds)).fontSize(13).fontColor(TEAL)
            }.width('100%')
          })
          if (!this.data!.usage.length) {
            Text('暂无灯光或空调数据').fontSize(13).fontColor(GRAY)
          }
        }.alignItems(HorizontalAlign.Start).padding(16).backgroundColor('#FFFFFF').borderRadius(18).width('100%')
      } else if (this.tab === 1) {
        Row({space: 8}) {
          Text('设备离线、门长时间未关或温湿度超限时提醒。')
            .fontSize(12).fontColor(GRAY).layoutWeight(1)
          Button(this.pendingOnly ? '全部记录' : '仅看待关注').fontSize(12).height(32)
            .backgroundColor('#E6EFFF').fontColor(BLUE)
            .onClick(() => { this.pendingOnly = !this.pendingOnly; this.expanded = false; })
        }
        if (this.shownAlerts().length === 0) {
          Text(this.pendingOnly ? '当前没有待处理的告警' : '暂无告警记录').fontSize(16).fontColor(TEAL).margin(32)
        }
        ForEach(this.shownAlerts().slice(0, this.expanded ? this.shownAlerts().length : 12), (a: HomeAlert) => {
          this.alertItem(a)
        })
        if (this.shownAlerts().length > 12 && !this.expanded) {
          Button('查看全部记录').onClick(() => { this.expanded = true; })
        }
      } else {
        Text('场景与自动化 · 最近 50 次').fontSize(13).fontColor(GRAY).width('100%')
        if (this.data!.events.length === 0) {
          Text('尚未执行场景或自动化').fontSize(14).fontColor(GRAY).margin(24)
        }
        ForEach(this.data!.events, (a: Activity) => {
          Row() {
            Column({space:6}) {
              Text(a.name).fontWeight(FontWeight.Bold).fontSize(15).fontColor(INK)
              Text(this.stamp(a.at)).fontSize(11).fontColor(GRAY)
            }.layoutWeight(1).alignItems(HorizontalAlign.Start)
            Text(`${a.count - a.failed}/${a.count} 成功`).fontSize(14).fontColor(a.ok ? TEAL : RED)
          }.padding(16).width('100%').backgroundColor('#FFFFFF').borderRadius(16)
        })
      }
      if (this.tab === 0 || this.tab === 3) {
        Text('统计始于 ' + this.stamp(this.data!.started) + ' · 仅累计设备在线开启时间').fontSize(11).fontColor(GRAY)
      }
    }.width('100%').padding({bottom:18})
  }

  build() {
    Column({space:12}) {
      Row() {
        Text(this.floor ? '全屋布局' : (this.away ? '离家检查' : '家庭看板')).fontSize(21).fontWeight(FontWeight.Bold).fontColor(INK).layoutWeight(1)
        if (!this.away) {
          Button(this.floor ? '返回看板' : '户型图').fontSize(12).height(32).padding({left:10,right:10})
            .backgroundColor(BLUE).fontColor('#FFFFFF').margin({ right: 6 })
            .onClick(() => { this.floor = !this.floor; })
        }
        if (!this.floor && (gateway.isAdmin || gateway.role === 'member')) {
          Button(this.away ? '返回看板' : '离家检查').fontSize(12).height(32)
            .backgroundColor('#DDF6EF').fontColor(TEAL).margin({ right: 6 })
            .onClick(() => { this.away = !this.away; })
        }
        if (!this.away && !this.floor) {
          Button('刷新').fontSize(12).height(32).backgroundColor('#E5EEFF').fontColor(BLUE)
            .onClick(() => this.load())
        }
      }.width('100%')
      if (!this.floor && !this.away && (this.failed || !this.connected)) {
        Text('数据暂未更新，请检查网关连接或版本').fontColor(RED).fontSize(12)
      }
      if (this.floor) {
        Column() {
          FloorPlan()
        }.width('100%').layoutWeight(1)
      } else if (this.away) {
        Column() {
          AwayCheck()
        }.width('100%').layoutWeight(1)
      } else if (this.data) {
        Scroll() {
          this.content()
        }.layoutWeight(1).width('100%').align(Alignment.Top).scrollBar(BarState.Off)
      } else if (!this.failed) {
        Text('正在读取家庭数据…').fontColor(GRAY).margin(30)
      }
    }.width('100%').height('100%').padding({ top:18,left:16,right:16 })
  }
}
