/**
 * 普通用户 Shell：设备 / 自动化 / 我的。
 * 与管理员共用同一条中心网关，但只展示管理员授权的设备、控制项、场景和自动化。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { gateway } from '../net/GatewayClient';
import {
  Area,
  AutomationRecord,
  DeviceIdParams,
  DeviceListResult,
  DeviceRecord,
  SceneRecord,
  SceneRunParams,
  StateMap,
  AutomationIdParams,
} from '../model/Types';

const BG: string = '#F3F5F9';
const CARD: string = '#FFFFFF';
const ACCENT: string = '#4C7DF0';

interface MemberCenterCard {
  title: string;
  desc: string;
  page: string;
  color: string;
}

@Entry
@Component
struct MemberHomePage {
  @State activeTab: string = 'devices';
  @State areas: Area[] = [];
  @State devices: DeviceRecord[] = [];
  @State states: Record<string, StateMap> = {};
  @State online: number = 0;
  @State automations: AutomationRecord[] = [];
  @State scenes: SceneRecord[] = [];
  @State oldPassword: string = '';
  @State newPassword: string = '';
  @State showPassword: boolean = false;
  @StorageProp('gatewayConnected') connected: boolean = false;
  @State loadingDevices: boolean = true;
  private loadAttempt: number = 0;
  private memberEventHandler: (event: string, data: Object) => void =
    (event: string, data: Object): void => {
      this.refreshDevices();
    };
  private centers: MemberCenterCard[] = [
    { title: '照明中心', desc: '开关 · 调光 · 色温', page: 'pages/LightingPage', color: '#FFB74D' },
    { title: '温湿度 / 空调', desc: '温度 · 湿度 · 空调', page: 'pages/ClimatePage', color: '#4FC3F7' },
    { title: '智能门禁', desc: '远程开门 · 开锁记录', page: 'pages/AccessPage', color: '#81C784' },
    { title: '场景', desc: '回家 · 离家 · 睡眠', page: 'pages/ScenesPage', color: '#9575CD' },
  ];

  aboutToAppear(): void {
    gateway.addEventListener(this.memberEventHandler);
    this.refreshDevices();
    this.refreshAutomation();
  }

  aboutToDisappear(): void {
    gateway.removeEventListener(this.memberEventHandler);
  }

  onPageShow(): void {
    // 从照明/空调/门禁等 push 页面返回时刷新，避免显示旧状态。
    this.refreshDevices();
    this.refreshAutomation();
  }

  private scheduleDeviceRetry(): void {
    if (this.devices.length > 0 || this.loadAttempt >= 4) {
      this.loadingDevices = false;
      return;
    }
    this.loadAttempt += 1;
    setTimeout(() => this.refreshDevices(), 250 * this.loadAttempt);
  }

  async refreshDevices(): Promise<void> {
    try {
      const data: DeviceListResult | undefined = await gateway.loadDevices();
      if (!data) {
        this.scheduleDeviceRetry();
        return;
      }
      this.loadAttempt = 0;
      this.areas = data.areas;
      this.devices = data.devices;
      this.states = data.states;
      this.online = data.devices.filter((d: DeviceRecord): boolean => d.online).length;
      this.loadingDevices = false;
    } catch (e) {
      // 首次进入时网络可能还没完全就绪，短暂重试。
      this.scheduleDeviceRetry();
    }
  }

  async refreshAutomation(): Promise<void> {
    try {
      this.automations = await gateway.listAutomations();
      const res = await gateway.request<Record<string, SceneRecord[]>>('scene.list');
      this.scenes = res.ok && res.data ? res.data['scenes'] : [];
    } catch (e) {
      // ignore
    }
  }

  private areaName(id?: string): string {
    if (!id) return '未分配';
    const area: Area | undefined = this.areas.find((a: Area): boolean => a.id === id);
    return area ? area.name : id;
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

  private isGuest(): boolean {
    return gateway.role === 'guest';
  }

  private roleLabel(): string {
    return this.isGuest() ? '访客（只读）' : '普通用户';
  }

  private hasControl(d: DeviceRecord): boolean {
    return !this.isGuest() && d.capabilities.some((c) => c.writable && c.allowed !== false);
  }

  private controlLabel(d: DeviceRecord): string {
    if (this.isGuest()) return '只读';
    if (d.category === 'sensor') return '仅查看';
    return this.hasControl(d) ? '可控' : '权限不足';
  }

  private openDevice(d: DeviceRecord): void {
    if (d.category === 'light') {
      this.openPage('pages/LightingPage');
    } else if (d.category === 'ac') {
      this.openPage('pages/ClimatePage');
    } else if (d.category === 'lock') {
      const params: DeviceIdParams = { deviceId: d.id };
      router.pushUrl({ url: 'pages/AccessPage', params: params });
    } else {
      promptAction.showToast({ message: '该设备仅支持查看状态' });
    }
  }

  private triggerText(a: AutomationRecord): string {
    const trig: Record<string, Object> = a.trigger as Record<string, Object>;
    if (trig['kind'] === 'time') return `每天 ${trig['at']}`;
    if (trig['kind'] === 'manual') return '手动执行';
    return '状态触发';
  }

  private openPage(url: string): void {
    router.pushUrl({ url: url });
  }

  async runScene(s: SceneRecord): Promise<void> {
    if (this.isGuest()) {
      promptAction.showToast({ message: '权限不足：访客为只读角色' });
      return;
    }
    if (!s.enabled) {
      promptAction.showToast({ message: '该场景已被管理员停用' });
      return;
    }
    if (s.allowedToRun === false) {
      promptAction.showToast({ message: '权限不足：管理员未开放该场景' });
      return;
    }
    const params: SceneRunParams = { sceneId: s.id };
    const res = await gateway.request<Record<string, Object>>('scene.run', params);
    if (res.ok) {
      promptAction.showToast({ message: '场景已执行' });
    } else if (res.code === 'FORBIDDEN') {
      promptAction.showToast({ message: '权限不足：管理员未开放该场景' });
    } else {
      promptAction.showToast({ message: res.message ?? '执行失败' });
    }
  }

  async runAutomation(a: AutomationRecord): Promise<void> {
    if (this.isGuest()) {
      promptAction.showToast({ message: '权限不足：访客为只读角色' });
      return;
    }
    if (!a.enabled) {
      promptAction.showToast({ message: '该自动化已被管理员停用' });
      return;
    }
    if (a.allowedToRun === false) {
      promptAction.showToast({ message: '权限不足：管理员未开放该自动化' });
      return;
    }
    const params: AutomationIdParams = { automationId: a.id };
    const res = await gateway.request<Object>('automation.run', params);
    if (res.ok) {
      promptAction.showToast({ message: '自动化已执行' });
    } else if (res.code === 'FORBIDDEN') {
      promptAction.showToast({ message: '权限不足：管理员未开放该自动化' });
    } else {
      promptAction.showToast({ message: res.message ?? '执行失败' });
    }
  }

  async changePassword(): Promise<void> {
    if (this.newPassword.length < 6) {
      promptAction.showToast({ message: '新口令至少 6 位' });
      return;
    }
    const ok: boolean = await gateway.changePassword(this.oldPassword, this.newPassword);
    if (ok) {
      promptAction.showToast({ message: '密码已修改，请重新登录' });
      await gateway.logout();
      router.replaceUrl({ url: 'pages/LoginPage' });
    } else {
      promptAction.showToast({ message: '修改失败，请检查旧口令' });
    }
  }

  async logout(): Promise<void> {
    await gateway.logout();
    router.replaceUrl({ url: 'pages/LoginPage' });
  }

  @Builder
  centerCard(c: MemberCenterCard) {
    Column({ space: 5 }) {
      Text(c.title).fontSize(15).fontWeight(FontWeight.Bold).fontColor('#FFFFFF')
      Text(c.desc).fontSize(11).fontColor('#EAF0FF')
    }
    .alignItems(HorizontalAlign.Start)
    .justifyContent(FlexAlign.Center)
    .padding(14)
    .width('100%')
    .height('100%')
    .borderRadius(16)
    .backgroundColor(c.color)
    .onClick(() => this.openPage(c.page))
  }

  @Builder
  deviceRow(d: DeviceRecord) {
    Row({ space: 12 }) {
      Text(d.category === 'light' ? '💡'
        : d.category === 'ac' ? '❄️'
          : d.category === 'sensor' ? '🌡️'
            : d.category === 'lock' ? '🔒' : '📦')
        .fontSize(20)
        .width(40)
        .height(40)
        .textAlign(TextAlign.Center)
        .backgroundColor('#EEF3FF')
        .borderRadius(12)
      Column({ space: 3 }) {
        Text(d.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937')
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${this.areaName(d.areaId)} · ${d.online ? '在线' : '离线'}`)
          .fontSize(11).fontColor(d.online ? '#1D9A6C' : '#9AA3B2')
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      Column({ space: 4 }) {
        Text(this.summaryOf(d)).fontSize(12).fontColor('#4B5565').textAlign(TextAlign.End)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.controlLabel(d))
          .fontSize(10)
          .fontColor(this.controlLabel(d) === '权限不足' ? '#B42318'
            : (this.controlLabel(d) === '可控' ? ACCENT : '#9AA3B2'))
          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
          .backgroundColor(this.controlLabel(d) === '权限不足' ? '#FEE4E2'
            : (this.controlLabel(d) === '可控' ? '#EEF3FF' : '#F1F3F7'))
          .borderRadius(8)
      }
      .alignItems(HorizontalAlign.End)
    }
    .width('100%')
    .padding(14)
    .backgroundColor(CARD)
    .borderRadius(14)
    .margin({ bottom: 10 })
    .onClick(() => this.openDevice(d))
  }

  @Builder
  devicesContent() {
    Column() {
      Column({ space: 3 }) {
        Row() {
          Text('我的家').fontSize(24).fontWeight(FontWeight.Bold).fontColor('#FFFFFF').layoutWeight(1)
          Text(this.roleLabel()).fontSize(11).fontColor('#FFFFFF')
            .padding({ left: 10, right: 10, top: 5, bottom: 5 })
            .backgroundColor('#33FFFFFF')
            .borderRadius(10)
        }
        .width('100%')
        Text(this.loadingDevices && this.devices.length === 0
          ? '正在加载设备…'
          : `${this.devices.length} 台设备 · ${this.online} 台在线 · 管理员授权可见`)
          .fontSize(11).fontColor('#D9E3FF').width('100%')
      }
      .width('100%')
      .padding({ left: 20, right: 20, top: 20, bottom: 18 })
      .backgroundColor('#4C7DF0')
      .borderRadius({ bottomLeft: 22, bottomRight: 22 })

      Grid() {
        ForEach(this.centers, (c: MemberCenterCard) => {
          GridItem() {
            this.centerCard(c)
          }
        }, (c: MemberCenterCard) => c.title)
      }
      .columnsTemplate('1fr 1fr')
      .rowsTemplate('1fr 1fr')
      .rowsGap(10)
      .columnsGap(10)
      .width('100%')
      .padding({ left: 16, right: 16 })
      .height(176)
      .margin({ top: 14 })

      Text('设备').fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937')
        .width('100%').padding({ left: 16, right: 16 })
        .margin({ top: 16, bottom: 8 })

      Scroll() {
        Column() {
          ForEach(this.devices, (d: DeviceRecord) => {
            this.deviceRow(d)
          }, (d: DeviceRecord) => `${d.id}:${d.online ? 1 : 0}:${this.hasControl(d) ? 1 : 0}:${this.summaryOf(d)}`)
          if (this.devices.length === 0) {
            Text(this.loadingDevices ? '正在加载设备…' : '管理员尚未开放设备')
              .fontSize(13).fontColor('#8A94A6').margin({ top: 30 })
          }
        }
        .width('100%')
        .padding({ left: 16, right: 16, bottom: 16 })
      }
      .width('100%')
      .layoutWeight(1)
      .scrollBar(BarState.Off)
    }
    .width('100%')
    .height('100%')
  }

  @Builder
  automationContent() {
    Scroll() {
      Column({ space: 10 }) {
        Row() {
          Text('自动化与场景').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
          Button('刷新').fontSize(12).height(32).padding({ left: 12, right: 12 })
            .backgroundColor('#E8EEFC').fontColor(ACCENT)
            .onClick(() => this.refreshAutomation())
        }
        .width('100%').margin({ top: 18, bottom: 6 })

        Text('场景').fontSize(13).fontWeight(FontWeight.Bold).fontColor('#7B8494').width('100%')
        ForEach(this.scenes, (s: SceneRecord) => {
          Row() {
            Column({ space: 2 }) {
              Text(s.name).fontSize(15).fontColor('#1F2937')
              Text(`${(s.actions ?? []).length} 个动作 · ${s.enabled ? '已启用' : '已停用'}`)
                .fontSize(11).fontColor('#8A94A6')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Button(this.isGuest() ? '访客只读'
              : (s.allowedToRun === false ? '权限不足' : (s.enabled ? '执行' : '已停用')))
              .fontSize(12).height(32)
              .backgroundColor(this.isGuest() ? '#E5E7EB'
                : (s.allowedToRun === false ? '#FEE4E2' : (s.enabled ? ACCENT : '#E5E7EB')))
              .fontColor(this.isGuest() ? '#8A94A6'
                : (s.allowedToRun === false ? '#B42318' : (s.enabled ? '#FFFFFF' : '#8A94A6')))
              .onClick(() => this.runScene(s))
          }
          .width('100%').padding(14).backgroundColor(CARD).borderRadius(14)
        }, (s: SceneRecord) => s.id + ':' + (s.enabled ? '1' : '0')
          + ':' + (s.allowedToRun === false ? '0' : '1') + ':' + s.name)
        if (this.scenes.length === 0) {
          Text('暂无可见场景').fontSize(12).fontColor('#8A94A6').width('100%')
        }

        Text('自动化').fontSize(13).fontWeight(FontWeight.Bold).fontColor('#7B8494').width('100%')
          .margin({ top: 8 })
        ForEach(this.automations, (a: AutomationRecord) => {
          Row() {
            Column({ space: 2 }) {
              Text(a.name).fontSize(15).fontColor('#1F2937')
              Text(`${this.triggerText(a)} · ${a.enabled ? '已启用' : '已停用'}`)
                .fontSize(11).fontColor('#8A94A6')
            }
            .alignItems(HorizontalAlign.Start)
            .layoutWeight(1)
            Button(this.isGuest() ? '访客只读'
              : (a.allowedToRun === false ? '权限不足' : (a.enabled ? '立即执行' : '已停用')))
              .fontSize(12).height(32)
              .backgroundColor(this.isGuest() ? '#E5E7EB'
                : (a.allowedToRun === false ? '#FEE4E2' : (a.enabled ? ACCENT : '#E5E7EB')))
              .fontColor(this.isGuest() ? '#8A94A6'
                : (a.allowedToRun === false ? '#B42318' : (a.enabled ? '#FFFFFF' : '#8A94A6')))
              .onClick(() => this.runAutomation(a))
          }
          .width('100%').padding(14).backgroundColor(CARD).borderRadius(14)
        }, (a: AutomationRecord) => a.id + ':' + (a.enabled ? '1' : '0')
          + ':' + (a.allowedToRun === false ? '0' : '1') + ':' + a.name)
        if (this.automations.length === 0) {
          Text('暂无可见自动化').fontSize(12).fontColor('#8A94A6').width('100%')
        }

        Text(this.isGuest()
          ? '访客账号只能查看，不能执行场景或自动化。'
          : '普通用户只能查看和执行管理员开放的自动化；创建、删除请使用管理员账号。')
          .fontSize(11).fontColor('#9AA3B2').width('100%').margin({ top: 10, bottom: 4 })
        Text(this.isGuest()
          ? '如需控制设备，请退出后使用 member 或 admin 登录。'
          : '标记“权限不足”的条目仍可点击，会提示具体原因，请联系管理员在“自动化”页开启。')
          .fontSize(11).fontColor('#9AA3B2').width('100%').margin({ bottom: 20 })
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 16 })
    }
    .width('100%').height('100%').scrollBar(BarState.Off)
  }

  @Builder
  profileContent() {
    Scroll() {
      Column({ space: 12 }) {
        Row() {
          Text('我的').fontSize(22).fontWeight(FontWeight.Bold).layoutWeight(1)
        }
        .width('100%').margin({ top: 18, bottom: 6 })

        Column({ space: 4 }) {
          Text(gateway.currentDisplayName.length > 0 ? gateway.currentDisplayName : gateway.currentUserName)
            .fontSize(20).fontWeight(FontWeight.Bold).fontColor('#1F2937')
          Text(`${gateway.currentUserName} · ${this.roleLabel()}`).fontSize(12).fontColor('#8A94A6')
          Text('仅显示管理员授权的设备、控制项、场景和自动化').fontSize(11).fontColor('#9AA3B2')
            .margin({ top: 6 })
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

        Column({ space: 5 }) {
          Text('权限说明').fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937')
          if (this.isGuest()) {
            Text('当前是访客账号，只能查看设备和状态，不能控制设备、执行场景或自动化。')
              .fontSize(11).fontColor('#B42318')
            Text('如需控制设备，请退出后使用普通用户 member 或管理员账号登录。')
              .fontSize(11).fontColor('#5A6476')
          } else {
            Text('设备：只能看到管理员开放给你的设备；控制项（开关、亮度、温度等）逐项授权。')
              .fontSize(11).fontColor('#5A6476')
            Text('自动化：管理员决定是否可见、是否允许普通用户手动执行。')
              .fontSize(11).fontColor('#5A6476')
            Text('如操作时提示“权限不足”，说明管理员尚未授予对应能力。')
              .fontSize(11).fontColor('#B42318')
          }
        }
        .alignItems(HorizontalAlign.Start)
        .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

        Column({ space: 8 }) {
          Row() {
            Text('修改口令').fontSize(15).fontWeight(FontWeight.Bold).layoutWeight(1)
            Button(this.showPassword ? '收起' : '展开').fontSize(12).height(32)
              .backgroundColor('#E8EEFC').fontColor(ACCENT)
              .onClick(() => (this.showPassword = !this.showPassword))
          }
          .width('100%')
          if (this.showPassword) {
            TextInput({ text: this.oldPassword, placeholder: '旧口令' })
              .width('100%').type(InputType.Password)
              .onChange((v: string) => (this.oldPassword = v))
            TextInput({ text: this.newPassword, placeholder: '新口令（至少 6 位）' })
              .width('100%').type(InputType.Password)
              .onChange((v: string) => (this.newPassword = v))
            Button('确认修改').width('100%').height(40).backgroundColor(ACCENT)
              .onClick(() => this.changePassword())
          }
        }
        .width('100%').padding(16).backgroundColor(CARD).borderRadius(16)

        Button('退出登录').width('100%').height(44).backgroundColor('#FEE4E2').fontColor('#B42318')
          .onClick(() => this.logout())
      }
      .width('100%')
      .padding({ left: 16, right: 16, bottom: 24 })
    }
    .width('100%').height('100%').scrollBar(BarState.Off)
  }

  @Builder
  bottomNav() {
    Row() {
      this.navButton('▦', '设备', 'devices')
      this.navButton('⚡', '自动化', 'automation')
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
      if (key === 'devices') this.refreshDevices();
      if (key === 'automation') this.refreshAutomation();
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
          this.devicesContent()
        } else if (this.activeTab === 'automation') {
          this.automationContent()
        } else {
          this.profileContent()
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
