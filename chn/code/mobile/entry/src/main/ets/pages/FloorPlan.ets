import { gateway } from '../net/GatewayClient';
import { Area, CapabilityDescriptor, DeviceListResult, DeviceRecord } from '../model/Types';

const INK: string = '#19334F';
const GRAY: string = '#536B83';
const BLUE: string = '#3468DF';
const WALL: string = '#394F69';
const RED: string = '#B43E28';

interface RoomDevice {
  id: string;
  name: string;
  category: string;
  status: string;
  offline: boolean;
  active: boolean;
  controllable: boolean;
}

interface Room {
  id: string;
  name: string;
  sort: number;
  items: RoomDevice[];
  reading: string;
  lights: number;
  lit: number;
  running: number;
  offline: number;
}

interface RoomPair {
  first: Room;
  second?: Room;
}

function describeDevice(d: DeviceRecord, snapshot: DeviceListResult): RoomDevice {
  const state = snapshot.states[d.id];
  const meta = snapshot.revisions?.[d.id];
  const item: RoomDevice = {
    id: d.id, name: d.name, category: d.category, status: '等待上报',
    offline: !d.online || meta?.online === false, active: false, controllable: false
  };
  if (item.offline) {
    item.status = '离线';
  } else if (meta?.stale === true || !state) {
    item.status = '暂无最新状态';
  } else if (d.category === 'light' || d.category === 'ac') {
    if (typeof state.switch !== 'boolean') return item;
    item.active = state.switch === true;
    item.controllable = (gateway.role !== 'guest' || (d.guestSeconds ?? 0) > 0) &&
      d.capabilities.some((c: CapabilityDescriptor) => c.kind === 'switch' && c.writable &&
        c.role !== 'setting' && (gateway.isAdmin ? c.allowed !== false : c.allowed === true));
    item.status = item.active ? '已开启' : '已关闭';
    if (item.active && d.category === 'light' && typeof state.brightness === 'number') {
      item.status += ` · 亮度 ${state.brightness}%`;
    }
    if (item.active && d.category === 'ac' && typeof state.target_temp === 'number') {
      item.status += ` · 目标 ${state.target_temp}℃`;
    }
    if (!item.controllable) item.status += ' · 只读';
    else if (gateway.role === 'guest') item.status += ' · 限时授权';
  } else if (d.category === 'lock') {
    const door = state.door_state === 'closed' ? '门已关' :
      (state.door_state === 'open' || state.door_state === 'ajar' ? '门未关' : '门状态未知');
    const lock = state.lock_state === 'locked' ? '已上锁' : (state.lock_state === 'unlocked' ? '未上锁' : '锁态未知');
    item.status = door + ' · ' + lock;
  } else if (d.category === 'sensor') {
    const sample = snapshot.environment?.[d.id];
    if (sample) {
      item.status = (sample.current ? '' : '历史 · ') + `${sample.temperature.toFixed(1)}℃ / ${sample.humidity.toFixed(0)}%`;
    } else if (typeof state.motion === 'boolean') {
      item.status = (state.motion ? '有人经过' : '未检测到移动') +
        (typeof state.illuminance === 'number' ? ` · ${state.illuminance} lx` : '');
    }
  }
  return item;
}

// Room topology is schematic. Never enumerate empty areas or devices outside the filtered snapshot.
function groupRooms(snapshot: DeviceListResult): Room[] {
  const rooms: Room[] = [];
  for (const d of snapshot.devices) {
    const key = d.areaId ?? '';
    let room = rooms.find((entry: Room) => entry.id === key);
    if (!room) {
      const area = snapshot.areas.find((a: Area) => a.id === key);
      const entry: Room = {
        id: key, name: area?.name ?? (key ? '其他房间' : '未分配'), sort: area?.sort ?? 999999,
        items: [], reading: '', lights: 0, lit: 0, running: 0, offline: 0
      };
      room = entry;
      rooms.push(entry);
    }
    const item = describeDevice(d, snapshot);
    room.items.push(item);
    if (item.offline) room.offline++;
    if (d.category === 'light') {
      room.lights++;
      if (item.active) room.lit++;
    }
    if (d.category === 'ac' && item.active) room.running++;
    if (d.category === 'sensor' && !item.offline && !room.reading && snapshot.environment?.[d.id]?.current &&
      snapshot.revisions?.[d.id]?.stale !== true) room.reading = item.status;
  }
  return rooms.sort((a: Room, b: Room) => a.sort - b.sort);
}

@Component
export struct FloorPlan {
  @State rooms: Room[] = [];
  @State selectedId: string = '';
  @State working: string = '';
  @State hint: string = '';
  @State loaded: boolean = false;
  @State failed: boolean = false;
  @StorageProp('gatewayConnected') connected: boolean = false;
  private account: string = '';
  private visible: boolean = false;
  private revision: number = 0;
  private timer: number = -1;
  private unsubscribe: (() => void) | null = null;

