/**
 * 管理员 Shell：设备 / 自动化 / 成员 / 我的 四个 Tab 共用一个底部导航。
 * 切换 Tab 不再 push 新页面，因此不会出现覆盖式转场，底部标签也始终保留。
 */

import { router } from '@kit.ArkUI';
import { HomeOverview } from './HomeOverview';
import { gateway } from '../net/GatewayClient';
import { Area, DeviceRecord, DeviceListResult, StateMap, GatewayRecord } from '../model/Types';
import { AdminAutomationTab } from './AdminAutomationPage';
import { AdminMembersTab } from './AdminMembersPage';
import { AdminProfileTab } from './AdminProfilePage';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

@Entry
@Component
struct AdminHomePage {
  @State areas: Area[] = [];
  @State devices: DeviceRecord[] = [];
  @State states: Record<string, StateMap> = {};
  @State gateways: GatewayRecord[] = [];
  @State online: number = 0;
  @State busy: boolean = false;
  @State activeTab: string = 'devices';
  @State childRefreshToken: number = 0;
  @StorageProp('gatewayConnected') connected: boolean = false;

  aboutToAppear(): void {
    gateway.onEvent = () => this.refresh();
    this.refresh();
  }

  onPageShow(): void {
    this.refresh();
    // 从“添加网关/设备详情”等 push 页面返回时，通知当前 Tab 重新拉取数据。
    this.childRefreshToken += 1;
  }

  async refresh(): Promise<void> {
    if (this.busy) return;
    this.busy = true;
    try {
      const data = await gateway.loadDevices();
      if (data) {
        this.areas = data.areas;
        this.devices = data.devices;
        this.states = data.states;
        this.gateways = data.gateways ?? [];
        this.online = data.devices.filter((d: DeviceRecord): boolean => d.online).length;
      }
    } catch (e) {
      // 断线时保留上次数据
    } finally {
      this.busy = false;
    }
  }

  private areaName(id?: string): string {
    if (!id) return '未分配';
    const area: Area | undefined = this.areas.find((a: Area): boolean => a.id === id);
    return area ? area.name : id;
  }

  private iconOf(category: string): string {
    if (category === 'light') return '💡';
    if (category === 'ac') return '❄️';
    if (category === 'sensor') return '🌡️';
    if (category === 'lock') return '🔒';
    return '📦';
  }

  private summaryOf(d: DeviceRecord): string {
    const s: StateMap | undefined = this.states[d.id];
    if (!s) return '—';
    if (d.category === 'light') return s.switch ? `已开 · ${s.brightness ?? 100}%` : '已关';
    if (d.category === 'ac') return s.switch ? `${s.hvac_mode ?? ''} · ${s.target_temp ?? '--'}℃` : '已关';
    if (d.category === 'sensor') return `${s.temperature ?? '--'}℃ / ${s.humidity ?? '--'}%`;
    if (d.category === 'lock') return s.lock_state === 'unlocked' ? '已开锁' : '已上锁';
    return '在线';
  }

  private openDevice(id: string): void {
    AppStorage.setOrCreate<string>('selectedDeviceId', id);
    router.pushUrl({ url: 'pages/AdminDeviceDetailPage' });
  }

