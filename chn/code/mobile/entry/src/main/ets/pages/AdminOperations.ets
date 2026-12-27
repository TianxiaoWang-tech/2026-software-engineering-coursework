import { gateway } from '../net/GatewayClient';
import { MemberRecord, DeviceRecord, GatewayRecord, SceneRecord, AutomationRecord } from '../model/Types';

interface AuditEntry {
  id: string;
  at: number;
  userId?: string;
  action: string;
  target?: string;
  result: string;
  code?: string;
  value?: string | number | boolean;
}
interface LogPage {
  logs: AuditEntry[];
  nextBeforeId?: string;
}
interface LogQuery {
  limit: number;
  result?: string;
  beforeId?: string;
}
interface AuditRow {
  id: string;
  title: string;
  by: string;
  ok: boolean;
  warning: string;
  skipped: boolean;
}
interface CheckItem {
  name: string;
  ok: boolean;
  detail: string;
}
interface Health {
  at: number;
  checks: CheckItem[];
}

const INK: string = '#1F2937';
const BLUE: string = '#3468DF';
const GRAY: string = '#526B85';
const WARN: string = '#B34322';
const GOOD: string = '#087C72';

const LABELS: Map<string, string> = new Map<string, string>([
  ['login', '登录'], ['logout', '退出登录'], ['auth.logout', '退出登录'], ['auth.changePassword', '修改口令'],
  ['member.create', '创建成员'], ['member.update', '修改成员'], ['member.remove', '删除成员'],
  ['member.delete', '删除成员'], ['member.resetPassword', '重置口令'], ['member.changePassword', '修改口令'],
  ['guest.grant', '限时授权'], ['guest.revoke', '撤销授权'], ['guest.change', '调整访客权限'],
  ['gateway.add', '接入网关'], ['gateway.remove', '移除网关'], ['gateway.refresh', '刷新网关'],
  ['gateway.selectDevices', '选择接入设备'], ['device.add', '添加设备'], ['device.remove', '移除设备'],
  ['device.rename', '重命名设备'], ['device.acl.set', '调整设备权限'], ['device.acl.reset', '重置设备权限'],
  ['scene.run', '执行场景'], ['scene.retry', '重试场景'], ['scene.undo', '撤销场景'], ['lighting.motion.set', '调整人体感应'],
  ['scene.save', '保存场景'], ['scene.remove', '删除场景'], ['motion.on', '感应开灯'],
  ['motion.off', '无人关灯'], ['motion.brightness', '感应调光'],
  ['automation.fired', '规则触发'], ['automation.skipped', '自动化未执行'],
  ['access.open', '远程开锁'], ['access.lock', '远程上锁'], ['audit.export', '导出日志'],
  ['automation.run', '执行自动化'], ['automation.retry', '补发定时指令'], ['automation.save', '保存自动化'],
  ['automation.remove', '删除自动化'], ['automation.toggle', '调整规则开关'], ['automation.acl.set', '修改规则授权'],
  ['control.switch', '切换开关'], ['control.brightness', '调节亮度'], ['control.color_temp', '调节色温'],
  ['control.target_temp', '设置目标温度'], ['control.hvac_mode', '切换空调模式'], ['control.fan_speed', '调整风速'],
  ['sleep.set', '设置关机倒计时'], ['sleep.cancel', '取消关机倒计时'], ['sleep.off', '倒计时关机'],
  ['ops.upgrade.stage', '准备网关升级'], ['ops.upgrade.apply', '切换网关版本']
]);

function clock(at: number): string {
  const date = new Date(at);
  return [date.getMonth() + 1, date.getDate()].map((v: number) => v.toString().padStart(2, '0')).join('/') + ' ' +
    [date.getHours(), date.getMinutes(), date.getSeconds()].map((v: number) => v.toString().padStart(2, '0')).join(':');
}

// 只展示能关联到本地名称的对象，不直接呈现日志目标、连接地址或密钥指纹。
function targetName(entry: AuditEntry, names: Map<string, string>): string {
  const target = entry.target ?? '';
  if (entry.action === 'guest.grant' || entry.action === 'guest.revoke') {
    try {
      const parts = JSON.parse(target) as (string | number)[];
      const name = names.get(String(parts[0])) ?? '访客';
      const device = names.get(String(parts[1])) ?? '设备';
      const seconds = Number(parts[2]);
      const duration = seconds === 30 ? ' 30秒' : (seconds === 1800 ? ' 30分钟' : (seconds === 3600 ? ' 1小时' : ''));
      return name + ' · ' + device + duration;
    } catch {
      return '';
    }
  }
  if (entry.action === 'automation.retry') return names.get(target.slice(0, target.lastIndexOf('.'))) ?? '';
  return names.get(target) ?? '';
}