  aboutToAppear(): void {
    this.visible = true;
    this.account = gateway.currentUserName;
    this.refresh();
    this.timer = setInterval(() => this.refresh(), 6000);
    this.unsubscribe = gateway.subscribe((event: string) => {
      if (event === 'state.snapshot' || event === 'device.availability' ||
        event === 'state.batch' || event === 'gateway.reconnected') this.refresh();
    });
  }

  aboutToDisappear(): void {
    this.visible = false;
    this.revision++;
    clearInterval(this.timer);
    this.unsubscribe?.();
  }

  private available(): boolean {
    return this.visible && this.connected && this.account === gateway.currentUserName;
  }

  private async read(): Promise<DeviceListResult | undefined> {
    if (!this.available()) return undefined;
    try {
      const data = await gateway.loadDevices();
      return this.available() ? data : undefined;
    } catch {
      return undefined;
    }
  }

  private async refresh(): Promise<void> {
    if (!this.visible) return;
    const rev = ++this.revision;
    const snapshot = await this.read();
    if (!this.visible || this.revision !== rev) return;
    const initial = this.rooms.length === 0;
    this.loaded = true;
    this.failed = !snapshot;
    this.rooms = snapshot ? groupRooms(snapshot) : [];
    if (initial || !this.rooms.some((r: Room) => r.id === this.selectedId)) {
      this.selectedId = this.rooms[0]?.id ?? '';
      this.hint = '';
    }
  }

  private currentRoom(): Room | undefined {
    return this.rooms.find((room: Room) => room.id === this.selectedId);
  }

  private pairs(): RoomPair[] {
    const rows: RoomPair[] = [];
    for (let i = 3; i < this.rooms.length; i += 2) {
      const pair: RoomPair = { first: this.rooms[i], second: this.rooms[i + 1] };
      rows.push(pair);
    }
    return rows;
  }

  private async currentDevice(target: RoomDevice): Promise<RoomDevice | undefined> {
    const data = await this.read();
    if (!data) return undefined;
    const d = data.devices.find((item: DeviceRecord) => item.id === target.id);
    if (!d || d.name !== target.name || d.category !== target.category ||
      (d.areaId ?? '') !== this.selectedId) return undefined;
    return describeDevice(d, data);
  }

  private async toggle(target: RoomDevice): Promise<void> {
    if (!this.available() || this.working || !target.controllable) return;
    this.working = target.id;
    this.hint = '';
    try {
      const latest = await this.currentDevice(target);
      if (!latest || !latest.controllable || !this.available()) {
        this.hint = '设备或权限已变化，未发送指令';
        return;
      }
      const next = !target.active;
      if (latest.active === next) {
        this.hint = '设备已在目标状态';
        return;
      }
      const result = await gateway.control(target.id, 'switch', next);
      if (!result.ok) {
        this.hint = result.message ?? '网关未执行操作';
        return;
      }
      this.hint = '等待设备回报…';
      for (let i = 0; i < 3 && this.available(); i++) {
        if (i > 0) await new Promise<void>(resolve => { setTimeout(resolve, 300); });
        const after = await this.currentDevice(target);
        if (after?.controllable && after.active === next) {
          this.hint = next ? '已确认开启' : '已确认关闭';
          return;
        }
      }
      this.hint = '已下发，设备状态尚未确认';
    } catch {
      this.hint = '通信异常，请核对设备状态';
    } finally {
      if (this.visible) {
        await this.refresh();
        this.working = '';
      }
    }
  }

  private roomColor(room: Room): string {
    if (room.lit > 0) return '#FFE6A6';
    if (room.running > 0) return '#D3F4F0';
    return '#F1F5FB';
  }

  private roomSummary(room: Room): string {
    const parts: string[] = [];
    if (room.lights > 0) parts.push(`${room.lit}/${room.lights} 亮灯`);
    if (room.running > 0) parts.push(`${room.running} 空调开`);
    if (parts.length === 0) parts.push(`${room.items.length} 台设备`);
    return parts.join(' · ');
  }

  @Builder
  roomTile(room: Room, h: number) {
    Stack({ alignContent: Alignment.TopStart }) {
      Column({ space: 5 }) {
        Row({ space: 4 }) {
          Text(room.name).fontWeight(FontWeight.Bold).fontSize(h > 160 ? 19 : 15).fontColor(INK)
            .layoutWeight(1).maxLines(1).textOverflow({ overflow: TextOverflow.Ellipsis })
          if (room.offline > 0) {
            Text(`${room.offline} 离线`).fontSize(10).fontColor(RED).backgroundColor('#FFEEE8')
              .padding({ left: 4, right: 4, top: 2, bottom: 2 }).borderRadius(5)
          }
        }.width('100%')
        if (room.reading) {
          Text(room.reading).fontSize(h > 160 ? 16 : 12).fontColor('#146D73').fontWeight(FontWeight.Medium)
        }
        Text(this.roomSummary(room)).fontSize(11).fontColor(GRAY).maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }.width('100%').height('100%').padding(12).alignItems(HorizontalAlign.Start).justifyContent(FlexAlign.Center)
      Row().width(34).height(4).backgroundColor('#99C6E9').position({ x: 14, y: 2 })
      Row().width(24).height(5).backgroundColor(this.roomColor(room)).position({ x: '62%', y: h - 5 })
    }.width('100%').height(h).backgroundColor(this.roomColor(room))
      .border({ width: this.selectedId === room.id ? 3 : 0, color: BLUE })
      .onClick(() => {
        if (!this.working) {
          this.selectedId = room.id;
          this.hint = '';
        }
      })
  }

