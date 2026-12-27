/**
 * 普通用户 Shell：设备 / 自动化 / 我的。
 * 与管理员共用同一条中心网关，但只展示管理员授权的设备、控制项、场景和自动化。
 */

import { router } from '@kit.ArkUI';
import { promptAction } from '@kit.ArkUI';
import { HomeOverview } from './HomeOverview';
import { gateway } from '../net/GatewayClient';
import {
  Area,
  CapabilityDescriptor,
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

const FAVORITE_STORE: string = 'homeFavoriteDevicesV1';

interface HomeFavorites {
  scope: string;
  ids: string[];
}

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
  @State favorites: string[] = [];
  @State favoritesOnly: boolean = false;
  @State switching: string[] = [];
  @State searching: boolean = false;
  @State searchText: string = '';
  @State statusFilter: string = '全部';
  private deviceScroller: Scroller = new Scroller();
  private favoriteScope: string = '';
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
    this.loadFavorites();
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
    if (!this.connected || !d.online) return '离线';
    const s: StateMap | undefined = this.states[d.id];
    if (!s) return '暂无数据';
    if (d.category === 'light' || d.category === 'ac') {
      if (s.switch === false) return '已关';
      if (s.switch !== true) return '待上报';
      if (d.category === 'light') return typeof s.brightness === 'number' ? `已开 · ${s.brightness}%` : '已开';
      return typeof s.target_temp === 'number' ? `已开 · ${s.target_temp}℃` : '已开';
    }
    if (d.category === 'sensor') {
      if (typeof s.motion === 'boolean') {
        const motion: string = s.motion ? '有人' : '无人';
        return typeof s.illuminance === 'number' ? `${motion} · ${s.illuminance} lx` : motion;
      }
      return `${s.temperature ?? '--'}℃ / ${s.humidity ?? '--'}%`;
    }
    if (d.category === 'lock') {
      return s.lock_state === 'unlocked' ? '已开锁' : (s.lock_state === 'locked' ? '已上锁' : '待确认');
    }
    return '在线';
  }

  private readFavorites(): HomeFavorites[] {
    const raw: string = AppStorage.get<string>(FAVORITE_STORE) ?? '[]';
    try {
      const saved: HomeFavorites[] = JSON.parse(raw) as HomeFavorites[];
      if (Array.isArray(saved)) {
        return saved.filter((group: HomeFavorites) => typeof group?.scope === 'string' && Array.isArray(group.ids));
      }
    } catch {
      // 无法识别的旧格式按空收藏处理。
    }
    return [];
  }

  private loadFavorites(): void {
    if (!AppStorage.has(FAVORITE_STORE)) PersistentStorage.persistProp(FAVORITE_STORE, '[]');
    const address: string = (AppStorage.get<string>('gatewayHost') ?? '').trim().toLowerCase();
    const match = /^(?:(wss?):\/\/)?([a-z0-9._-]+|\[[0-9a-f:.]+\])(?::([0-9]+))?\/?$/.exec(address);
    const port: string = match?.[3] ?? AppStorage.get<string>('gatewayPort') ?? '8765';
    this.favoriteScope = JSON.stringify([match?.[1] ?? 'ws', match?.[2] ?? address, port, gateway.currentUserName]);
    const group = this.readFavorites().find((item: HomeFavorites) => item.scope === this.favoriteScope);
    this.favorites = group?.ids ?? [];
  }

  private isFavorite(id: string): boolean {
    return this.favorites.indexOf(id) >= 0;
  }

  private toggleFavorite(id: string): void {
    const removing: boolean = this.isFavorite(id);
    const ids: string[] = removing ? this.favorites.filter((key: string) => key !== id) : [id, ...this.favorites];
    const groups = this.readFavorites().filter((g: HomeFavorites) => g.scope !== this.favoriteScope);
    if (ids.length > 0) {
      const group: HomeFavorites = { scope: this.favoriteScope, ids: ids };
      groups.push(group);
    }
    try {
      AppStorage.setOrCreate<string>(FAVORITE_STORE, JSON.stringify(groups));
      this.favorites = ids;
      if (this.pinned().length === 0) this.favoritesOnly = false;
      promptAction.showToast({ message: removing ? '已取消收藏' : '已收藏并置顶' });
    } catch {
      promptAction.showToast({ message: '本机收藏保存失败，请重试' });
    }
  }

  private pinned(): DeviceRecord[] {
    // 只展示当前网关返回的设备，隐藏设备的历史收藏不会恢复其访问权限。
    return this.devices.filter((d: DeviceRecord) => this.isFavorite(d.id))
      .sort((a: DeviceRecord, b: DeviceRecord) => this.favorites.indexOf(a.id) - this.favorites.indexOf(b.id));
  }

  private matchesStatus(d: DeviceRecord): boolean {
    if (this.statusFilter === '全部') return true;
    // 网关断线后无法确认设备状态，不用上次的开关值判断在线或开启。
    if (!this.connected) return false;
    if (this.statusFilter === '离线') return !d.online;
    if (this.statusFilter === '在线') return d.online;
    if (!d.online || (d.category !== 'light' && d.category !== 'ac')) return false;
    return this.states[d.id]?.switch === (this.statusFilter === '已开');
  }

  private deviceList(): DeviceRecord[] {
    const first = this.pinned();
    const source = this.favoritesOnly ? first :
      first.concat(this.devices.filter((d: DeviceRecord) => !this.isFavorite(d.id)));
    if (!this.searching) return source;
    const terms: string[] = this.searchText.trim().toLowerCase().split(/\s+/);
    return source.filter((d: DeviceRecord): boolean => {
      if (!this.matchesStatus(d)) return false;
      const label: string = `${this.areaName(d.areaId)} ${d.name}`.toLowerCase();
      return terms.every((term: string): boolean => label.indexOf(term) >= 0);
    });
  }

  private clearFilters(): void {
    this.searchText = '';
    this.statusFilter = '全部';
    this.favoritesOnly = false;
    this.deviceScroller.scrollEdge(Edge.Top);
  }

  private switchAllowed(d: DeviceRecord): boolean {
    if (d.category !== 'light' && d.category !== 'ac') return false;
    if (this.isGuest() && (d.guestSeconds ?? 0) <= 0) return false;
    return d.capabilities.some((c: CapabilityDescriptor) =>
      c.kind === 'switch' && c.writable && c.role !== 'setting' && c.allowed === true);
  }

  private switchReady(d: DeviceRecord): boolean {
    return this.connected && d.online && this.switchAllowed(d) &&
      typeof this.states[d.id]?.switch === 'boolean' && this.switching.indexOf(d.id) < 0;
  }

  private async quickSwitch(id: string): Promise<void> {
    const current = this.devices.find((d: DeviceRecord) => d.id === id);
    if (!current || !this.switchReady(current)) return;
    const next = this.states[id].switch !== true;
    this.switching = [...this.switching, id];
    try {
      const result = await gateway.control(id, 'switch', next);
      await this.refreshDevices();
      if (!result.ok) {
        promptAction.showToast({ message: result.message ?? '开关操作失败' });
      } else if (this.states[id]?.switch !== next) {
        promptAction.showToast({ message: '等待设备上报最新状态' });
      }
    } catch {
      promptAction.showToast({ message: '未收到确认，请核对设备状态' });
    } finally {
      // 拦截一次快速双击产生的反向指令。
      setTimeout(() => {
        this.switching = this.switching.filter((key: string) => key !== id);
      }, 400);
    }
  }

  private isGuest(): boolean {
    return gateway.role === 'guest';
  }

  private roleLabel(): string {
    return this.isGuest() ? (this.devices.some((d: DeviceRecord) => (d.guestSeconds ?? 0) > 0) ? '访客（限时）' : '访客（只读）') : '普通用户';
  }

  private hasControl(d: DeviceRecord): boolean {
    return (!this.isGuest() || (d.guestSeconds ?? 0) > 0) && d.capabilities.some((c) => c.writable && c.allowed !== false);
  }

  private controlLabel(d: DeviceRecord): string {
    if (this.isGuest()) return this.hasControl(d) ? '限时开关' : '只读';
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

  async previewScene(s: SceneRecord): Promise<void> {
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
    // 两个入口都走场景页预览、风险确认及逐项回执。
    try {
      await router.pushUrl({ url: 'pages/ScenesPage', params: params });
    } catch {
      promptAction.showToast({ message: '场景页面打开失败，请重试' });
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
    Row({ space: 8 }) {
      Button(this.isFavorite(d.id) ? '★' : '☆')
        .width(36).height(40).padding(0).fontSize(22)
        .fontColor(this.isFavorite(d.id) ? '#BE7300' : '#73859D')
        .backgroundColor(this.isFavorite(d.id) ? '#FFF4DA' : '#F2F6FC')
        .borderRadius(12)
        .accessibilityText((this.isFavorite(d.id) ? '取消收藏' : '收藏') + d.name)
        .onClick(() => this.toggleFavorite(d.id))
      Column({ space: 4 }) {
        Text(d.name).fontSize(15).fontWeight(FontWeight.Medium).fontColor('#1F2937')
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(`${this.areaName(d.areaId)} · ${this.connected && d.online ? '在线' : '离线'}`)
          .fontSize(11).fontColor(this.connected && d.online ? '#1D9A6C' : '#9AA3B2')
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => this.openDevice(d))
      if (this.switchAllowed(d)) {
        Column({ space: 3 }) {
          Text(this.summaryOf(d)).fontSize(12).fontColor('#4B5565')
          Text(this.isGuest() ? '限时开关' : '可控').fontSize(10).fontColor(ACCENT)
        }
        .alignItems(HorizontalAlign.End)
        .onClick(() => this.openDevice(d))
        Button(this.switching.indexOf(d.id) >= 0 ? '稍候' :
          (!this.connected || !d.online || typeof this.states[d.id]?.switch !== 'boolean'
            ? '不可用' : (this.states[d.id]?.switch === true ? '关闭' : '开启')))
          .width(62).height(36).padding(0).fontSize(13)
          .backgroundColor(this.states[d.id]?.switch === true ? '#E8EEFC' : ACCENT)
          .fontColor(this.states[d.id]?.switch === true ? ACCENT : '#FFFFFF')
          .enabled(this.switchReady(d))
          .accessibilityText((this.states[d.id]?.switch === true ? '关闭' : '开启') + d.name)
          .onClick(() => this.quickSwitch(d.id))
      } else {
        Column({ space: 4 }) {
          Text(this.summaryOf(d)).fontSize(12).fontColor('#4B5565').textAlign(TextAlign.End)
            .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.controlLabel(d)).fontSize(10)
            .fontColor(this.controlLabel(d) === '权限不足' ? '#B42318' : '#526B85')
        }.alignItems(HorizontalAlign.End).onClick(() => this.openDevice(d))
      }
    }
    .width('100%')
    .padding({ left: 10, right: 12, top: 12, bottom: 12 })
    .backgroundColor(CARD)
    .borderRadius(14)
    .margin({ bottom: 10 })
  }

  @Builder
  searchTools() {
    Column({ space: 8 }) {
      Row({ space: 8 }) {
        TextInput({ text: this.searchText, placeholder: '搜索设备名称或房间' })
          .height(40).layoutWeight(1).fontSize(14).backgroundColor(CARD)
          .maxLength(80).enterKeyType(EnterKeyType.Search)
          .onChange((value: string) => {
            this.searchText = value;
            this.deviceScroller.scrollEdge(Edge.Top);
          })
        Button('清除').fontSize(13).fontColor(ACCENT).backgroundColor('#E8EEFC')
          .height(36).width(54).padding(0)
          .onClick(() => this.clearFilters())
      }.width('100%')
      Row({ space: 5 }) {
        ForEach(['全部', '在线', '离线', '已开', '已关'], (status: string) => {
          Button(status).height(32).layoutWeight(1).padding(0).fontSize(12)
            .fontColor(this.statusFilter === status ? '#FFFFFF' : '#526B85')
            .backgroundColor(this.statusFilter === status ? ACCENT : CARD)
            .onClick(() => {
              this.statusFilter = status;
              this.deviceScroller.scrollEdge(Edge.Top);
            })
        }, (status: string) => status)
      }.width('100%')
      Text(this.connected ? '已开、已关仅统计在线的灯和空调' : '网关断线，暂时无法按状态筛选')
        .fontSize(11).fontColor('#617287').width('100%')
    }.width('100%').padding({ left: 16, right: 16, bottom: 10 })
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

      if (!this.searching) {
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
      }

      Row({ space: 6 }) {
        Text(this.searching ? `找到 ${this.deviceList().length} 台` : (this.favoritesOnly ? '我的收藏' : '设备'))
          .fontSize(15).fontWeight(FontWeight.Bold).fontColor('#1F2937').layoutWeight(1)
          .maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
        if (this.pinned().length > 0 || this.favoritesOnly) {
          Button(this.favoritesOnly ? '仅收藏 ✓' : `只看收藏 · ${this.pinned().length}`)
            .fontSize(12).height(30).padding({ left: 10, right: 10 })
            .fontColor(this.favoritesOnly ? '#FFFFFF' : ACCENT)
            .backgroundColor(this.favoritesOnly ? ACCENT : '#E8EEFC')
            .onClick(() => {
              this.favoritesOnly = !this.favoritesOnly;
              this.deviceScroller.scrollEdge(Edge.Top);
            })
        } else if (!this.searching) {
          Text('点 ☆ 收藏置顶').fontSize(11).fontColor('#66768A')
        }
        Button(this.searching ? '退出查找' : '查找').fontSize(12).height(30)
          .padding({ left: 10, right: 10 }).fontColor(ACCENT).backgroundColor('#E8EEFC')
          .onClick(() => {
            this.searching = !this.searching;
            this.searchText = '';
            this.statusFilter = '全部';
            this.deviceScroller.scrollEdge(Edge.Top);
          })
      }.width('100%').padding({ left: 16, right: 16 }).height(44)

      if (this.searching) {
        this.searchTools()
      }
      Scroll(this.deviceScroller) {
        Column() {
          ForEach(this.deviceList(), (d: DeviceRecord) => {
            this.deviceRow(d)
          }, (d: DeviceRecord) => JSON.stringify([d.id, d.name, this.areaName(d.areaId), this.controlLabel(d),
            this.summaryOf(d), this.switchAllowed(d).toString(), this.isFavorite(d.id).toString()]))
          if (this.deviceList().length === 0 && this.devices.length > 0) {
            Text(this.favoritesOnly && this.pinned().length === 0 ? '暂无可见的收藏设备' : '没有匹配的设备')
              .fontSize(13).fontColor('#66768A').margin({ top: 24 })
            Button('显示全部设备').fontSize(13).fontColor(ACCENT).backgroundColor('#E8EEFC')
              .margin({ top: 10 }).height(34).onClick(() => this.clearFilters())
          }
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
      .align(Alignment.Top)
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
              : (s.allowedToRun === false ? '权限不足' : (s.enabled ? '预览' : '已停用')))
              .fontSize(12).height(32)
              .backgroundColor(this.isGuest() ? '#E5E7EB'
                : (s.allowedToRun === false ? '#FEE4E2' : (s.enabled ? ACCENT : '#E5E7EB')))
              .fontColor(this.isGuest() ? '#8A94A6'
                : (s.allowedToRun === false ? '#B42318' : (s.enabled ? '#FFFFFF' : '#8A94A6')))
              .onClick(() => this.previewScene(s))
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
          ? '限时授权只适用于指定设备的开关。'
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
            Text('访客默认只读。管理员可临时开放指定灯或空调的开关，不能执行场景或自动化。')
              .fontSize(11).fontColor('#B42318')
            Text('授权到期或网关重启后自动恢复只读。')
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
      this.navButton('▥', '看板', 'overview')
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
        } else if (this.activeTab === 'overview') {
          HomeOverview()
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