function present(entry: AuditEntry, names: Map<string, string>): AuditRow {
  let label = LABELS.get(entry.action) ?? (entry.action.startsWith('control.') ? '设备控制' : '网关操作');
  if (entry.action === 'control.switch' && typeof entry.value === 'boolean') {
    label = entry.value ? '开启' : '关闭';
  }
  if (typeof entry.value === 'number') {
    if (entry.action === 'control.brightness' || entry.action === 'motion.brightness') label += '至 ' + entry.value + '%';
    if (entry.action === 'control.target_temp') label += ' ' + entry.value + ' ℃';
    if (entry.action === 'control.color_temp') label += '至 ' + entry.value + ' K';
  }
  const target = targetName(entry, names);
  const uid = entry.userId ?? '';
  const account = uid === 'motion' ? '人体感应' : (names.get(uid) ?? (uid.startsWith('automation:') ? '自动化' :
    (uid === 'system' ? '系统' : '未关联账号')));
  const warning = entry.code === 'FORBIDDEN' ? '权限不足' : (entry.code === 'OFFLINE' ? '设备离线' :
    (entry.code === 'BAD_PARAMS' ? '参数不正确' : ''));
  return { id: entry.id, title: label + (target ? ' · ' + target : ''), by: account + '    ' + clock(entry.at),
    ok: entry.result === 'success', warning: warning, skipped: entry.action === 'automation.skipped' };
}

function safeCheck(item: CheckItem): CheckItem {
  const name = item.name;
  if (name === '密钥库') return { name: name, ok: item.ok, detail: item.ok ? '密钥库已初始化' : '请检查网关密钥配置' };
  if (name === '驱动加载' || name === '品牌适配器') {
    const count = item.detail ? item.detail.split(',').length : 0;
    return { name: name, ok: item.ok, detail: '已加载 ' + count + ' 项' + (item.ok ? '' : '，请检查网关配置') };
  }
  if (name === '离线设备') return { name: name, ok: item.ok && item.detail === '无',
    detail: item.detail === '无' ? '所有已接入设备在线' : item.detail + '，请检查供电与网络' };
  if (name === '设备总数' || name === '定时灯光待补发' || name === '审计日志') {
    return { name: name, ok: item.ok, detail: item.detail + (name === '设备总数' && !item.ok ? '，请先接入设备' : '') };
  }
  return { name: '其他网关检查', ok: item.ok, detail: item.ok ? '正常' : '请检查网关配置' };
}

@Component
export struct AdminOperations {
  @Prop @Watch('refresh') section: number = 1;
  @State rows: AuditRow[] = [];
  @State checks: CheckItem[] = [];
  @State filter: string = '';
  @State cursor: string = '';
  @State status: string = '';
  @State failed: boolean = false;
  @State loading: boolean = false;
  private generation: number = 0;

  aboutToAppear(): void {
    this.refresh();
  }

  aboutToDisappear(): void {
    this.generation++;
  }

  private refresh(): void {
    this.load(false);
  }

  private async directory(logs: AuditEntry[]): Promise<Map<string, string>> {
    const index = new Map<string, string>();
    const members = await gateway.listMembers();
    members.forEach((m: MemberRecord) => index.set(m.id, m.name));
    const snapshot = await gateway.loadDevices();
    snapshot?.devices.forEach((d: DeviceRecord) => index.set(d.id, d.name));
    snapshot?.gateways?.forEach((g: GatewayRecord) => index.set(g.id, g.name));
    if (logs.some((entry: AuditEntry) => entry.action.startsWith('scene.'))) {
      const scenes = await gateway.request<Record<string, SceneRecord[]>>('scene.list');
      scenes.data?.['scenes']?.forEach((s: SceneRecord) => index.set(s.id, s.name));
    }
    if (logs.some((entry: AuditEntry) => entry.action.startsWith('automation.'))) {
      const rules = await gateway.listAutomations();
      rules.forEach((r: AutomationRecord) => index.set(r.id, r.name));
    }
    return index;
  }