  @Builder
  plan() {
    Column({ space: 4 }) {
      Row({ space: 4 }) {
        Column() {
          this.roomTile(this.rooms[0], this.rooms.length >= 3 ? 204 : 124)
        }.layoutWeight(this.rooms.length >= 3 ? 55 : 50)
        if (this.rooms.length > 1) {
          Column({ space: 4 }) {
            this.roomTile(this.rooms[1], this.rooms.length >= 3 ? 100 : 124)
            if (this.rooms.length >= 3) {
              this.roomTile(this.rooms[2], 100)
            }
          }.layoutWeight(this.rooms.length >= 3 ? 45 : 50)
        }
      }.width('100%')
      ForEach(this.pairs(), (pair: RoomPair) => {
        Row({ space: 4 }) {
          Column() {
            this.roomTile(pair.first, 96)
          }.layoutWeight(60)
          if (pair.second) {
            Column() {
              this.roomTile(pair.second, 96)
            }.layoutWeight(40)
          }
        }.width('100%')
      }, (pair: RoomPair) => JSON.stringify(pair))
    }.width('100%').padding(5).backgroundColor(WALL).borderRadius(7)
  }

  @Builder
  deviceRow(item: RoomDevice) {
    Row({ space: 8 }) {
      Column({ space: 5 }) {
        Text(item.name).fontSize(15).fontColor(INK).fontWeight(FontWeight.Medium)
        Text(item.status).fontSize(12).fontColor(item.offline ? RED : GRAY)
      }.layoutWeight(1).alignItems(HorizontalAlign.Start)
      if (item.controllable) {
        Button(this.working === item.id ? '核对中' : (item.active ? '关闭' : '开启'))
          .width(72).height(35).padding(0).fontSize(13)
          .backgroundColor(item.active ? '#E7EFFF' : BLUE).fontColor(item.active ? BLUE : '#FFFFFF')
          .enabled(this.connected && this.working === '')
          .onClick(() => this.toggle(item))
      } else {
        Text(item.offline ? '离线' : '只读').fontSize(11).fontColor(item.offline ? RED : GRAY)
      }
    }.width('100%').padding(14).backgroundColor('#FFFFFF').borderRadius(14)
  }

  build() {
    Scroll() {
      Column({ space: 10 }) {
        Row() {
          Text('点选房间查看设备').fontSize(15).fontColor(INK).fontWeight(FontWeight.Bold).layoutWeight(1)
          Button('刷新').height(30).fontSize(12).backgroundColor('#E5EEFF').fontColor(BLUE)
            .onClick(() => this.refresh())
        }.width('100%')
        if (!this.connected || this.failed) {
          Text('暂时无法读取设备，请重新连接或刷新').fontColor(RED).fontSize(14).margin(20)
        } else if (this.rooms.length === 0) {
          Text(this.loaded ? '暂无可见设备' : '正在读取户型…').fontColor(GRAY).fontSize(14).margin(20)
        } else {
          // ArkUI builder parameters capture Room snapshots. Recreate the plan when
          // any visible room changes, including the three fixed positions.
          ForEach([JSON.stringify(this.rooms)], (revision: string) => {
            this.plan()
          }, (revision: string) => revision)
          Text('蓝框选中 · 暖黄亮灯 · 浅绿空调运行').fontSize(11).fontColor(GRAY)
          Text('根据可见设备分区示意，不代表房间实际位置和面积').fontSize(11).fontColor(GRAY)
          Row() {
            Text(this.currentRoom()?.name ?? '').fontWeight(FontWeight.Bold).fontSize(18).fontColor(INK).layoutWeight(1)
            Text(this.hint).fontColor(GRAY).fontSize(12).constraintSize({ maxWidth: '65%' })
          }.width('100%').margin({ top: 4 })
          ForEach(this.currentRoom()?.items ?? [], (item: RoomDevice) => {
            this.deviceRow(item)
          }, (item: RoomDevice) => JSON.stringify(item))
        }
      }.width('100%').padding({ bottom: 18 })
    }.width('100%').height('100%').align(Alignment.Top).scrollBar(BarState.Off)
  }
}