  @Builder
  deviceCard(d: DeviceRecord) {
    Column({ space: 8 }) {
      Row() {
        Text(this.iconOf(d.category))
          .fontSize(22)
          .width(42)
          .height(42)
          .textAlign(TextAlign.Center)
          .backgroundColor('#EEF3FF')
          .borderRadius(13)
        Blank()
        Row({ space: 4 }) {
          Text('●')
            .fontSize(8)
            .fontColor(d.online ? '#1D9A6C' : '#C3C9D4')
          Text(d.online ? '在线' : '离线')
            .fontSize(10)
            .fontColor(d.online ? '#1D9A6C' : '#9AA3B2')
        }
        .padding({ left: 7, right: 7, top: 4, bottom: 4 })
        .backgroundColor(d.online ? '#EAF7F1' : '#F1F3F7')
        .borderRadius(10)
      }
      .width('100%')

      Text(d.name)
        .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis }).width('100%')
      Text(`${this.areaName(d.areaId)} · ${this.summaryOf(d)}`)
        .fontSize(11).fontColor('#6B7485').width('100%')
        .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .alignItems(HorizontalAlign.Start)
    .padding(14)
    .width('100%')
    .height(138)
    .backgroundColor(CARD)
    .borderRadius(16)
    .onClick(() => this.openDevice(d.id))
  }

  @Builder
  deviceContent() {
    Column() {
      Row() {
        Column({ space: 3 }) {
          Text('设备管理').fontSize(24).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${this.devices.length} 台设备 · ${this.online} 台在线 · ${this.gateways.length} 个网关`)
            .fontSize(11).fontColor('#7B8494')
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Button('+ 添加')
          .fontSize(13)
          .height(36)
          .padding({ left: 14, right: 14 })
          .backgroundColor(ACCENT)
          .onClick(() => router.pushUrl({ url: 'pages/AddGatewayPage' }))
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 18, bottom: 12 })

      if (this.gateways.length > 0) {
        Scroll() {
          Row({ space: 8 }) {
            ForEach(this.gateways, (g: GatewayRecord) => {
              Text(`${g.name} · ${g.deviceCount} 台`)
                .fontSize(10)
                .fontColor('#4C7DF0')
                .padding({ left: 10, right: 10, top: 6, bottom: 6 })
                .backgroundColor('#EEF3FF')
                .borderRadius(12)
            }, (g: GatewayRecord) => g.id)
          }
          .padding({ left: 16, right: 16 })
        }
        .scrollable(ScrollDirection.Horizontal)
        .scrollBar(BarState.Off)
        .width('100%')
        .margin({ bottom: 10 })
      }

      if (this.devices.length === 0) {
        Column({ space: 8 }) {
          Text('还没有设备').fontSize(16).fontColor('#5A6476')
          Text('点击右上角“+ 添加”连接局域网网关或厂商协议设备').fontSize(12).fontColor('#8A94A6')
        }
        .layoutWeight(1)
        .justifyContent(FlexAlign.Center)
      } else {
        Grid() {
          ForEach(this.devices, (d: DeviceRecord) => {
            GridItem() {
              this.deviceCard(d)
            }
          }, (d: DeviceRecord) => `${d.id}:${d.name}:${d.online ? 1 : 0}:${this.summaryOf(d)}`)
        }
        .columnsTemplate('1fr 1fr')
        .columnsGap(12)
        .rowsGap(12)
        .width('100%')
        .padding({ left: 16, right: 16 })
        .layoutWeight(1)
        .scrollBar(BarState.Off)
      }
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  bottomNav() {
    Row() {
      this.navButton('▦', '设备', 'devices')
      this.navButton('▥', '看板', 'overview')
      this.navButton('⚡', '自动化', 'automation')
      this.navButton('👥', '成员', 'members')
      this.navButton('◉', '我的', 'profile')
    }
    .width('100%')
    .height(64)
    .padding({ left: 6, right: 6 })
    .backgroundColor(CARD)
    .borderRadius({ topLeft: 20, topRight: 20 })
  }

  @Builder
  navButton(icon: string, label: string, key: string) {
    Column({ space: 2 }) {
      Text(icon)
        .fontSize(16)
        .fontColor(this.activeTab === key ? ACCENT : '#9AA3B2')
      Text(label)
        .fontSize(11)
        .fontColor(this.activeTab === key ? ACCENT : '#8A94A6')
        .fontWeight(this.activeTab === key ? FontWeight.Medium : FontWeight.Normal)
    }
    .justifyContent(FlexAlign.Center)
    .layoutWeight(1)
    .height('100%')
    .onClick(() => {
      this.activeTab = key;
      if (key === 'devices') this.refresh();
    })
  }

  build() {
    Column() {
      if (!this.connected) {
        Text('网关连接已断开，正在尝试恢复')
          .fontSize(12).fontColor('#B42318')
          .width('100%').textAlign(TextAlign.Center)
          .padding({ top: 8, bottom: 8 })
          .backgroundColor('#FEE4E2')
      }
      Column() {
        if (this.activeTab === 'devices') {
          this.deviceContent()
        } else if (this.activeTab === 'overview') {
          HomeOverview()
        } else if (this.activeTab === 'automation') {
          AdminAutomationTab({ refreshToken: this.childRefreshToken })
        } else if (this.activeTab === 'members') {
          AdminMembersTab({ refreshToken: this.childRefreshToken })
        } else {
          AdminProfileTab({ refreshToken: this.childRefreshToken })
        }
      }
      .layoutWeight(1)
      .width('100%')

      this.bottomNav()
    }
    .width('100%')
    .height('100%')
    .backgroundColor(BG)
  }
}