  private async load(append: boolean): Promise<void> {
    const seq = ++this.generation;
    this.loading = true;
    this.failed = false;
    if (!append) {
      this.rows = [];
      this.checks = [];
      this.cursor = '';
      this.status = '';
    }
    try {
      if (this.section === 2) {
        const res = await gateway.request<Health>('ops.selfCheck');
        if (seq !== this.generation) return;
        if (!res.ok || !res.data) throw new Error('自检失败');
        this.checks = res.data.checks.map((item: CheckItem) => safeCheck(item));
        const attention = this.checks.filter((item: CheckItem) => !item.ok).length;
        this.status = clock(res.data.at) + '    ' + (attention ? attention + ' 项需关注' : this.checks.length + ' 项正常');
      } else {
        const query: LogQuery = { limit: 12 };
        if (this.filter) query.result = this.filter;
        if (append && this.cursor) query.beforeId = this.cursor;
        const res = await gateway.request<LogPage>('audit.list', query);
        if (seq !== this.generation) return;
        if (!res.ok || !res.data) throw new Error('读取失败');
        const logs = res.data.logs;
        const names = logs.length > 0 ? await this.directory(logs) : new Map<string, string>();
        if (seq !== this.generation) return;
        const next = logs.map((entry: AuditEntry) => present(entry, names));
        this.rows = append ? this.rows.concat(next) : next;
        this.cursor = res.data.nextBeforeId ?? '';
        this.status = '已显示 ' + this.rows.length + ' 条，最新记录在前';
      }
    } catch {
      if (seq === this.generation) this.failed = true;
    } finally {
      if (seq === this.generation) this.loading = false;
    }
  }

  @Builder
  filterButton(title: string, code: string) {
    Button(title).height(32).fontSize(12).layoutWeight(1)
      .backgroundColor(code === this.filter ? BLUE : '#E5ECF8')
      .fontColor(code === this.filter ? '#FFFFFF' : GRAY)
      .onClick(() => {
        if (code !== this.filter) {
          this.filter = code;
          this.refresh();
        }
      })
  }

  @Builder
  line(title: string, detail: string, ok: boolean, label: string) {
    Row({ space: 10 }) {
      Column({ space: 5 }) {
        Text(title).fontColor(INK).fontWeight(FontWeight.Medium).fontSize(14).width('100%')
        Text(detail).fontColor(GRAY).fontSize(12).width('100%')
      }.layoutWeight(1)
      Text(label).fontSize(11).fontColor(ok ? GOOD : WARN)
        .padding({ left: 8, right: 8, top: 5, bottom: 5 }).borderRadius(8)
        .backgroundColor(ok ? '#E3F6EE' : '#FFECE3')
    }.width('100%').padding(14).backgroundColor('#FFFFFF').borderRadius(13)
  }

  build() {
    Column({ space: 10 }) {
      if (this.section === 1) {
        Row({ space: 8 }) {
          this.filterButton('全部记录', '')
          this.filterButton('成功或跳过', 'success')
          this.filterButton('仅失败', 'failure')
        }.width('100%')
      }
      Row() {
        Text(this.loading ? '正在读取…' : (this.failed ? '读取失败，请检查连接' : this.status))
          .fontColor(this.failed ? WARN : GRAY).fontSize(12).layoutWeight(1)
        Button(this.section === 1 ? '刷新' : '重新检查').height(32).fontSize(12).enabled(!this.loading)
          .fontColor(BLUE).backgroundColor('#E5ECF8').onClick(() => this.refresh())
      }.width('100%')
      Scroll() {
        Column({ space: 8 }) {
          if (this.section === 1) {
            ForEach(this.rows, (row: AuditRow) => {
              this.line(row.title, row.by, row.ok && !row.skipped,
                row.skipped ? '已跳过' : (row.ok ? '成功' : (row.warning || '失败')))
            }, (row: AuditRow) => row.id + row.title + row.by)
            if (this.cursor) {
              Button('加载更早记录').height(38).width('100%').fontSize(13).enabled(!this.loading)
                .backgroundColor('#E5ECF8').fontColor(BLUE).onClick(() => this.load(true))
            } else if (!this.rows.length && !this.loading && !this.failed) {
              Text('暂无符合条件的记录').fontSize(13).fontColor(GRAY).margin({ top: 24 })
            }
          } else {
            ForEach(this.checks, (item: CheckItem) => {
              this.line(item.name, item.detail, item.ok, item.ok ? '正常' : '需关注')
            }, (item: CheckItem) => item.name + item.detail + item.ok)
          }
        }.width('100%').padding({ bottom: 16 })
      }.width('100%').layoutWeight(1).align(Alignment.Top).scrollBar(BarState.Off)
    }.width('100%').height('100%').padding({ left: 16, right: 16 })
  }
}
